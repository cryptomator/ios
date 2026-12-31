//
//  FileProviderExtension.swift
//  FileProviderExtension
//
//  Created by Philipp Schmid on 17.06.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import CryptomatorFileProvider
import Dependencies
import FileProvider

class FileProviderExtension: NSFileProviderExtension {
	var observation: NSKeyValueObservation?
	var dbPath: URL?
	var notificator: FileProviderNotificatorType?
	var localURLProvider: LocalURLProviderType?
	private let fileLookupRegister = FileLookupRegister()

	override init() {
		super.init()
		LoggerSetup.oneTimeSetup()
		FileProviderExtension.setupIAP()
		FileProviderExtension.setUpCloudAccess()
		FileProviderExtension.maintainTemporaryDirectory()
		self.observation = observe(
			\.domain,
			options: [.old, .new]
		) { fileProviderExtension, change in
			DDLogInfo("domain changed from: \(String(describing: change.oldValue??.identifier.rawValue)) to: \(String(describing: change.newValue??.identifier.rawValue))")
			do {
				try fileProviderExtension.setUp()
			} catch {
				DDLogError("setUp decorator from kvo failed: \(error)")
			}
		}
	}

	deinit {
		DDLogDebug("Deinit called for \(String(describing: domain?.identifier.rawValue))")
		observation?.invalidate()
	}

	/**
	 To support `NSExtensionFileProviderSupportsPickingFolders` it is necessary that we return an empty root item for additional identifiers. This includes the identifier "File Provider Storage", since this is the second to last folder in the URL that is responsible for opening this file provider domain.
	 In addition, for all files that are located directly in the local root folder of the file provider domain (e.g. the file provider database), we get the file provider domain as identifier.
	 Since we do not want to display these files externally, an empty RootItem is also returned for them.
	 */
	override func item(for identifier: NSFileProviderItemIdentifier) throws -> NSFileProviderItem {
		// resolve the given identifier to a record in the model
		DDLogDebug("FPExt: item(for: \(identifier)) called")
		if identifier == .rootContainer || identifier.rawValue == "File Provider Storage" || identifier.rawValue == domain?.identifier.rawValue {
			return RootFileProviderItem(domain: domain)
		}
		let adapter = try getAdapterWithWrappedError()
		return try adapter.item(for: identifier)
	}

	override func urlForItem(withPersistentIdentifier identifier: NSFileProviderItemIdentifier) -> URL? {
		// resolve the given identifier to a file on disk
		DDLogDebug("FPExt: urlForItem(withPersistentIdentifier: \(identifier)) called")
		guard let item = try? item(for: identifier), let url = localURLProvider?.urlForItem(withPersistentIdentifier: identifier, itemName: item.filename) else {
			return nil
		}
		fileLookupRegister.recordLookup(byIdentifierOf: identifier, at: url)
		return url
	}

	override func persistentIdentifierForItem(at url: URL) -> NSFileProviderItemIdentifier? {
		let itemIdentifier = localURLProvider?.persistentIdentifierForItem(at: url)
		DDLogDebug("FPExt: persistentIdentifierForItem(at:) called -> return: \(itemIdentifier.logDescription)")
		if let itemIdentifier {
			fileLookupRegister.recordLookup(byPathOf: itemIdentifier, at: url)
		}
		return itemIdentifier
	}

	override func providePlaceholder(at url: URL, completionHandler: @escaping (Error?) -> Void) {
		// The extension's own `persistentIdentifierForItem(at:)` would record a lookup by path.
		let itemIdentifier = localURLProvider?.persistentIdentifierForItem(at: url)
		DDLogDebug("FPExt: providePlaceholder(at:) called for \(itemIdentifier.logDescription)")
		let completionHandler = loggingFailure(for: itemIdentifier, completionHandler)
		guard let identifier = itemIdentifier else {
			completionHandler(NSFileProviderError(.noSuchItem))
			return
		}
		do {
			let fileProviderItem = try item(for: identifier)
			let placeholderURL = NSFileProviderManager.placeholderURL(for: url)
			try url.createItemFolder()
			try NSFileProviderManager.writePlaceholder(at: placeholderURL, withMetadata: fileProviderItem)
			completionHandler(nil)
		} catch {
			completionHandler(error)
		}
	}

	override func startProvidingItem(at url: URL, completionHandler: @escaping ((_ error: Error?) -> Void)) {
		let itemIdentifier = localURLProvider?.persistentIdentifierForItem(at: url)
		let kind = itemIdentifier.map { fileLookupRegister.consumeLookup(of: $0, at: url) } ?? .byIdentifier
		DDLogDebug("FPExt: startProvidingItem(at:) called (\(kind)) for \(itemIdentifier.logDescription)")
		let completionHandler = loggingFailure(for: itemIdentifier, completionHandler)
		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapterWithWrappedError()
		} catch {
			completionHandler(error)
			return
		}
		adapter.startProvidingItem(at: url, kind: kind, completionHandler: completionHandler)
	}

	override func itemChanged(at url: URL) {
		guard url.standardizedFileURL != dbPath?.standardizedFileURL else {
			return
		}
		let itemIdentifier = localURLProvider?.persistentIdentifierForItem(at: url)
		DDLogDebug("FPExt: itemChanged(at:) called for \(itemIdentifier.logDescription)")
		do {
			try getAdapter().itemChanged(at: url)
		} catch {
			logFailure(error, of: #function, for: itemIdentifier)
		}
	}

	override func stopProvidingItem(at url: URL) {
		let itemIdentifier = localURLProvider?.persistentIdentifierForItem(at: url)
		DDLogInfo("FPExt: stopProvidingItem(at:) called for \(itemIdentifier.logDescription)")
		guard let domain = domain else {
			return
		}
		// Only a cached adapter can have a download to cancel.
		let adapter = FileProviderAdapterManager.shared.cachedAdapter(forDomainIdentifier: domain.identifier)
		adapter?.stopProvidingItem(at: url)
	}

	// MARK: - Enumeration

	override func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier) throws -> NSFileProviderEnumerator {
		#if SNAPSHOTS
		return FileProviderEnumeratorSnapshotMock()
		#else
		DDLogDebug("FPExt: enumerator(for: \(containerItemIdentifier)) called")
		fileLookupRegister.recordEnumerator(for: containerItemIdentifier)
		guard let domain = domain, let dbPath = dbPath, let notificator = notificator, let localURLProvider = localURLProvider, let manager = NSFileProviderManager(for: domain) else {
			// no domain ==> no installed vault
			DDLogError("enumerator(for: \(containerItemIdentifier)) failed as the extension is not initialized")
			throw NSFileProviderError(.notAuthenticated)
		}
		return FileProviderEnumerator(enumeratedItemIdentifier: containerItemIdentifier, notificator: notificator, domain: domain, dbPath: dbPath, localURLProvider: localURLProvider, taskRegistrator: FileProviderManagerTaskRegistrator(manager: manager))
		#endif
	}

	func setUp() throws {
		if let domain = domain {
			guard let manager = NSFileProviderManager(for: domain) else {
				throw FileProviderDecoratorSetupError.fileProviderManagerIsNil
			}
			let dbPath = manager.documentStorageURL.appendingPathComponent(domain.pathRelativeToDocumentStorage, isDirectory: true).appendingPathComponent("db.sqlite")
			self.dbPath = dbPath
			let notificator = try FileProviderNotificatorManager.shared.getFileProviderNotificator(for: domain)
			self.notificator = notificator
			localURLProvider = LocalURLProvider(domain: domain)
		} else {
			DDLogInfo("setUpDecorator called with nil domain")
			throw FileProviderDecoratorSetupError.domainIsNil
		}
	}

	// MARK: File Provider Service Sources

	override func supportedServiceSources(for itemIdentifier: NSFileProviderItemIdentifier) throws -> [NSFileProviderServiceSource] {
		var serviceSources = [NSFileProviderServiceSource]()
		#if DEBUG
//		serviceSources.append(FileProviderValidationServiceSource(fileProviderExtension: self, itemIdentifier: itemIdentifier))
		#endif

		#if SNAPSHOTS
		let snapshotVaultPath = CloudPath(LocalizedString.getValue("snapshots.main.vault1"))
		let snapshotDomain = NSFileProviderDomain(vaultUID: "12345", displayName: snapshotVaultPath.lastPathComponent)
		if let manager = NSFileProviderManager(for: snapshotDomain) {
			serviceSources.append(VaultUnlockingServiceSourceSnapshotMock(domain: snapshotDomain, notificator: notificator, dbPath: dbPath, delegate: LocalURLProvider(domain: snapshotDomain), taskRegistrator: FileProviderManagerTaskRegistrator(manager: manager)))
		}
		#else
		if let domain = domain, let localURLProvider = localURLProvider, let dbPath = dbPath, let notificator = notificator, let manager = NSFileProviderManager(for: domain) {
			let taskRegistrator = FileProviderManagerTaskRegistrator(manager: manager)
			serviceSources.append(VaultUnlockingServiceSource(domain: domain, notificator: notificator, dbPath: dbPath, delegate: localURLProvider, taskRegistrator: taskRegistrator))
			serviceSources.append(UploadRetryingServiceSource(domain: domain, notificator: notificator, dbPath: dbPath, delegate: localURLProvider, taskRegistrator: taskRegistrator))
			serviceSources.append(FileImportingServiceSource(domain: domain, notificator: notificator, dbPath: dbPath, delegate: localURLProvider, taskRegistrator: taskRegistrator))
		}
		#endif
		let cacheManagingServiceSource = CacheManagingServiceSource()
		cacheManagingServiceSource.signalItemUpdate = { [weak self] itemIdentifier in
			(try? self?.getAdapterWithWrappedError())?.signalUpdate(forItemWithIdentifier: itemIdentifier)
		}
		serviceSources.append(cacheManagingServiceSource)
		serviceSources.append(VaultLockingServiceSource(domain: domain))
		serviceSources.append(LogLevelUpdatingServiceSource())
		if let domain, let manager = NSFileProviderManager(for: domain) {
			let maintenanceServiceSource = MaintenanceModeHelperServiceSource(
				databaseHelper: DatabaseHelper.default,
				providerIdentifier: manager.providerIdentifier,
				domain: domain
			)
			serviceSources.append(maintenanceServiceSource)
		}
		return serviceSources
	}

	// MARK: Internal

	private func getAdapter() throws -> FileProviderAdapterType {
		guard let domain = domain, let dbPath = dbPath, let notificator = notificator, let localURLProvider = localURLProvider, let manager = NSFileProviderManager(for: domain) else {
			throw FileProviderDecoratorSetupError.domainIsNil
		}
		return try FileProviderAdapterManager.shared.getAdapter(forDomain: domain,
		                                                        dbPath: dbPath,
		                                                        delegate: localURLProvider,
		                                                        notificator: notificator,
		                                                        taskRegistrator: FileProviderManagerTaskRegistrator(manager: manager))
	}

	func getAdapterWithWrappedError() throws -> FileProviderAdapterType {
		do {
			return try getAdapter()
		} catch {
			throw ErrorWrapper.wrapError(error, domain: domain)
		}
	}

	private static let setUpCloudAccess: @Sendable () -> Void = {
		CloudAccessSetups.setUpMicrosoftGraph()
		return {}
	}()

	private static let maintainTemporaryDirectory: @Sendable () -> Void = {
		Task {
			await AppTemporaryDirectory.runAtStartup()
		}
		return { /* The cleanup runs once when this static is first read; calling it is a no-op. */ }
	}()

	static let setupIAP: @Sendable () -> Void = {
		#if ALWAYS_PREMIUM
		DDLogDebug("Always activated premium")
		CryptomatorUserDefaults.shared.fullVersionUnlocked = true
		#else
		DDLogDebug("Freemium version")
		#endif
		return {}
	}()
}

/**
 Define the liveValue in the main target since compilation flags do not work on Swift Package Manager level.
 Be aware that it is needed to set the default value once per app launch (+ also when launching the FileProviderExtension).
 */
extension FullVersionCheckerKey: DependencyKey {
	public static var liveValue: FullVersionChecker {
		#if ALWAYS_PREMIUM
		return AlwaysActivatedPremium.default
		#else
		return UserDefaultsFullVersionChecker.default
		#endif
	}
}

enum FileProviderDecoratorSetupError: Error {
	case fileProviderManagerIsNil
	case domainIsNil
}

extension URL {
	func appendPathComponents(from other: URL, startIndex: Int = 1) -> URL {
		precondition(startIndex > 0)
		precondition(hasDirectoryPath)
		var result = self
		let components = other.pathComponents
		for i in startIndex ..< components.count {
			let isDirectory = (i < components.count - 1 || other.hasDirectoryPath)
			result.appendPathComponent(components[i], isDirectory: isDirectory)
		}
		return result
	}
}
