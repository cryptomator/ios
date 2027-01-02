//
//  FileProviderAdapterManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 09.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation
import GRDB

protocol FileProviderAdapterProviding {
	var unlockMonitor: UnlockMonitorType { get }
	func getAdapter(forDomain domain: NSFileProviderDomain, dbPath: URL, delegate: LocalURLProviderType, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator) throws -> FileProviderAdapterType
	func performWhileUnlocked(domainIdentifier: NSFileProviderDomainIdentifier, _ body: () -> Void) -> Bool
	func cachedAdapter(forDomainIdentifier domainIdentifier: NSFileProviderDomainIdentifier) -> FileProviderAdapterType?
}

extension FileProviderAdapterProviding {
	/// Locks a vault whose keep-unlocked time has run out.
	func vaultIsUnlocked(domainIdentifier: NSFileProviderDomainIdentifier) -> Bool {
		performWhileUnlocked(domainIdentifier: domainIdentifier) {}
	}
}

/// @unchecked Sendable: `queue` serializes all operations on the adapter cache, on `moveLeftoverLocks`, on `workflowDependencyFactories` and on `adapterReferences`, and every other stored property is immutable
public final class FileProviderAdapterManager: FileProviderAdapterProviding, @unchecked Sendable {
	public static let shared = FileProviderAdapterManager()
	public typealias FileProviderAdapterDelegate = LocalURLProviderType
	let unlockMonitor: UnlockMonitorType

	private let masterkeyCacheManager: MasterkeyCacheManager
	private let vaultKeepUnlockedHelper: VaultKeepUnlockedHelper
	private let vaultKeepUnlockedSettings: VaultKeepUnlockedSettings
	private let vaultManager: VaultManager
	private let adapterCache: FileProviderAdapterCacheType
	private let notificatorManager: FileProviderNotificatorManagerType
	private let queue = DispatchQueue(label: "FileProviderAdapterManager", qos: .userInitiated)
	private let providerIdentifier: String
	private let uploadsNeedRunningProcess: (_ vaultUID: String) throws -> Bool
	private let uploadTimeKeeper: UploadTimeKeeper
	/// One lock per vault for the life of the process, so that its mutex spans adapter generations.
	private var moveLeftoverLocks = [MoveLeftoverLockKey: VaultMoveLeftoverLock]()
	/// One lock graph per vault for the life of the process, so that a new adapter's work waits for what an evicted one still does.
	private var workflowDependencyFactories = [NSFileProviderDomainIdentifier: WorkflowDependencyFactory]()
	/**
	 Every adapter that still exists, also after a lock removed it from the cache.

	 An adapter that is no longer cached but still exists is still working, because all of its work captures it until the work ends. New work has to do the same. The list doesn't show:
	 - Cleanups of move leftovers, which hold only the provider. `VaultMoveLeftoverLock.drainForMaintenance(_:)` waits for them.
	 - Uploads that the system finishes after the process ended. Only the vault's database gives a hint of them.
	 - Adapters in another process of the extension. The app has to ask for its services with the vault's domain, so that it reaches the process that serves the vault.
	 */
	private var adapterReferences = [NSFileProviderDomainIdentifier: [AdapterReference]]()
	@Dependency(\.permissionProvider) private var permissionProvider

	convenience init() {
		self.init(masterkeyCacheManager: MasterkeyCacheKeychainManager.shared,
		          vaultKeepUnlockedHelper: VaultKeepUnlockedManager.shared,
		          vaultKeepUnlockedSettings: VaultKeepUnlockedManager.shared,
		          vaultManager: VaultDBManager.shared,
		          adapterCache: FileProviderAdapterCache(),
		          notificatorManager: FileProviderNotificatorManager.shared,
		          unlockMonitor: UnlockMonitor(),
		          providerIdentifier: NSFileProviderManager.default.providerIdentifier,
		          uploadsNeedRunningProcess: { vaultUID in
		          	let accountUID = try VaultAccountDBManager.shared.getAccount(with: vaultUID).delegateAccountUID
		          	return try CloudProviderAccountDBManager.shared.getAccount(for: accountUID).cloudProviderType.uploadsNeedRunningProcess
		          })
	}

	init(masterkeyCacheManager: MasterkeyCacheManager,
	     vaultKeepUnlockedHelper: VaultKeepUnlockedHelper,
	     vaultKeepUnlockedSettings: VaultKeepUnlockedSettings,
	     vaultManager: VaultManager,
	     adapterCache: FileProviderAdapterCacheType,
	     notificatorManager: FileProviderNotificatorManagerType,
	     unlockMonitor: UnlockMonitorType,
	     providerIdentifier: String,
	     uploadsNeedRunningProcess: @escaping (_ vaultUID: String) throws -> Bool,
	     uploadTimeKeeper: UploadTimeKeeper = .shared) {
		self.masterkeyCacheManager = masterkeyCacheManager
		self.vaultKeepUnlockedHelper = vaultKeepUnlockedHelper
		self.vaultKeepUnlockedSettings = vaultKeepUnlockedSettings
		self.vaultManager = vaultManager
		self.adapterCache = adapterCache
		self.notificatorManager = notificatorManager
		self.unlockMonitor = unlockMonitor
		self.providerIdentifier = providerIdentifier
		self.uploadsNeedRunningProcess = uploadsNeedRunningProcess
		self.uploadTimeKeeper = uploadTimeKeeper
	}

	public func getAdapter(forDomain domain: NSFileProviderDomain, dbPath: URL, delegate: FileProviderAdapterDelegate, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator) throws -> FileProviderAdapterType {
		try queue.sync {
			let cachedAdapterItem = adapterCache.getItem(identifier: domain.identifier)
			let vaultUID = domain.identifier.rawValue
			let adapter: FileProviderAdapterType
			if let cachedAdapter = cachedAdapterItem?.adapter {
				if vaultKeepUnlockedHelper.shouldAutoLockVault(withVaultUID: vaultUID) {
					DDLogDebug("Try to automatically lock vault \(vaultUID)")
					autoLockVault(with: domain.identifier)
					throw unlockMonitor.getUnlockError(forVaultUID: vaultUID)
				}
				adapter = cachedAdapter
			} else {
				DDLogDebug("Try to automatically unlock vault \(vaultUID)")
				// First, because a running operation has removed the cached masterkey, and a missing masterkey throws the ordinary unlock error.
				let database = try openDatabaseForUnlock(dbPath: dbPath)
				let autoUnlockItem: AdapterCacheItem
				do {
					autoUnlockItem = try autoUnlockVault(withVaultUID: vaultUID, domainIdentifier: domain.identifier, dbPath: dbPath, delegate: delegate, notificator: notificator, taskRegistrator: taskRegistrator)
				} catch {
					// The access that needs the adapter can be the one before a save, and a later automatic unlock can succeed.
					do {
						try protectFilesAfterUnrecordedAccesses(in: database)
					} catch {
						DDLogError("Protecting the files of vault \(vaultUID) after a failed unlock failed with \(error)")
					}
					throw error
				}
				adapterCache.cacheItem(autoUnlockItem, identifier: domain.identifier)
				activateMoveLeftoverLock(of: autoUnlockItem)
				autoUnlockItem.adapter.resumeInterruptedWork()
				adapter = autoUnlockItem.adapter
			}
			try vaultKeepUnlockedSettings.setLastUsedDate(Date(), forVaultUID: vaultUID)
			return adapter
		}
	}

	// swiftlint:disable:next function_parameter_count
	public func unlockVault(with domainIdentifier: NSFileProviderDomainIdentifier, kek: [UInt8], dbPath: URL?, delegate: FileProviderAdapterDelegate, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator) throws {
		try unlockVault(with: domainIdentifier, dbPath: dbPath, delegate: delegate, notificator: notificator, taskRegistrator: taskRegistrator) {
			try vaultManager.manualUnlockVault(withUID: domainIdentifier.rawValue, kek: kek)
		}
	}

	// swiftlint:disable:next function_parameter_count
	public func unlockVault(with domainIdentifier: NSFileProviderDomainIdentifier, rawKey: [UInt8], dbPath: URL?, delegate: FileProviderAdapterDelegate, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator) throws {
		try unlockVault(with: domainIdentifier, dbPath: dbPath, delegate: delegate, notificator: notificator, taskRegistrator: taskRegistrator) {
			try vaultManager.manualUnlockVault(withUID: domainIdentifier.rawValue, rawKey: rawKey)
		}
	}

	// swiftlint:disable:next function_parameter_count
	private func unlockVault(with domainIdentifier: NSFileProviderDomainIdentifier, dbPath: URL?, delegate: FileProviderAdapterDelegate, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator, createProvider: () throws -> CloudProvider) throws {
		permissionProvider.invalidateCachedPermissions(at: domainIdentifier)
		guard let dbPath = dbPath else {
			return
		}
		try queue.sync {
			// Before the provider is created, because that caches keys and binds the vault's path.
			let database = try openDatabaseForUnlock(dbPath: dbPath)
			if adapterCache.getItem(identifier: domainIdentifier) == nil {
				// Apps can save into a locked vault, but nothing records their accesses. This also has to happen before the keys are cached. If this unlock fails after that, an automatic one can succeed, and that one protects nothing.
				try VaultDatabaseError.wrapDatabaseError(during: "Protecting the files before an unlock") {
					try protectFilesAfterUnrecordedAccesses(in: database)
				}
			}
			let provider = try createProvider()
			try unlockVaultPostProcessing(provider: provider,
			                              domainIdentifier: domainIdentifier,
			                              dbPath: dbPath,
			                              delegate: delegate,
			                              notificator: notificator,
			                              taskRegistrator: taskRegistrator)
		}
	}

	/// Refuses the unlock while an operation is running. An unreadable maintenance mode also refuses it, because opening the database again can succeed a moment later, and the vault would be unlocked at its old path.
	///
	/// - Returns: `nil` if there is no database yet.
	private func openDatabaseForUnlock(dbPath: URL) throws -> DatabaseWriter? {
		let databaseExists = try VaultDatabaseError.wrap {
			do {
				return try dbPath.checkResourceIsReachable()
			} catch CocoaError.fileReadNoSuchFile {
				return false
			}
		}
		guard databaseExists else {
			return nil
		}
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		guard try !MaintenanceDBManager(database: database).isMaintenanceModeEnabled() else {
			throw MaintenanceModeError.operationRunning
		}
		return database
	}

	private func protectFilesAfterUnrecordedAccesses(in database: DatabaseWriter?) throws {
		try database?.write { try LocalCachedFileInfo.assumeUnrecordedAccesses(in: $0) }
	}

	// swiftlint:disable:next function_parameter_count
	private func unlockVaultPostProcessing(provider: CloudProvider, domainIdentifier: NSFileProviderDomainIdentifier, dbPath: URL, delegate: FileProviderAdapterDelegate, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator) throws {
		// Files can hand over a stale error for a vault that is still unlocked. A new adapter would wipe the task records the cached one still works on.
		guard adapterCache.getItem(identifier: domainIdentifier) == nil else {
			try vaultKeepUnlockedSettings.setLastUsedDate(Date(), forVaultUID: domainIdentifier.rawValue)
			return
		}
		let moveLeftoverLockActivation = try makeMoveLeftoverLockActivation(forVaultUID: domainIdentifier.rawValue, provider: provider)
		let item = try createAdapterCacheItem(domainIdentifier: domainIdentifier, cloudProvider: provider, moveLeftoverLockActivation: moveLeftoverLockActivation, dbPath: dbPath, delegate: delegate, notificator: notificator, taskRegistrator: taskRegistrator)
		try vaultKeepUnlockedSettings.setLastUsedDate(Date(), forVaultUID: domainIdentifier.rawValue)
		adapterCache.cacheItem(item, identifier: domainIdentifier)
		activateMoveLeftoverLock(of: item)
		item.adapter.resumeInterruptedWork()
		let notificator = try notificatorManager.getFileProviderNotificator(for: NSFileProviderDomain(identifier: domainIdentifier, displayName: "", pathRelativeToDocumentStorage: ""))
		notificator.refreshWorkingSet()
	}

	public func forceLockVault(with domainIdentifier: NSFileProviderDomainIdentifier) {
		queue.sync {
			unsynchronizedForceLockVault(with: domainIdentifier)
		}
	}

	/**
	 Runs `body` only if the vault is unlocked, after locking a vault whose keep-unlocked time has run out, and keeps it from locking until `body` returns. It never unlocks the vault and doesn't count as a use of it.

	 `body` runs on `queue`, so it must not call back into the manager.
	 */
	func performWhileUnlocked(domainIdentifier: NSFileProviderDomainIdentifier, _ body: () -> Void) -> Bool {
		queue.sync {
			updateLockStatus(domainIdentifier: domainIdentifier)
			guard adapterCache.getItem(identifier: domainIdentifier) != nil else {
				return false
			}
			body()
			return true
		}
	}

	/// Unlike `getAdapter(forDomain:dbPath:delegate:notificator:taskRegistrator:)`, it never unlocks or locks the vault and doesn't count as a use of it.
	public func cachedAdapter(forDomainIdentifier domainIdentifier: NSFileProviderDomainIdentifier) -> FileProviderAdapterType? {
		queue.sync {
			adapterCache.getItem(identifier: domainIdentifier)?.adapter
		}
	}

	/**
	 Locks a vault gracefully.

	 A vault with a cached adapter is locked only if no task runs in it and its maintenance mode isn't enabled.
	 Without a cached adapter, the vault is locked in any case.
	 */
	public func gracefulLockVault(with domainIdentifier: NSFileProviderDomainIdentifier) throws {
		try queue.sync {
			try unsynchronizedGracefulLockVault(with: domainIdentifier)
		}
	}

	/**
	 When the lock fails, the maintenance mode stays disabled, but the vault can be locked already.

	 - Parameter isAbandoned: Whether the operation is gone. Asked only when it's this call's turn, because the operation can go away and the user can unlock the vault while the call waits.
	 */
	func enableMaintenanceModeAndLockVault(with domainIdentifier: NSFileProviderDomainIdentifier, maintenanceManager: MaintenanceManager, operationID: String, movesVault: Bool, isAbandoned: () -> Bool) throws {
		try queue.sync {
			guard !isAbandoned() else {
				throw CancellationError()
			}
			let cachedAdapter = adapterCache.getItem(identifier: domainIdentifier)?.adapter
			let uncachedAdapterCount = livingAdapters(forDomainIdentifier: domainIdentifier).filter { $0 !== cachedAdapter }.count
			guard uncachedAdapterCount == 0 else {
				DDLogError("Refused an operation on vault \(domainIdentifier.rawValue), because \(uncachedAdapterCount) uncached adapter(s) are still alive")
				throw MaintenanceModeError.runningCloudTask
			}
			let requirement: MaintenanceRequirement = if cachedAdapter != nil {
				.noOpenTask
			} else {
				movesVault ? .noWaitingChange : .none
			}
			try maintenanceManager.enableMaintenanceMode(operationID: operationID, requiring: requirement) {
				// Here rather than earlier, because uploads can be paused until the write to the database begins.
				guard !uploadTimeKeeper.hasEndingUploads(in: domainIdentifier) else {
					DDLogError("Refused an operation on vault \(domainIdentifier.rawValue), because an upload is still ending")
					throw MaintenanceModeError.runningCloudTask
				}
				try lockVault(with: domainIdentifier)
			}
		}
	}

	/// Must run on `queue`.
	private func livingAdapters(forDomainIdentifier domainIdentifier: NSFileProviderDomainIdentifier) -> [FileProviderAdapter] {
		return adapterReferences[domainIdentifier, default: []].compactMap(\.adapter)
	}

	// swiftlint:disable:next function_parameter_count
	private func autoUnlockVault(withVaultUID vaultUID: String, domainIdentifier: NSFileProviderDomainIdentifier, dbPath: URL, delegate: FileProviderAdapterDelegate, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator) throws -> AdapterCacheItem {
		guard vaultKeepUnlockedHelper.shouldAutoUnlockVault(withVaultUID: vaultUID) else {
			try masterkeyCacheManager.removeCachedMasterkey(forVaultUID: vaultUID)
			throw unlockMonitor.getUnlockError(forVaultUID: vaultUID)
		}
		guard let cachedMasterkey = try masterkeyCacheManager.getMasterkey(forVaultUID: vaultUID) else {
			throw unlockMonitor.getUnlockError(forVaultUID: vaultUID)
		}
		let provider = try vaultManager.createVaultProvider(withUID: vaultUID, masterkey: cachedMasterkey)
		let moveLeftoverLockActivation = try makeMoveLeftoverLockActivation(forVaultUID: vaultUID, provider: provider)
		let adapterCacheItem = try createAdapterCacheItem(domainIdentifier: domainIdentifier, cloudProvider: provider, moveLeftoverLockActivation: moveLeftoverLockActivation, dbPath: dbPath, delegate: delegate, notificator: notificator, taskRegistrator: taskRegistrator)
		notificator.refreshWorkingSet()
		return adapterCacheItem
	}

	/**
	 Must run on `queue`. Returns `nil` for a vault without a lock binding, and leaves the lock inactive until the adapter is cached.

	 Throws rather than opening the vault without its lock, because the lock is what keeps a folder delete from erasing a moved folder's content.
	 */
	private func makeMoveLeftoverLockActivation(forVaultUID vaultUID: String, provider: CloudProvider) throws -> MoveLeftoverLockActivation? {
		guard let binding = try vaultManager.moveLeftoverLockBinding(forVaultUID: vaultUID) else {
			return nil
		}
		guard let vaultProvider = provider as? VaultProvider else {
			throw MoveLeftoverLockError.missingVaultProvider
		}
		return MoveLeftoverLockActivation(generation: MoveLeftoverLockGeneration(lock: unsynchronizedMoveLeftoverLock(for: binding), token: UUID()), provider: vaultProvider)
	}

	/// Gets or creates the vault's lock without activating it.
	func moveLeftoverLock(forVaultUID vaultUID: String) throws -> VaultMoveLeftoverLock? {
		guard let binding = try vaultManager.moveLeftoverLockBinding(forVaultUID: vaultUID) else {
			return nil
		}
		return queue.sync {
			unsynchronizedMoveLeftoverLock(for: binding)
		}
	}

	private func unsynchronizedMoveLeftoverLock(for binding: MoveLeftoverLockBinding) -> VaultMoveLeftoverLock {
		let key = MoveLeftoverLockKey(binding)
		if let lock = moveLeftoverLocks[key] {
			return lock
		}
		let lock = VaultMoveLeftoverLock(binding: binding)
		moveLeftoverLocks[key] = lock
		return lock
	}

	/// Must run on `queue`.
	private func workflowDependencyFactory(forDomainIdentifier domainIdentifier: NSFileProviderDomainIdentifier) -> WorkflowDependencyFactory {
		if let dependencyFactory = workflowDependencyFactories[domainIdentifier] {
			return dependencyFactory
		}
		let dependencyFactory = WorkflowDependencyFactory()
		workflowDependencyFactories[domainIdentifier] = dependencyFactory
		return dependencyFactory
	}

	/// Activates the lock as soon as its adapter is cached, so that a cached adapter always has an active provider. This comes before the adapter resumes interrupted work, because an inactive lock refuses every folder move.
	private func activateMoveLeftoverLock(of item: AdapterCacheItem) {
		guard let activation = item.moveLeftoverLockActivation else {
			return
		}
		let maintenanceManager = item.maintenanceManager
		activation.generation.lock.activate(token: activation.generation.token, provider: activation.provider) {
			do {
				return try maintenanceManager.isMaintenanceModeEnabled()
			} catch {
				DDLogError("Reading the maintenance mode failed with error: \(error), so it counts as enabled")
				return true
			}
		}
		activation.generation.lock.scheduleCleanUp()
	}

	// swiftlint:disable:next function_parameter_count
	private func createAdapterCacheItem(domainIdentifier: NSFileProviderDomainIdentifier, cloudProvider: CloudProvider, moveLeftoverLockActivation: MoveLeftoverLockActivation?, dbPath: URL, delegate: FileProviderAdapterDelegate, notificator: FileProviderNotificatorType, taskRegistrator: SessionTaskRegistrator) throws -> AdapterCacheItem {
		// First, because the new adapter and its working set observer can log changes right away.
		notificator.expireContainerChanges()
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: providerIdentifier)
		let storageFolder = StorageFolder(databaseURL: dbPath)
		let cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: storageFolder)
		let uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
		let reparentTaskManager = ReparentTaskDBManager(database: database)
		let deletionTaskManager = DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: storageFolder)
		// On an automatic unlock, these make the first writes, so an already migrated database that is locked fails only here.
		let (itemEnumerationTaskManager, downloadTaskManager) = try VaultDatabaseError.wrap {
			try (ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager),
			     DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager))
		}
		let maintenanceManager = MaintenanceDBManager(database: database)
		let uploadTimeKeeper = try uploadsNeedRunningProcess(domainIdentifier.rawValue) ? uploadTimeKeeper : nil

		let adapter = FileProviderAdapter(domainIdentifier: domainIdentifier,
		                                  uploadTaskManager: uploadTaskManager,
		                                  cachedFileManager: cachedFileManager,
		                                  itemMetadataManager: itemMetadataManager,
		                                  reparentTaskManager: reparentTaskManager,
		                                  deletionTaskManager: deletionTaskManager,
		                                  itemEnumerationTaskManager: itemEnumerationTaskManager,
		                                  downloadTaskManager: downloadTaskManager,
		                                  scheduler: WorkflowScheduler(uploadTimeKeeper: uploadTimeKeeper),
		                                  uploadTimeKeeper: uploadTimeKeeper,
		                                  dependencyFactory: workflowDependencyFactory(forDomainIdentifier: domainIdentifier),
		                                  maxParallelUploads: 2,
		                                  maxParallelDownloads: 2,
		                                  provider: cloudProvider,
		                                  fileCoordinatorPurposeIdentifier: providerIdentifier,
		                                  notificator: notificator,
		                                  localURLProvider: delegate,
		                                  taskRegistrator: taskRegistrator,
		                                  moveLeftoverLock: moveLeftoverLockActivation?.generation)
		adapterReferences[domainIdentifier] = (livingAdapters(forDomainIdentifier: domainIdentifier) + [adapter]).map(AdapterReference.init)

		let workingSetObserver = WorkingSetObserver(domainIdentifier: domainIdentifier,
		                                            database: database,
		                                            notificator: notificator,
		                                            uploadTaskManager: uploadTaskManager,
		                                            cachedFileManager: cachedFileManager)
		workingSetObserver.startObservation()
		return AdapterCacheItem(adapter: adapter, maintenanceManager: maintenanceManager, workingSetObserver: workingSetObserver, moveLeftoverLockActivation: moveLeftoverLockActivation)
	}

	/**
	 Locks the vault.

	 Locks the vault associated with the `domainIdentifier` by evicting the cached providers of its account and removing the adapter and, if present, the cached masterkey from the cache.
	 Additionally the logged container changes are dropped and an update of the working set is triggered to invalidate the working set cache.
	 The folders listed since the last lock are signaled too, because Files keeps showing the contents of an open folder until it lists the folder again.

	 Must not access the vault's database, because it also runs inside a write to it.
	 */
	private func lockVault(with domainIdentifier: NSFileProviderDomainIdentifier) throws {
		if let generation = adapterCache.getItem(identifier: domainIdentifier)?.moveLeftoverLockActivation?.generation {
			generation.lock.deactivate(token: generation.token)
		}
		vaultManager.providerShouldUpdate(forVaultUID: domainIdentifier.rawValue)
		adapterCache.removeItem(identifier: domainIdentifier)
		let notificatorLookup = Result { try notificatorManager.getFileProviderNotificator(for: NSFileProviderDomain(identifier: domainIdentifier, displayName: "", pathRelativeToDocumentStorage: "")) }
		// Before removing the cached masterkey, so that the logged changes and the item names in them go, and the listed folders are signaled, even when that removal throws. A failed lookup is thrown only after the removal, so that it never keeps the masterkey cached.
		if case let .success(notificator) = notificatorLookup {
			notificator.expireContainerChanges()
			notificator.relistTrackedContainers()
		}
		try masterkeyCacheManager.removeCachedMasterkey(forVaultUID: domainIdentifier.rawValue)
		try notificatorLookup.get().refreshWorkingSet()
	}

	private func unsynchronizedForceLockVault(with domainIdentifier: NSFileProviderDomainIdentifier) {
		do {
			try lockVault(with: domainIdentifier)
		} catch {
			DDLogError("Lock vault failed with error: \(error)")
		}
	}

	private func unsynchronizedGracefulLockVault(with domainIdentifier: NSFileProviderDomainIdentifier) throws {
		guard let cachedAdapter = adapterCache.getItem(identifier: domainIdentifier) else {
			try lockVault(with: domainIdentifier)
			return
		}
		try cachedAdapter.maintenanceManager.performWhileNoTaskRuns {
			try lockVault(with: domainIdentifier)
		}
	}

	private func updateLockStatus(domainIdentifier: NSFileProviderDomainIdentifier) {
		if vaultKeepUnlockedHelper.shouldAutoLockVault(withVaultUID: domainIdentifier.rawValue) {
			autoLockVault(with: domainIdentifier)
		}
	}

	private func autoLockVault(with domainIdentifier: NSFileProviderDomainIdentifier) {
		do {
			try unsynchronizedGracefulLockVault(with: domainIdentifier)
		} catch {
			DDLogInfo("Graceful locking vault (\(domainIdentifier.rawValue)) failed with error: \(error) - force locking instead")
			unsynchronizedForceLockVault(with: domainIdentifier)
		}
	}
}

private struct AdapterReference {
	weak var adapter: FileProviderAdapter?
}

struct AdapterCacheItem {
	let adapter: FileProviderAdapterType
	let maintenanceManager: MaintenanceManager
	let workingSetObserver: WorkingSetObserving
	var moveLeftoverLockActivation: MoveLeftoverLockActivation?
}

struct MoveLeftoverLockActivation {
	let generation: MoveLeftoverLockGeneration
	let provider: VaultProvider
}

/// Keys a vault by the bytes that the lock table stores, so that two canonically equivalent but byte-different paths stay apart, as in SQLite.
struct MoveLeftoverLockKey: Hashable {
	let accountUID: String
	let vaultPath: Data

	init(_ binding: MoveLeftoverLockBinding) {
		self.accountUID = binding.accountUID
		self.vaultPath = Data(MoveLeftoverLockDBManager.normalizedVaultPathKey(binding.vaultPath).utf8)
	}
}

protocol FileProviderAdapterCacheType {
	func cacheItem(_ item: AdapterCacheItem, identifier: NSFileProviderDomainIdentifier)
	func removeItem(identifier: NSFileProviderDomainIdentifier)
	func getItem(identifier: NSFileProviderDomainIdentifier) -> AdapterCacheItem?
}

class FileProviderAdapterCache: FileProviderAdapterCacheType {
	private let queue = DispatchQueue(label: "FileProviderAdapterCache")
	private var cachedAdapters = [NSFileProviderDomainIdentifier: AdapterCacheItem]()

	func cacheItem(_ item: AdapterCacheItem, identifier: NSFileProviderDomainIdentifier) {
		queue.sync(flags: .barrier) {
			cachedAdapters[identifier] = item
		}
	}

	func removeItem(identifier: NSFileProviderDomainIdentifier) {
		queue.sync(flags: .barrier) {
			cachedAdapters[identifier] = nil
		}
	}

	func getItem(identifier: NSFileProviderDomainIdentifier) -> AdapterCacheItem? {
		queue.sync {
			return cachedAdapters[identifier]
		}
	}
}
