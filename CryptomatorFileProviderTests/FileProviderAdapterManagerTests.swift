//
//  FileProviderAdapterManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 11.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorCryptoLib
@testable import CryptomatorFileProvider

class FileProviderAdapterManagerTests: XCTestCase {
	let providerIdentifier = UUID().uuidString
	let vaultUID = "VaultUID-12345"
	lazy var domain = NSFileProviderDomain(vaultUID: vaultUID, displayName: "TestVault")
	var fileProviderAdapterManager: FileProviderAdapterManager!
	var tmpURL: URL!
	var dbPath: URL!
	var vaultManagerMock: VaultManagerMock!
	var adapterCacheMock: FileProviderAdapterCacheTypeMock!
	var masterkeyCacheManagerMock: MasterkeyCacheManagerMock!
	var vaultKeepUnlockedHelperMock: VaultKeepUnlockedHelperMock!
	var vaultKeepUnlockedSettingsMock: VaultKeepUnlockedSettingsMock!
	var notificatorManagerMock: FileProviderNotificatorManagerTypeMock!
	var workingSetObservationMock: WorkingSetObservingMock!
	var fileProviderNotificatorMock: FileProviderNotificatorTypeMock!
	var localURLProviderMock: LocalURLProviderMock!
	var taskRegistratorMock: SessionTaskRegistratorMock!
	var permissionProviderMock: PermissionProviderMock!
	private enum ErrorMock: Error {
		case test
	}

	#warning("TODO: Replace unlockMonitor with mock")
	override func setUpWithError() throws {
		masterkeyCacheManagerMock = MasterkeyCacheManagerMock()
		vaultKeepUnlockedHelperMock = VaultKeepUnlockedHelperMock()
		vaultKeepUnlockedSettingsMock = VaultKeepUnlockedSettingsMock()
		vaultManagerMock = VaultManagerMock()
		adapterCacheMock = FileProviderAdapterCacheTypeMock()
		notificatorManagerMock = FileProviderNotificatorManagerTypeMock()
		workingSetObservationMock = WorkingSetObservingMock()
		fileProviderNotificatorMock = FileProviderNotificatorTypeMock()
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		localURLProviderMock = LocalURLProviderMock()
		taskRegistratorMock = SessionTaskRegistratorMock()
		permissionProviderMock = PermissionProviderMock()
		fileProviderAdapterManager = createFileProviderAdapterManager(adapterCache: adapterCacheMock)
		tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		dbPath = tmpURL.appendingPathComponent("db.sqlite", isDirectory: false)
		try FileManager.default.createDirectory(at: tmpURL, withIntermediateDirectories: false)
	}

	private func createFileProviderAdapterManager(adapterCache: FileProviderAdapterCacheType) -> FileProviderAdapterManager {
		return withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			FileProviderAdapterManager(masterkeyCacheManager: masterkeyCacheManagerMock, vaultKeepUnlockedHelper: vaultKeepUnlockedHelperMock, vaultKeepUnlockedSettings: vaultKeepUnlockedSettingsMock, vaultManager: vaultManagerMock, adapterCache: adapterCache, notificatorManager: notificatorManagerMock, unlockMonitor: UnlockMonitor(), providerIdentifier: providerIdentifier, uploadsNeedRunningProcess: { _ in false })
		}
	}

	override func tearDownWithError() throws {
		fileProviderAdapterManager = nil
		adapterCacheMock = nil
		try FileManager.default.removeItem(at: tmpURL)
	}

	// MARK: Get Adapter - Auto Unlock

	func testGetAdapterNotCachedNoAutoUnlock() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = false
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.defaultLock, error as? UnlockMonitorError)
		}
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReceivedInvocations)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
	}

	func testGetAdapterNotCachedAutoUnlock() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = CustomCloudProviderMock()
		let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = masterkey
		let adapter = try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReceivedInvocations)
		XCTAssertFalse(masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDCalled)

		XCTAssertEqual(1, adapterCacheMock.cacheItemIdentifierCallsCount)
		let cacheItemIdentifierReceivedArguments = try XCTUnwrap(adapterCacheMock.cacheItemIdentifierReceivedArguments)
		XCTAssertEqual(domain.identifier, cacheItemIdentifierReceivedArguments.identifier)
		XCTAssert(cacheItemIdentifierReceivedArguments.item.adapter === adapter)

		XCTAssertEqual(1, vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCallsCount)
		XCTAssertEqual(vaultUID, vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDReceivedArguments?.vaultUID)
		try assertLastUsedDateSet()
		XCTAssertEqual(1, fileProviderNotificatorMock.expireContainerChangesCallsCount)
	}

	func testGetAdapterNotCachedAutoUnlockVaultManagerFailed() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		vaultManagerMock.createVaultProviderWithUIDMasterkeyThrowableError = ErrorMock.test
		let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = masterkey
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReceivedInvocations)
		XCTAssertFalse(masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDCalled)
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertFalse(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCalled)
	}

	func testGetAdapterNotCachedAutoUnlockReadsLockBinding() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = VaultProviderMock()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		_ = try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		XCTAssertEqual([vaultUID], vaultManagerMock.moveLeftoverLockBindingForVaultUIDReceivedInvocations)
		XCTAssertEqual(1, adapterCacheMock.cacheItemIdentifierCallsCount)
	}

	func testGetAdapterOfLockedVaultRefusesFolderDelete() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = createUnresolvingVaultProvider()
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		let (lockDatabase, folderID) = try seedLockedVaultWithFolder()
		let adapter = try withDependencies {
			$0.database = lockDatabase
		} operation: {
			try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		}
		assertFolderDeleteIsRefused(by: adapter, folderID: folderID)
	}

	func testUnlockVaultOfLockedVaultRefusesFolderDelete() throws {
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = createUnresolvingVaultProvider()
		let (lockDatabase, folderID) = try seedLockedVaultWithFolder()
		try withDependencies {
			$0.database = lockDatabase
		} operation: {
			try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		}
		let adapter = try XCTUnwrap(adapterCacheMock.cacheItemIdentifierReceivedArguments).item.adapter
		assertFolderDeleteIsRefused(by: adapter, folderID: folderID)
	}

	func testUnlockVaultOfUnlockedVaultKeepsCachedAdapter() throws {
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = createUnresolvingVaultProvider()
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: MaintenanceManagerMock(), workingSetObserver: workingSetObservationMock)
		let (database, localURL) = try seedUploadedFile()
		let fileID = try getItemID(ofFileAt: localURL)
		let protection = ReplacedVersionProtection.weak(saveDeadline: Date(timeIntervalSince1970: 1))
		try database.setProtection(protection, ofFileAt: localURL, ofItemWithID: fileID)
		try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		XCTAssertEqual(1, vaultManagerMock.manualUnlockVaultWithUIDKekCallsCount, "The password must still be checked")
		XCTAssertEqual(protection, try database.read { try LocalCachedFileInfo.fetchOne($0, key: fileID)?.protection }, "The vault was never locked, so every access was recorded")
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertEqual(vaultUID, vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDReceivedArguments?.vaultUID)
		XCTAssertEqual([domain.identifier], permissionProviderMock.invalidateCachedPermissionsAtReceivedInvocations, "A Hub unlock of an unlocked vault can still change its subscription state")
	}

	func testAutoUnlockActivatesLockAndItsCleanupResolvesEntry() async throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		try await assertUnlockCleansUpSeededEntry(providing: { self.vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = $0 }, unlock: {
			_ = try self.fileProviderAdapterManager.getAdapter(forDomain: self.domain, dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock)
		})
	}

	func testManualUnlockActivatesLockAndItsCleanupResolvesEntry() async throws {
		try await assertUnlockCleansUpSeededEntry(providing: { self.vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = $0 }, unlock: {
			try self.fileProviderAdapterManager.unlockVault(with: self.domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock)
		})
	}

	private func assertUnlockCleansUpSeededEntry(providing setProvider: (VaultProviderMock) -> Void, unlock: () throws -> Void) async throws {
		let provider = VaultProviderMock()
		let cleanupStarted = OneShotSignal<Void>()
		provider.responses.cleanupMoveSource = { _ in
			cleanupStarted.fulfill(())
			return .resolved
		}
		setProvider(provider)
		let (lockDatabase, _) = try seedLockedVaultWithFolder()
		try withDependencies {
			$0.database = lockDatabase
		} operation: {
			try unlock()
		}
		let lock = try XCTUnwrap(fileProviderAdapterManager.moveLeftoverLock(forVaultUID: vaultUID))
		XCTAssert(lock.hasActiveProvider)
		XCTAssertNotNil(adapterCacheMock.cacheItemIdentifierReceivedArguments?.item.moveLeftoverLockActivation)
		let cleanupDrained = XCTestExpectation(description: "Cleanup drained")
		Task { @MainActor in
			try await cleanupStarted.value
			// Queues behind the running cleanup on the vault's mutex instead of polling the database.
			try await lock.drainForMaintenance {}
			cleanupDrained.fulfill()
		}
		await fulfillment(of: [cleanupDrained], timeout: 120.0)
		let binding = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		let manager = withDependencies {
			$0.database = lockDatabase
		} operation: {
			MoveLeftoverLockDBManager()
		}
		XCTAssert(try manager.entries(accountUID: binding.accountUID, vaultPath: binding.vaultPath).isEmpty)
	}

	func testUnlockIsRefusedWhileAnOperationRuns() throws {
		try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier).write { db in
			try db.execute(sql: "INSERT INTO maintenanceMode (id, flag, operationID) VALUES (1, 1, 'A')")
		}

		try assertUnlockIsRefused(dbPath: dbPath) { error in
			XCTAssertEqual(.operationRunning, error as? MaintenanceModeError, "\(error)")
		}
	}

	func testUnlockIsRefusedWhenMaintenanceModeCannotBeRead() throws {
		// A directory can't be opened as a database.
		try assertUnlockIsRefused(dbPath: tmpURL) { error in
			XCTAssert(error is VaultDatabaseError, "\(error)")
		}
	}

	func testUnlockIsRefusedWhenDatabaseCannotBeLookedUp() throws {
		let closedDirectoryURL = tmpURL.appendingPathComponent("Closed", isDirectory: true)
		try FileManager.default.createDirectory(at: closedDirectoryURL, withIntermediateDirectories: false, attributes: [.posixPermissions: 0])
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closedDirectoryURL.path)
		}

		try assertUnlockIsRefused(dbPath: closedDirectoryURL.appendingPathComponent("db.sqlite")) { error in
			XCTAssert(error is VaultDatabaseError, "\(error)")
		}
	}

	/// Leaves the masterkey uncached, as the lock before an operation does.
	private func assertUnlockIsRefused(dbPath: URL, errorHandler: (Error) -> Void) throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = nil

		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { errorHandler($0) }
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { errorHandler($0) }
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, rawKey: [UInt8](repeating: 0x55, count: 64), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { errorHandler($0) }

		XCTAssertFalse(vaultManagerMock.createVaultProviderWithUIDMasterkeyCalled)
		XCTAssertFalse(vaultManagerMock.manualUnlockVaultWithUIDKekCalled)
		XCTAssertFalse(vaultManagerMock.manualUnlockVaultWithUIDRawKeyCalled)
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
	}

	func testFailedLastUsedDateOnAutoUnlockLeavesCachedAdapterActive() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = createUnresolvingVaultProvider()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDThrowableError = ErrorMock.test
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock))
		XCTAssertEqual(1, adapterCacheMock.cacheItemIdentifierCallsCount)
		XCTAssert(try XCTUnwrap(fileProviderAdapterManager.moveLeftoverLock(forVaultUID: vaultUID)).hasActiveProvider)
	}

	func testUnlockWithLockedDatabaseFailsAndLeavesLockInactive() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = createUnresolvingVaultProvider()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		let otherPool = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let unlocks: [(String, () throws -> Void)] = [
			("manual", { try self.fileProviderAdapterManager.unlockVault(with: self.domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock) }),
			("automatic", { _ = try self.fileProviderAdapterManager.getAdapter(forDomain: self.domain, dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock) })
		]
		for (description, unlock) in unlocks {
			try otherPool.write { _ in
				XCTAssertThrowsError(try unlock(), description) { error in
					let databaseError = (error as? VaultDatabaseError)?.underlyingError as? DatabaseError
					XCTAssertEqual(.SQLITE_BUSY, databaseError?.resultCode, "\(description): \(error)")
				}
			}
		}
		XCTAssertFalse(vaultManagerMock.manualUnlockVaultWithUIDKekCalled, "Must not cache the masterkey before the files are protected")
		XCTAssert(vaultManagerMock.createVaultProviderWithUIDMasterkeyCalled, "The automatic unlock has to fail at its own write")
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertFalse(try XCTUnwrap(fileProviderAdapterManager.moveLeftoverLock(forVaultUID: vaultUID)).hasActiveProvider)
	}

	func testUnlockOfBoundVaultWithoutVaultProviderFails() {
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = CustomCloudProviderMock()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			guard case MoveLeftoverLockError.missingVaultProvider = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
	}

	func testRelockAndUnlockKeepsLockWithNewToken() throws {
		var cache = [NSFileProviderDomainIdentifier: AdapterCacheItem]()
		adapterCacheMock.getItemIdentifierClosure = { return cache[$0] }
		adapterCacheMock.cacheItemIdentifierClosure = { cache[$1] = $0 }
		adapterCacheMock.removeItemIdentifierClosure = { cache[$0] = nil }
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = createUnresolvingVaultProvider()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		let unlock = {
			try self.fileProviderAdapterManager.unlockVault(with: self.domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock)
		}

		try unlock()
		let firstGeneration = try XCTUnwrap(cache[domain.identifier]?.moveLeftoverLockActivation?.generation)
		fileProviderAdapterManager.forceLockVault(with: domain.identifier)
		XCTAssertFalse(firstGeneration.lock.hasActiveProvider)
		try unlock()
		let secondGeneration = try XCTUnwrap(cache[domain.identifier]?.moveLeftoverLockActivation?.generation)

		XCTAssert(firstGeneration.lock === secondGeneration.lock)
		XCTAssertNotEqual(firstGeneration.token, secondGeneration.token)
		XCTAssert(secondGeneration.lock.hasActiveProvider)
	}

	private func createUnresolvingVaultProvider() -> VaultProviderMock {
		let provider = VaultProviderMock()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		return provider
	}

	/// Seeds a folder into the adapter's database and a lock entry for the vault's binding into the returned main database.
	private func seedLockedVaultWithFolder() throws -> (DatabaseQueue, Int64) {
		let binding = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = binding
		let folderMetadata = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try ItemMetadataDBManager(database: DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)).cacheMetadata(folderMetadata)
		let lockDatabase = try DatabaseQueue()
		try CryptomatorDatabase.migrator.migrate(lockDatabase)
		try withDependencies {
			$0.database = lockDatabase
		} operation: {
			try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: binding.accountUID, cloudProviderType: .s3(type: .custom)))
			_ = try MoveLeftoverLockDBManager().addEntry(accountUID: binding.accountUID, vaultPath: binding.vaultPath, receipt: VaultProviderMock.encodedReceipt())
		}
		return try (lockDatabase, XCTUnwrap(folderMetadata.id))
	}

	private func assertFolderDeleteIsRefused(by adapter: FileProviderAdapterType, folderID: Int64) {
		let deleteRefused = XCTestExpectation()
		adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: domain.identifier, itemID: folderID)) { error in
			XCTAssertEqual(NSCocoaErrorDomain, (error as NSError?)?.domain)
			XCTAssertEqual(CocoaError.Code.fileWriteNoPermission.rawValue, (error as NSError?)?.code)
			deleteRefused.fulfill()
		}
		wait(for: [deleteRefused], timeout: 120.0)
	}

	func testGetAdapterNotCachedAutoUnlockFailsWithoutLockBinding() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = CustomCloudProviderMock()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDThrowableError = ErrorMock.test
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
	}

	func testUnlockVaultFailsWithoutLockBinding() {
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = CustomCloudProviderMock()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDThrowableError = ErrorMock.test
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
	}

	func testGetAdapterNotCachedAutoUnlockMissingMasterkey() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = nil
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.defaultLock, error as? UnlockMonitorError)
		}
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReceivedInvocations)
		XCTAssertFalse(masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDCalled)
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertFalse(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCalled)
	}

	// MARK: Get Adapter - Cached

	func testGetAdapterCachedNoAutoLock() throws {
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = false
		let fileProviderAdapterStub = FileProviderAdapterTypeMock()
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: fileProviderAdapterStub, maintenanceManager: MaintenanceManagerMock(), workingSetObserver: workingSetObservationMock)
		let adapter = try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		XCTAssert(adapter === fileProviderAdapterStub)
		try assertLastUsedDateSet()
	}

	func testGetAdapterCachedShouldAutoLock() throws {
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		let fileProviderAdapterStub = FileProviderAdapterTypeMock()
		let maintenanceManagerMock = MaintenanceManagerMock()
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: fileProviderAdapterStub, maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.defaultLock, error as? UnlockMonitorError)
		}
		XCTAssertEqual(1, maintenanceManagerMock.performWhileNoTaskRunsCallsCount)
		XCTAssertEqual([domain.identifier], adapterCacheMock.removeItemIdentifierReceivedInvocations)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
	}

	func testGetAdapterCachedShouldAutoLockWhileATaskRuns() throws {
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		let fileProviderAdapterStub = FileProviderAdapterTypeMock()
		let maintenanceManagerMock = MaintenanceManagerMock()
		maintenanceManagerMock.performWhileNoTaskRunsThrowableError = ErrorMock.test
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: fileProviderAdapterStub, maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.defaultLock, error as? UnlockMonitorError)
		}
		XCTAssertEqual([domain.identifier], adapterCacheMock.removeItemIdentifierReceivedInvocations)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
	}

	// MARK: Cached Adapter

	func testCachedAdapterReturnsCachedAdapterWithoutCountingAsUse() {
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		let fileProviderAdapterStub = FileProviderAdapterTypeMock()
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: fileProviderAdapterStub, maintenanceManager: MaintenanceManagerMock(), workingSetObserver: workingSetObservationMock)
		let adapter = fileProviderAdapterManager.cachedAdapter(forDomainIdentifier: domain.identifier)
		XCTAssert(adapter === fileProviderAdapterStub)
		XCTAssertFalse(vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDCalled)
		XCTAssertFalse(adapterCacheMock.removeItemIdentifierCalled)
		XCTAssertFalse(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCalled)
	}

	func testCachedAdapterDoesNotUnlockVault() {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		XCTAssertNil(fileProviderAdapterManager.cachedAdapter(forDomainIdentifier: domain.identifier))
		XCTAssertFalse(vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDCalled)
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
	}

	// MARK: Lock Vault

	func testLockVault() {
		fileProviderAdapterManager.forceLockVault(with: domain.identifier)
		XCTAssertEqual([vaultUID], vaultManagerMock.providerShouldUpdateForVaultUIDReceivedInvocations)
		XCTAssertEqual([domain.identifier], adapterCacheMock.removeItemIdentifierReceivedInvocations)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
		XCTAssertEqual(1, notificatorManagerMock.getFileProviderNotificatorForCallsCount)
		XCTAssertEqual(domain.identifier, notificatorManagerMock.getFileProviderNotificatorForReceivedDomain?.identifier)
		XCTAssertEqual(1, fileProviderNotificatorMock.expireContainerChangesCallsCount)
		XCTAssertEqual(1, fileProviderNotificatorMock.relistTrackedContainersCallsCount)
		XCTAssertEqual(1, fileProviderNotificatorMock.refreshWorkingSetCallsCount)
	}

	func testLockVaultExpiresAndRelistsContainersIfRemovingTheMasterkeyFailed() {
		masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDThrowableError = ErrorMock.test
		fileProviderAdapterManager.forceLockVault(with: domain.identifier)
		XCTAssertFalse(fileProviderNotificatorMock.refreshWorkingSetCalled, "The masterkey removal must have thrown")
		XCTAssertEqual(1, fileProviderNotificatorMock.expireContainerChangesCallsCount)
		XCTAssertEqual(1, fileProviderNotificatorMock.relistTrackedContainersCallsCount)
	}

	func testLockVaultRemovesTheMasterkeyIfTheNotificatorLookupFailed() {
		notificatorManagerMock.getFileProviderNotificatorForThrowableError = ErrorMock.test
		fileProviderAdapterManager.forceLockVault(with: domain.identifier)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
	}

	func testGracefulLockVaultReleasesAdapterAndStoresNoMaintenanceMode() async throws {
		try await assertGracefulLockReleasesAdapterAndStoresNoMaintenanceMode()
	}

	func testGracefulLockVaultWhoseMasterkeyRemovalFailsStoresNoMaintenanceMode() async throws {
		masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDThrowableError = ErrorMock.test
		try await assertGracefulLockReleasesAdapterAndStoresNoMaintenanceMode(expectedError: .test)
		XCTAssertEqual([vaultUID], vaultManagerMock.providerShouldUpdateForVaultUIDReceivedInvocations)
	}

	/// Uses a real cache, because the mock keeps every item it received. Uses a real database with its observer, because the lock runs inside a write to it.
	private func assertGracefulLockReleasesAdapterAndStoresNoMaintenanceMode(expectedError: ErrorMock? = nil, file: StaticString = #filePath, line: UInt = #line) async throws {
		let adapterCache = FileProviderAdapterCache()
		let manager = createFileProviderAdapterManager(adapterCache: adapterCache)
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = CustomCloudProviderMock()
		try manager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		weak var observer = adapterCache.getItem(identifier: domain.identifier)?.workingSetObserver as? WorkingSetObserver
		XCTAssertNotNil(observer, file: file, line: line)

		var lockError: Error?
		do {
			try manager.gracefulLockVault(with: domain.identifier)
		} catch {
			lockError = error
		}

		if let expectedError {
			XCTAssertEqual(expectedError, lockError as? ErrorMock, file: file, line: line)
		} else {
			XCTAssertNil(lockError, file: file, line: line)
		}
		XCTAssertNil(adapterCache.getItem(identifier: domain.identifier), file: file, line: line)
		try await waitUntil(file: file, line: line) { observer == nil }
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		try readSynchronously(database) { db in
			XCTAssertEqual(0, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM maintenanceMode"), file: file, line: line)
		}
	}

	func testGracefulLockVaultAdapterNotCached() throws {
		adapterCacheMock.getItemIdentifierReturnValue = nil
		try fileProviderAdapterManager.gracefulLockVault(with: domain.identifier)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
		XCTAssertEqual([vaultUID], vaultManagerMock.providerShouldUpdateForVaultUIDReceivedInvocations)
		XCTAssertEqual(1, fileProviderNotificatorMock.refreshWorkingSetCallsCount)
	}

	func testGracefulLockVaultRefusedByARunningTaskKeepsAdapterAndProviders() {
		let maintenanceManagerMock = MaintenanceManagerMock()
		maintenanceManagerMock.performWhileNoTaskRunsThrowableError = ErrorMock.test
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		XCTAssertThrowsError(try fileProviderAdapterManager.gracefulLockVault(with: domain.identifier)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertFalse(adapterCacheMock.removeItemIdentifierCalled)
		XCTAssertFalse(vaultManagerMock.providerShouldUpdateForVaultUIDCalled)
		XCTAssertFalse(fileProviderNotificatorMock.relistTrackedContainersCalled)
	}

	func testGracefulLockVaultWaitsForRunningAutoUnlock() throws {
		let cache = try assertWaitsForRunningAutoUnlock {
			try self.fileProviderAdapterManager.gracefulLockVault(with: self.domain.identifier)
		}
		XCTAssert(cache.isEmpty)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
	}

	func testForceLockVaultWaitsForRunningAutoUnlock() throws {
		let cache = try assertWaitsForRunningAutoUnlock {
			self.fileProviderAdapterManager.forceLockVault(with: self.domain.identifier)
		}
		XCTAssert(cache.isEmpty)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
	}

	func testAbandonedOperationThatWaitedForAnUnlockLeavesTheVaultUnlocked() throws {
		let maintenanceManagerMock = MaintenanceManagerMock()
		let cache = try assertWaitsForRunningAutoUnlock {
			XCTAssertThrowsError(try self.fileProviderAdapterManager.enableMaintenanceModeAndLockVault(with: self.domain.identifier, maintenanceManager: maintenanceManagerMock, operationID: "A", movesVault: false, isAbandoned: {
				// The operation went away while the unlock ran.
				self.adapterCacheMock.cacheItemIdentifierCalled
			})) { error in
				XCTAssert(error is CancellationError, "\(error)")
			}
		}
		XCTAssertFalse(cache.isEmpty)
		XCTAssert(maintenanceManagerMock.enableMaintenanceModeReceivedOperationIDs.isEmpty)
	}

	@discardableResult
	private func assertWaitsForRunningAutoUnlock(_ operation: @escaping () throws -> Void) throws -> [NSFileProviderDomainIdentifier: AdapterCacheItem] {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		return assertWaitsForRunningUnlock({
			_ = try self.fileProviderAdapterManager.getAdapter(forDomain: self.domain, dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock)
		}, operation: operation)
	}

	@discardableResult
	private func assertWaitsForRunningUnlock(_ unlock: @escaping () throws -> Void, operation: @escaping () throws -> Void) -> [NSFileProviderDomainIdentifier: AdapterCacheItem] {
		var cache = [NSFileProviderDomainIdentifier: AdapterCacheItem]()
		adapterCacheMock.getItemIdentifierClosure = { return cache[$0] }
		adapterCacheMock.cacheItemIdentifierClosure = { cache[$1] = $0 }
		adapterCacheMock.removeItemIdentifierClosure = { cache[$0] = nil }
		let unlockReachedVaultManager = DispatchSemaphore(value: 0)
		let unlockMayContinue = DispatchSemaphore(value: 0)
		let pausedVaultProvider: () -> CustomCloudProviderMock = {
			unlockReachedVaultManager.signal()
			unlockMayContinue.wait()
			return CustomCloudProviderMock()
		}
		vaultManagerMock.createVaultProviderWithUIDMasterkeyClosure = { _, _ in pausedVaultProvider() }
		vaultManagerMock.manualUnlockVaultWithUIDKekClosure = { _, _ in pausedVaultProvider() }
		vaultManagerMock.manualUnlockVaultWithUIDRawKeyClosure = { _, _ in pausedVaultProvider() }
		// nonisolated(unsafe): each runs once on the global queue while this thread waits on the semaphores
		nonisolated(unsafe) let unlock = unlock
		nonisolated(unsafe) let operation = operation
		DispatchQueue.global().async {
			try? unlock()
		}
		XCTAssertEqual(.success, unlockReachedVaultManager.wait(timeout: .now() + 120))
		let operationStarted = DispatchSemaphore(value: 0)
		let operationFinished = DispatchSemaphore(value: 0)
		// nonisolated(unsafe): written before `operationFinished` is signaled, read after waiting on it
		nonisolated(unsafe) var operationError: Error?
		DispatchQueue.global().async {
			operationStarted.signal()
			do {
				try operation()
			} catch {
				operationError = error
			}
			operationFinished.signal()
		}
		XCTAssertEqual(.success, operationStarted.wait(timeout: .now() + 120))
		XCTAssertEqual(.timedOut, operationFinished.wait(timeout: .now() + 0.5))
		unlockMayContinue.signal()
		XCTAssertEqual(.success, operationFinished.wait(timeout: .now() + 120))
		XCTAssertNil(operationError)
		XCTAssertEqual(1, adapterCacheMock.cacheItemIdentifierCallsCount)
		return cache
	}

	private func assertLastUsedDateSet() throws {
		let passedLastUsedDate = try XCTUnwrap(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDReceivedArguments?.date)
		XCTAssert(passedLastUsedDate <= Date())
		XCTAssert(passedLastUsedDate > Date().addingTimeInterval(-10))
	}

	// MARK: Unlock Vault

	func testUnlockVault() throws {
		let kek = [UInt8](repeating: 0x55, count: 32)
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = CustomCloudProviderMock()
		try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: kek, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)

		XCTAssertEqual(1, vaultManagerMock.manualUnlockVaultWithUIDKekCallsCount)
		XCTAssertEqual(vaultUID, vaultManagerMock.manualUnlockVaultWithUIDKekReceivedArguments?.vaultUID)
		XCTAssertEqual(kek, vaultManagerMock.manualUnlockVaultWithUIDKekReceivedArguments?.kek)

		XCTAssertEqual(1, adapterCacheMock.cacheItemIdentifierCallsCount)
		let cacheItemIdentifierReceivedArguments = try XCTUnwrap(adapterCacheMock.cacheItemIdentifierReceivedArguments)
		XCTAssertEqual(domain.identifier, cacheItemIdentifierReceivedArguments.identifier)

		try assertLastUsedDateSet()
		XCTAssertEqual(1, fileProviderNotificatorMock.expireContainerChangesCallsCount)
		XCTAssertEqual([domain.identifier], permissionProviderMock.invalidateCachedPermissionsAtReceivedInvocations)
	}

	func testUnlockVaultWithKekVaultManagerFailed() {
		vaultManagerMock.manualUnlockVaultWithUIDKekThrowableError = ErrorMock.test
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertFalse(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCalled)
		XCTAssertEqual([domain.identifier], permissionProviderMock.invalidateCachedPermissionsAtReceivedInvocations, "A failed Hub unlock has already written the subscription state")
	}

	func testUnlockVaultWithRawKeyVaultManagerFailed() {
		vaultManagerMock.manualUnlockVaultWithUIDRawKeyThrowableError = ErrorMock.test
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, rawKey: [UInt8](repeating: 0x55, count: 64), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertFalse(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCalled)
		XCTAssertEqual([domain.identifier], permissionProviderMock.invalidateCachedPermissionsAtReceivedInvocations, "A failed Hub unlock has already written the subscription state")
	}

	// MARK: Vault Lock Status

	func testVaultIsUnlockedAdapterNotCached() {
		adapterCacheMock.getItemIdentifierReturnValue = nil
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = false
		XCTAssertFalse(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
		XCTAssertEqual([domain.identifier], adapterCacheMock.getItemIdentifierReceivedInvocations)
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReceivedInvocations)
		XCTAssertFalse(masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDCalled)
	}

	func testVaultIsUnlockedAdapterNotCachedShouldAutoLock() {
		adapterCacheMock.getItemIdentifierReturnValue = nil
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		XCTAssertFalse(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
		XCTAssertEqual(1, fileProviderNotificatorMock.refreshWorkingSetCallsCount)
	}

	func testVaultIsUnlockedAdapterNotCachedShouldAutoLockRemoveCachedMasterkeyFailed() {
		adapterCacheMock.getItemIdentifierReturnValue = nil
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDThrowableError = ErrorMock.test
		XCTAssertFalse(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
	}

	func testVaultIsUnlockedWaitsForRunningAutoUnlock() throws {
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = false
		var vaultIsUnlocked = false
		try assertWaitsForRunningAutoUnlock {
			vaultIsUnlocked = self.fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: self.domain.identifier)
		}
		XCTAssert(vaultIsUnlocked)
	}

	func testVaultIsUnlockedWaitsForRunningUnlockWithKek() {
		assertVaultIsUnlockedWaitsForRunningUnlock {
			try self.fileProviderAdapterManager.unlockVault(with: self.domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock)
		}
	}

	func testVaultIsUnlockedWaitsForRunningUnlockWithRawKey() {
		assertVaultIsUnlockedWaitsForRunningUnlock {
			try self.fileProviderAdapterManager.unlockVault(with: self.domain.identifier, rawKey: [UInt8](repeating: 0x55, count: 64), dbPath: self.dbPath, delegate: self.localURLProviderMock, notificator: self.fileProviderNotificatorMock, taskRegistrator: self.taskRegistratorMock)
		}
	}

	private func assertVaultIsUnlockedWaitsForRunningUnlock(_ unlock: @escaping () throws -> Void) {
		var lastUsedDateSet = false
		vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDClosure = { _, _ in lastUsedDateSet = true }
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDClosure = { _ in !lastUsedDateSet }
		var vaultIsUnlocked = false
		assertWaitsForRunningUnlock(unlock) {
			vaultIsUnlocked = self.fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: self.domain.identifier)
		}
		XCTAssert(vaultIsUnlocked)
		XCTAssertFalse(masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDCalled)
	}

	func testVaultIsUnlockedAdapterCached() {
		let adapterCacheItem = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: MaintenanceManagerMock(), workingSetObserver: workingSetObservationMock)
		adapterCacheMock.getItemIdentifierReturnValue = adapterCacheItem
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = false
		XCTAssert(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
		XCTAssertEqual([domain.identifier], adapterCacheMock.getItemIdentifierReceivedInvocations)
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReceivedInvocations)
	}

	func testVaultIsUnlockedAutoLocks() {
		let maintenanceManagerMock = MaintenanceManagerMock()
		let adapterCacheItem = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		var cache = [NSFileProviderDomainIdentifier: AdapterCacheItem]()
		cache[domain.identifier] = adapterCacheItem
		adapterCacheMock.getItemIdentifierClosure = { return cache[$0] }
		adapterCacheMock.removeItemIdentifierClosure = { cache[$0] = nil }
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		XCTAssertFalse(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReceivedInvocations)
		XCTAssertEqual(1, maintenanceManagerMock.performWhileNoTaskRunsCallsCount)
		XCTAssert(cache.isEmpty)
	}

	func testVaultIsUnlockedAutoLocksWhileATaskRuns() {
		let maintenanceManagerMock = MaintenanceManagerMock()
		maintenanceManagerMock.performWhileNoTaskRunsThrowableError = ErrorMock.test
		let adapterCacheItem = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		var cache = [NSFileProviderDomainIdentifier: AdapterCacheItem]()
		cache[domain.identifier] = adapterCacheItem
		adapterCacheMock.getItemIdentifierClosure = { return cache[$0] }
		adapterCacheMock.removeItemIdentifierClosure = { cache[$0] = nil }
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		XCTAssertFalse(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
		XCTAssert(cache.isEmpty)
	}

	func testPerformWhileUnlockedRunsOnlyForAnUnlockedVault() {
		var cache = [domain.identifier: AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: MaintenanceManagerMock(), workingSetObserver: workingSetObservationMock)]
		adapterCacheMock.getItemIdentifierClosure = { return cache[$0] }
		adapterCacheMock.removeItemIdentifierClosure = { cache[$0] = nil }
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = false
		var bodyRunCount = 0
		XCTAssert(fileProviderAdapterManager.performWhileUnlocked(domainIdentifier: domain.identifier) { bodyRunCount += 1 })
		XCTAssertEqual(1, bodyRunCount)

		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		XCTAssertFalse(fileProviderAdapterManager.performWhileUnlocked(domainIdentifier: domain.identifier) { bodyRunCount += 1 })
		XCTAssertEqual(1, bodyRunCount)
	}

	// MARK: Delayed Edits

	private let filePath = CloudPath("/File")
	/// Named after the hash of "Cloud".
	private let copyPath = CloudPath("/File (B977B)")
	/// Named after the hash of "First".
	private let firstEditCopyPath = CloudPath("/File (A151C)")

	func testSaveMadeWhileTheVaultWasLockedIsUploadedAtTheUnlock() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let (database, _) = try seedUnreportedEdit()

		try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

		XCTAssertEqual(["fetch /File", "replace /File Edit"], cloud.requests)
		try assertSettled(database)
	}

	func testSaveMadeWhileTheVaultWasLockedKeepsANewerCloudVersion() async throws {
		let cloud = createCloud(lastModifiedDate: Date(timeIntervalSince1970: 20))
		let (database, _) = try seedUnreportedEdit()

		try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

		XCTAssertEqual(["create /File (B977B) Cloud", "replace /File Edit"], cloud.uploads)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
		XCTAssert(fileProviderNotificatorMock.requestRelistOfReceivedInvocations.contains([.rootContainer]), "Files never learned of the copy")
		try assertSettled(database)
	}

	func testSaveThatUnlocksTheVaultItselfIsUploadedOnce() async throws {
		try await assertSaveThatUnlocksTheVaultIsUploadedOnce(cloudDate: Self.baseDate, expectedUploads: ["replace /File Edit"])
	}

	func testSaveThatUnlocksTheVaultItselfKeepsANewerCloudVersion() async throws {
		try await assertSaveThatUnlocksTheVaultIsUploadedOnce(cloudDate: Date(timeIntervalSince1970: 20), expectedUploads: ["create /File (B977B) Cloud", "replace /File Edit"])
	}

	private func assertSaveThatUnlocksTheVaultIsUploadedOnce(cloudDate: Date, expectedUploads: [String], file: StaticString = #filePath, line: UInt = #line) async throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		// The upload that the unlock scheduled can run before Files reports the save.
		for finishesBeforeTheReport in [false, true] {
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: cloudDate)
			let (database, localURL) = try seedUnreportedEdit()
			vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = cloud.provider
			let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())

			let adapter = try XCTUnwrap(manager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock) as? FileProviderAdapter, file: file, line: line)
			if finishesBeforeTheReport {
				await awaitDelayedUploads(of: adapter)
			}
			adapter.itemChanged(at: localURL)
			await awaitDelayedUploads(of: adapter)

			XCTAssertEqual(expectedUploads, cloud.uploads, "Finished before the report: \(finishesBeforeTheReport)", file: file, line: line)
			try assertSettled(database, file: file, line: line)

			try Data("Later edit".utf8).write(to: localURL)
			adapter.itemChanged(at: localURL)
			await awaitDelayedUploads(of: adapter)
			XCTAssertEqual(expectedUploads + ["replace /File Later edit"], cloud.uploads, "Took a later save for the registered one", file: file, line: line)
		}
	}

	/// The access before a save into a locked vault can't be recorded.
	func testOnlyAManualUnlockProtectsASaveLongAfterTheLastAccessByIdentifier() async throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		for (isAutomatic, expectedUploads) in [(false, ["create /File (B977B) Cloud", "replace /File Edit"]), (true, ["replace /File Edit"])] {
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = cloud.provider
			let (database, localURL) = try seedUnreportedEdit()
			try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: localURL, ofItemWithID: getItemID(ofFileAt: localURL))
			let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())

			let adapter: FileProviderAdapter
			if isAutomatic {
				adapter = try XCTUnwrap(manager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock) as? FileProviderAdapter)
			} else {
				adapter = try createUnlock(of: manager, providing: cloud)()
			}
			await awaitDelayedUploads(of: adapter)

			XCTAssertEqual(expectedUploads, cloud.uploads, "Automatic: \(isAutomatic)")
			try assertSettled(database)
		}
	}

	/// The access before the save can be the one that needs the unlock. A manual unlock can also fail after it cached the masterkey.
	func testSaveAfterAFailedUnlockIsProtectedOnceAnAutomaticOneSucceeds() async throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		for isAutomatic in [false, true] {
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			let (database, localURL) = try seedUnreportedEdit()
			try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: localURL, ofItemWithID: getItemID(ofFileAt: localURL))
			let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
			let getAdapter = { [domain, dbPath, localURLProviderMock, fileProviderNotificatorMock, taskRegistratorMock] in
				try manager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock!, notificator: fileProviderNotificatorMock!, taskRegistrator: taskRegistratorMock!)
			}

			// Without the vault's provider, the bound vault can't be unlocked.
			vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
			vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = CustomCloudProviderMock()
			if isAutomatic {
				XCTAssertThrowsError(try getAdapter())
			} else {
				let fileID = try getItemID(ofFileAt: localURL)
				vaultManagerMock.manualUnlockVaultWithUIDKekClosure = { _, _ in
					XCTAssertEqual(.full, try database.read { try LocalCachedFileInfo.fetchOne($0, key: fileID)?.protection }, "The extension can end once this has cached the masterkey")
					return cloud.provider
				}
				XCTAssertThrowsError(try createUnlock(of: manager, providing: cloud)())
				vaultManagerMock.manualUnlockVaultWithUIDKekClosure = nil
			}
			vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = nil
			vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = cloud.provider
			let adapter = try XCTUnwrap(getAdapter() as? FileProviderAdapter)
			await awaitDelayedUploads(of: adapter)

			XCTAssertEqual(["create /File (B977B) Cloud", "replace /File Edit"], cloud.uploads, "Automatic: \(isAutomatic)")
			try assertSettled(database)
		}
	}

	func testSaveThatTheUnlockCouldNotRegisterIsUploadedOnceReported() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let (database, localURL) = try seedUnreportedEdit()
		try await database.write { db in
			try db.execute(sql: "CREATE TRIGGER refuseInsert BEFORE INSERT ON uploadTasks BEGIN SELECT RAISE(ABORT, 'Disk full'); END")
		}
		let adapter = try createUnlock(providing: cloud)()
		await awaitDelayedUploads(of: adapter)
		XCTAssert(cloud.uploads.isEmpty)
		try await database.write { db in
			try db.execute(sql: "DROP TRIGGER refuseInsert")
		}

		adapter.itemChanged(at: localURL)
		await awaitDelayedUploads(of: adapter)

		XCTAssertEqual(["replace /File Edit"], cloud.uploads)
		try assertSettled(database)
	}

	/// Some apps give a file its earlier modification date back after they saved it.
	func testLaterSaveWithTheDateOfTheRecoveredOneIsUploaded() async throws {
		for unlocksTheVaultAgain in [false, true] {
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			let (database, localURL) = try seedUnreportedEdit()
			let recoveredDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: localURL.path)[.modificationDate] as? Date)
			var adapter = try createUnlock(providing: cloud)()
			await awaitDelayedUploads(of: adapter)
			try Data("Later edit".utf8).write(to: localURL)
			try FileManager.default.setAttributes([.modificationDate: recoveredDate], ofItemAtPath: localURL.path)
			if unlocksTheVaultAgain {
				adapter = try createUnlock(providing: cloud)()
				await awaitDelayedUploads(of: adapter)
			}

			adapter.itemChanged(at: localURL)
			await awaitDelayedUploads(of: adapter)

			XCTAssertEqual(["replace /File Edit", "replace /File Later edit"], cloud.uploads, "Unlocked again: \(unlocksTheVaultAgain)")
			try assertSettled(database)
		}
	}

	func testExtensionThatEndedAfterTheRegistrationFinishesTheUploadAtTheNextUnlock() async throws {
		try await assertNextUnlockFinishesTheUpload(cloudContents: [filePath: "Cloud"], expectedCreatedPaths: [copyPath], expectedPaths: [filePath, copyPath])
	}

	func testExtensionThatEndedAfterTheCopyStoresNoOtherCopy() async throws {
		try await assertNextUnlockFinishesTheUpload(cloudContents: [filePath: "Cloud", copyPath: "Cloud"], expectedCreatedPaths: [], expectedPaths: [filePath, copyPath])
	}

	func testExtensionThatEndedAfterTheEditReachedTheCloudStoresNoCopy() async throws {
		try await assertNextUnlockFinishesTheUpload(cloudContents: [filePath: "Edit"], expectedCreatedPaths: [], expectedPaths: [filePath])
	}

	/// Seeds the database and the cloud as the process left them, because an adapter of this test would go on running.
	private func assertNextUnlockFinishesTheUpload(cloudContents: [CloudPath: String], expectedCreatedPaths: [CloudPath], expectedPaths: [CloudPath], file: StaticString = #filePath, line: UInt = #line) async throws {
		let cloud = CloudStub()
		for (cloudPath, content) in cloudContents {
			cloud[cloudPath] = CloudStub.File(content: content, lastModifiedDate: Date(timeIntervalSince1970: 20))
		}
		let (database, _) = try seedUnreportedEdit()
		let uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: ItemMetadataDBManager(database: database))
		for itemID in try uploadTaskManager.getIDsOfItemsWithUnreportedEdits() {
			XCTAssertNotNil(try uploadTaskManager.restartUpload(forItemWithID: itemID), file: file, line: line)
		}

		try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

		XCTAssertEqual("Edit", cloud[filePath]?.content, file: file, line: line)
		XCTAssertEqual(expectedCreatedPaths, cloud.createdPaths, file: file, line: line)
		XCTAssertEqual(expectedPaths, [filePath, copyPath].filter { cloud[$0] != nil }, file: file, line: line)
		try assertSettled(database, file: file, line: line)
	}

	/// On the main actor, so that both adapters' uploads are submitted before the first one runs.
	@MainActor
	func testTwoAdaptersStoreTheSameCopyOnce() async throws {
		let cloud = createCloud(lastModifiedDate: Date(timeIntervalSince1970: 20))
		let (database, _) = try seedUnreportedEdit()
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		let unlock = createUnlock(of: manager, providing: cloud)

		let firstAdapter = try unlock()
		manager.forceLockVault(with: domain.identifier)
		let secondAdapter = try unlock()
		XCTAssert(firstAdapter !== secondAdapter)
		XCTAssert(cloud.requests.isEmpty)
		await awaitDelayedUploads(of: firstAdapter)
		await awaitDelayedUploads(of: secondAdapter)

		XCTAssertEqual([copyPath], cloud.createdPaths)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
		try assertSettled(database)
	}

	// MARK: Files under Several Names

	/// The save that unlocked the vault is reported only afterwards.
	func testSavesMadeWhileTheVaultWasLockedAreUploadedOnceAtTheUnlock() async throws {
		let edit = "replace /File Edit"
		let copyAndEdit = ["create /File (B977B) Cloud", edit]
		let saves: [String: ([String], (CachedFileDBManager, URL) throws -> URL)] = [
			"Restored date": ([edit], { _, localURL in
				try localURL.saveEdit()
				return localURL
			}),
			"Old name": ([edit], { cachedFileManager, localURL in
				let otherURL = self.otherURL(besides: localURL)
				XCTAssert(try cachedFileManager.prepareFile(for: self.getItemID(ofFileAt: localURL), at: otherURL).wasCloned)
				try otherURL.saveEdit()
				return otherURL
			}),
			"Evicted file": (copyAndEdit, { cachedFileManager, localURL in
				try cachedFileManager.evictCachedFile(for: self.getItemID(ofFileAt: localURL))
				try Data("Edit".utf8).write(to: localURL)
				return localURL
			})
		]
		for (message, (expectedUploads, save)) in saves {
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			let (database, localURL) = try seedUploadedFile()
			let savedURL = try save(createCachedFileManager(for: database), localURL)

			let adapter = try createUnlock(providing: cloud)()
			await awaitDelayedUploads(of: adapter)
			XCTAssertEqual(expectedUploads, cloud.uploads, "\(message), before the report")
			adapter.itemChanged(at: savedURL)
			await awaitDelayedUploads(of: adapter)

			XCTAssertEqual(expectedUploads, cloud.uploads, message)
			XCTAssertEqual("Edit", cloud[filePath]?.content, message)
			XCTAssertEqual(expectedUploads == copyAndEdit ? "Cloud" : nil, cloud[copyPath]?.content, message)
			try assertSettled(database)
		}
	}

	func testLateReportsOfSavesUnderBothNamesUploadNothingAgain() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let (database, localURL) = try seedUploadedFile()
		let otherURL = otherURL(besides: localURL)
		_ = try createCachedFileManager(for: database).prepareFile(for: getItemID(ofFileAt: localURL), at: otherURL)
		try localURL.saveEdit("First")
		try otherURL.saveEdit("Second")
		let adapter = try createUnlock(providing: cloud)()
		await awaitDelayedUploads(of: adapter)

		for url in [localURL, otherURL] {
			adapter.itemChanged(at: url)
			await awaitDelayedUploads(of: adapter)
		}

		try assertSecondEditIsUploadedAfterTheFirst(cloud, database)
	}

	func testEditsUnderBothNamesMadeOfflineAreUploadedAfterEachOther() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		cloud.onRequest { _ in throw CloudProviderError.noInternetConnection }
		let (database, localURL) = try seedUploadedFile()
		let adapter = try createUnlock(providing: cloud)()
		for (url, content) in [(localURL, "First"), (otherURL(besides: localURL), "Second")] {
			try Data(content.utf8).write(to: url)
			adapter.itemChanged(at: url)
			await awaitDelayedUploads(of: adapter)
		}
		XCTAssert(cloud.uploads.isEmpty)
		cloud.onRequest { _ in }

		try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

		try assertSecondEditIsUploadedAfterTheFirst(cloud, database)
	}

	func testSaveUnderAnotherNameIsUploadedAfterAnEarlierSaveWithoutAReport() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let (database, localURL) = try seedUploadedFile()
		let adapter = try createUnlock(providing: cloud)()
		await awaitDelayedUploads(of: adapter)
		let otherURL = otherURL(besides: localURL)
		try Data("First".utf8).write(to: localURL)
		try await Task.sleep(for: .milliseconds(10))
		try Data("Second".utf8).write(to: otherURL)

		adapter.itemChanged(at: otherURL)
		await awaitDelayedUploads(of: adapter)

		try assertSecondEditIsUploadedAfterTheFirst(cloud, database)

		adapter.itemChanged(at: localURL)
		await awaitDelayedUploads(of: adapter)

		try assertSecondEditIsUploadedAfterTheFirst(cloud, database)
	}

	func testSaveUnderAnotherNameBehindAFailedUploadIsUploadedWithoutARetry() async throws {
		for error in [CloudProviderError.noInternetConnection, .quotaInsufficient] {
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			cloud.onRequest { _ in throw error }
			let (database, localURL) = try seedUploadedFile()
			let adapter = try createUnlock(providing: cloud)()
			try Data("First".utf8).write(to: localURL)
			adapter.itemChanged(at: localURL)
			await awaitDelayedUploads(of: adapter)
			XCTAssertEqual("Cloud", cloud[filePath]?.content)
			cloud.onRequest { _ in }
			fileProviderNotificatorMock.signalUpdateForReceivedInvocations.removeAll()

			let otherURL = otherURL(besides: localURL)
			try Data("Second".utf8).write(to: otherURL)
			adapter.itemChanged(at: otherURL)
			await awaitDelayedUploads(of: adapter)

			try assertSecondEditIsUploadedAfterTheFirst(cloud, database)
			let signalledStatuses = fileProviderNotificatorMock.signalUpdateForReceivedInvocations.compactMap { ($0 as? FileProviderItem)?.metadata.statusCode }
			XCTAssertEqual([.isUploaded, .isUploading, .isUploaded], signalledStatuses, "Files would show the second upload as finished")
		}
	}

	func testSaveUnderAnotherNameDuringThePackageImportIsUploadedNext() async throws {
		let packageURL = tmpURL.appendingPathComponent("Design Notes.rtfd", isDirectory: true)
		try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: false)
		try Data("First".utf8).write(to: packageURL.appendingPathComponent("File"))
		let cloud = CloudStub()
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		localURLProviderMock.domainIdentifier = domain.identifier
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { [tmpURL] identifier in
			identifier.databaseValue.map { tmpURL!.appendingPathComponent("\($0)", isDirectory: true) }
		}
		let adapter = try createUnlock(providing: cloud)()
		cloud.onRequest { [tmpURL] request in
			guard request == "create /Design Notes.rtfd/File First" else {
				return
			}
			let fileID = try await database.read { try XCTUnwrap(Int64.fetchOne($0, sql: "SELECT id FROM itemMetadata WHERE name = 'File'")) }
			let otherURL = tmpURL!.appendingPathComponent("\(fileID)/Old Name")
			try Data("Second".utf8).write(to: otherURL)
			adapter.itemChanged(at: otherURL)
		}

		_ = try await adapter.importDocument(at: packageURL, toParentItemIdentifier: .rootContainer)
		await awaitDelayedUploads(of: adapter)

		XCTAssertEqual("Second", cloud[CloudPath("/Design Notes.rtfd/File")]?.content)
		XCTAssertEqual("First", cloud[CloudPath("/Design Notes.rtfd/File (A151C)")]?.content)
		try assertSettled(database)
	}

	func testFirstUnlockAfterTheUpdateUploadsOnlyALeftoverThatIsNewerThanTheKnownVersion() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let (database, localURL) = try seedUploadedFile(recordsGenerationIdentifier: false)
		let outdatedURL = localURL.deletingLastPathComponent().appendingPathComponent("Outdated")
		try write("Outdated", to: outdatedURL, lastModifiedDate: Date().addingTimeInterval(-60))
		try write("Edit", to: otherURL(besides: localURL), lastModifiedDate: Date().addingTimeInterval(1))

		try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

		XCTAssertEqual(["create /File (B977B) Cloud", "replace /File Edit"], cloud.uploads)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
		XCTAssertEqual("Cloud", cloud[copyPath]?.content)
		XCTAssertEqual("Outdated", try String(contentsOf: outdatedURL, encoding: .utf8))
		try assertSettled(database)
	}

	/// Version 3.3.0 could be ended between the record of a save and the entry of its file.
	func testSaveWhoseRegistrationBrokeOffIsUploadedAtTheUnlock() async throws {
		let errors: [NSFileProviderError.Code?] = [nil, .serverUnreachable, .insufficientQuota]
		for error in errors {
			for isUnderAnotherName in [false, true] {
				let message = "Failure: \(String(describing: error)), another name: \(isUnderAnotherName)"
				try setUpNewDatabase()
				let cloud = createCloud(lastModifiedDate: Self.baseDate)
				let (database, localURL) = try seedUploadedFile("Edit")
				let fileID = try getItemID(ofFileAt: localURL)
				_ = try await database.write { try LocalCachedFileInfo.deleteOne($0, key: fileID) }
				let itemMetadata = try ItemMetadataDBManager(database: database).setStatusCode(to: error == nil ? .isUploading : .uploadError, forItemWithID: fileID)
				try database.insertUploadTaskRecord(for: itemMetadata, error: error.map { NSFileProviderError($0) as NSError })
				if isUnderAnotherName {
					try FileManager.default.moveItem(at: localURL, to: otherURL(besides: localURL))
				}

				try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

				XCTAssertEqual(["create /File (B977B) Cloud", "replace /File Edit"], cloud.uploads, message)
				XCTAssertEqual("Edit", cloud[filePath]?.content, message)
				try assertSettled(database)
			}
		}
	}

	/// Neither the entry of version 3.3.0 nor a record without one tells the document apart from what a broken-off save leaves.
	func testEditOfADocumentNamedLikeATemporaryFileIsUploadedAtTheUnlock() async throws {
		let name = "File.sb-0123abcd-ABCDEF"
		for hasOnlyARecord in [false, true] {
			try setUpNewDatabase()
			let cloud = CloudStub()
			cloud[CloudPath("/\(name)")] = CloudStub.File(content: "Cloud")
			let (database, localURL) = try seedUploadedFile(hasOnlyARecord ? "Edit" : "Cloud", named: name, recordsGenerationIdentifier: false)
			let fileID = try getItemID(ofFileAt: localURL)
			if hasOnlyARecord {
				_ = try await database.write { try LocalCachedFileInfo.deleteOne($0, key: fileID) }
				try database.insertUploadTaskRecord(for: ItemMetadataDBManager(database: database).setStatusCode(to: .isUploading, forItemWithID: fileID))
			} else {
				_ = try await database.write { try LocalCachedFileInfo.updateAll($0, LocalCachedFileInfo.Columns.lastModifiedDate.set(to: nil)) }
				try await awaitDelayedUploads(of: createUnlock(providing: cloud)())
				XCTAssertEqual([], cloud.uploads)
				try localURL.saveEdit()
			}

			try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

			XCTAssertEqual("Edit", cloud[CloudPath("/\(name)")]?.content, "Only a record: \(hasOnlyARecord)")
			try assertSettled(database)
		}
	}

	/// The mapping changed the file's generation identifier.
	func testFileThatAnAppOnlyMappedWhileTheVaultWasLockedIsNotUploaded() async throws {
		let cloud = createCloud(lastModifiedDate: Date(timeIntervalSince1970: 20))
		let (database, localURL) = try seedUploadedFile(recordedHash: .contentHash)
		let recordedGeneration = try localURL.generationIdentifier()
		try WritableMapping(of: localURL).unmap()
		let currentGeneration = try XCTUnwrap(localURL.generationIdentifier())
		XCTAssertNotEqual(recordedGeneration, currentGeneration)

		try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

		XCTAssertEqual([], cloud.requests, "An upload would find its contents in the cloud, but fail without a connection")
		try assertSettled(database)
		let cachedFileManager = createCachedFileManager(for: database)
		XCTAssertEqual(currentGeneration, try cachedFileManager.getLocalCachedFileInfo(for: getItemID(ofFileAt: localURL))?.generationIdentifier)
		try cachedFileManager.clearCache()
		XCTAssertFalse(FileManager.default.fileExists(atPath: localURL.path))
	}

	/// Going back to the version before the edit is an edit as well, because the cloud can hold the version in between.
	func testUndoOfAnUploadWhoseAnswerWasLostIsUploadedAtTheUnlock() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let (database, localURL) = try seedUploadedFile(recordedHash: .contentHash)
		let adapter = try createUnlock(providing: cloud)()
		let respond = try XCTUnwrap(cloud.provider.uploadFileResponse)
		cloud.provider.uploadFileResponse = { localURL, cloudPath, mode in
			_ = try await respond(localURL, cloudPath, mode)
			throw CloudProviderError.noInternetConnection
		}
		try localURL.saveEdit("First")
		adapter.itemChanged(at: localURL)
		await awaitDelayedUploads(of: adapter)
		XCTAssertEqual(["replace /File First"], cloud.uploads)
		cloud.provider.uploadFileResponse = respond

		try localURL.saveEdit("Cloud")
		try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

		XCTAssertEqual("Cloud", cloud[filePath]?.content)
		XCTAssertEqual("First", cloud[firstEditCopyPath]?.content)
		try assertSettled(database)
	}

	/// A listing in the meantime must not take the earlier contents for the version that the entry describes.
	func testUndoDuringTheRetryOfASaveThatCouldNotBeRegisteredIsUploadedNext() async throws {
		for recordedHash in [LocalCachedFileInfo.Columns.contentHash, .downloadedContentHash] {
			let message = "Recorded: \(recordedHash)"
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			let (database, localURL) = try seedUploadedFile(recordedHash: recordedHash)
			let adapter = try createUnlock(providing: cloud)()
			let cachedFileManager = createCachedFileManager(for: database)
			try await reportSaveThatCannotBeRegistered("First", at: localURL, to: adapter, database)
			cloud.onRequest { request in
				if request == "replace /File First" {
					try localURL.saveEdit("Cloud")
					try cachedFileManager.clearCache()
				}
			}

			try adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: domain.identifier, itemID: getItemID(ofFileAt: localURL)))
			await awaitDelayedUploads(of: adapter)

			XCTAssertEqual(["replace /File First", "replace /File Cloud"], cloud.uploads, message)
			XCTAssertEqual("Cloud", try String(contentsOf: localURL, encoding: .utf8), message)
			try assertSettled(database)
		}
	}

	func testUndoInACloneOfASaveThatCouldNotBeRegisteredIsUploadedAtTheUnlock() async throws {
		for (isRetriedOffline, recordedHash) in [(false, .contentHash), (true, .contentHash), (false, .downloadedContentHash), (true, .downloadedContentHash)] as [(Bool, LocalCachedFileInfo.Columns)] {
			let message = "Retried: \(isRetriedOffline), recorded: \(recordedHash)"
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			let (database, localURL) = try seedUploadedFile(recordedHash: recordedHash)
			let fileID = try getItemID(ofFileAt: localURL)
			let adapter = try createUnlock(providing: cloud)()
			try await reportSaveThatCannotBeRegistered("First", at: localURL, to: adapter, database)
			if isRetriedOffline {
				cloud.onRequest { _ in throw CloudProviderError.noInternetConnection }
				adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: domain.identifier, itemID: fileID))
				await awaitDelayedUploads(of: adapter)
				cloud.onRequest { _ in }
			}
			let cachedFileManager = createCachedFileManager(for: database)
			let otherURL = otherURL(besides: localURL)
			XCTAssert(try cachedFileManager.prepareFile(for: fileID, at: otherURL).wasCloned, message)
			XCTAssertEqual("First", try String(contentsOf: otherURL, encoding: .utf8), message)

			try otherURL.saveEdit("Cloud")
			try cachedFileManager.clearCache()
			XCTAssertEqual("Cloud", try? String(contentsOf: otherURL, encoding: .utf8), "\(message): removed the only copy of the edit")
			try await awaitDelayedUploads(of: createUnlock(providing: cloud)())

			XCTAssertEqual(["replace /File First", "create /File (A151C) First", "replace /File Cloud"], cloud.uploads, message)
			try assertSettled(database)
		}
	}

	/// Refuses the new entry of the file, but not the record of the failure, so that Retry can send the save.
	private func reportSaveThatCannotBeRegistered(_ content: String, at localURL: URL, to adapter: FileProviderAdapter, _ database: DatabaseWriter, file: StaticString = #filePath, line: UInt = #line) async throws {
		try localURL.saveEdit(content)
		try await database.write { try $0.execute(sql: "CREATE TRIGGER refuseEntry BEFORE UPDATE ON cachedFiles BEGIN SELECT RAISE(ABORT, 'Refused'); END") }
		adapter.itemChanged(at: localURL)
		await adapter.awaitWorkflows()
		try await database.write { try $0.execute(sql: "DROP TRIGGER refuseEntry") }
		try readSynchronously(database) { db in
			XCTAssertEqual([NSFileProviderError.noSuchItem.rawValue], try UploadTaskRecord.fetchAll(db).map(\.uploadErrorCode), file: file, line: line)
		}
	}

	/// The app gives the file its earlier date back, so nothing shows the save until its report.
	func testFirstSaveAfterTheUpdateIsUploadedOnceWhenItsReportFollowsTheUnlock() async throws {
		let earlierFailures: [NSFileProviderError.Code?] = [nil, .serverUnreachable, .insufficientQuota]
		for earlierFailure in earlierFailures {
			for isUnderAnotherName in [false, true] {
				for finishesBeforeTheReport in [false, true] {
					let message = "Failure: \(String(describing: earlierFailure)), another name: \(isUnderAnotherName), finished: \(finishesBeforeTheReport)"
					try setUpNewDatabase()
					let cloud = createCloud(lastModifiedDate: Self.baseDate)
					let (database, localURL) = try seedUploadedFile(earlierFailure == nil ? "Cloud" : "First", recordsGenerationIdentifier: false)
					if let earlierFailure = earlierFailure {
						try seedFailedUpload(ofItemWithID: getItemID(ofFileAt: localURL), error: NSFileProviderError(earlierFailure), in: database)
					}
					let otherURL = otherURL(besides: localURL)
					try write("Outdated", to: otherURL, lastModifiedDate: Date().addingTimeInterval(-60))
					let savedURL = isUnderAnotherName ? otherURL : localURL
					try savedURL.saveEdit()

					let adapter = try createUnlock(providing: cloud)()
					if finishesBeforeTheReport {
						await awaitDelayedUploads(of: adapter)
					}
					adapter.itemChanged(at: savedURL)
					await awaitDelayedUploads(of: adapter)

					let isBehindAnotherEdit = earlierFailure != nil && isUnderAnotherName
					XCTAssertEqual(isBehindAnotherEdit ? ["replace /File First", "create /File (A151C) First", "replace /File Edit"] : isUnderAnotherName ? ["create /File (B977B) Cloud", "replace /File Edit"] : ["replace /File Edit"], cloud.uploads, message)
					XCTAssertEqual("Edit", cloud[filePath]?.content, message)
					XCTAssertEqual(isBehindAnotherEdit ? "First" : nil, cloud[firstEditCopyPath]?.content, message)
					try assertSettled(database)
				}
			}
		}
	}

	func testImportThatWasInterruptedBeforeItsRowWasWrittenStillOpens() async throws {
		let (database, localURL) = try seedUploadedFile("Import")
		let fileID = try getItemID(ofFileAt: localURL)
		try await database.write { db in
			_ = try LocalCachedFileInfo.deleteOne(db, key: fileID)
			try db.execute(sql: "UPDATE itemMetadata SET isPlaceholderItem = 1, statusCode = 'isUploading' WHERE id = ?", arguments: [fileID])
		}
		let fullVersionChecker = FullVersionCheckerMock()
		fullVersionChecker.isFullVersion = true
		let adapter = try withDependencies {
			$0.fullVersionChecker = fullVersionChecker
		} operation: {
			try createUnlock(providing: CloudStub())()
		}
		await adapter.awaitWorkflows()

		try await adapter.startProvidingItem(at: localURL)

		XCTAssertEqual("Import", try String(contentsOf: localURL, encoding: .utf8))
	}

	private func assertSecondEditIsUploadedAfterTheFirst(_ cloud: CloudStub, _ database: DatabaseWriter, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertEqual(["replace /File First", "create /File (A151C) First", "replace /File Second"], cloud.uploads, file: file, line: line)
		XCTAssertEqual("Second", cloud[filePath]?.content, file: file, line: line)
		XCTAssertEqual("First", cloud[firstEditCopyPath]?.content, file: file, line: line)
		try assertSettled(database, file: file, line: line)
	}

	private func createCachedFileManager(for database: DatabaseWriter) -> CachedFileDBManager {
		return CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: providerIdentifier), storageFolder: StorageFolder(url: tmpURL))
	}

	private func getItemID(ofFileAt localURL: URL) throws -> Int64 {
		return try XCTUnwrap(Int64(localURL.deletingLastPathComponent().lastPathComponent))
	}

	private func otherURL(besides localURL: URL) -> URL {
		return localURL.deletingLastPathComponent().appendingPathComponent("Old Name")
	}

	private func write(_ content: String, to url: URL, lastModifiedDate: Date) throws {
		try Data(content.utf8).write(to: url)
		try FileManager.default.setAttributes([.modificationDate: lastModifiedDate], ofItemAtPath: url.path)
	}

	private func seedFailedUpload(ofItemWithID id: Int64, error: NSFileProviderError, in database: DatabaseWriter) throws {
		let itemMetadata = try ItemMetadataDBManager(database: database).setStatusCode(to: .uploadError, forItemWithID: id)
		try database.write { db in
			try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: Date(), uploadErrorCode: error.errorCode, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: Date(), baseCloudDate: Self.baseDate).insert(db)
		}
	}

	private func createCloud(lastModifiedDate: Date) -> CloudStub {
		let cloud = CloudStub()
		cloud[filePath] = CloudStub.File(content: "Cloud", lastModifiedDate: lastModifiedDate)
		return cloud
	}

	/// Uses a real cache, because the mock hands back no adapter that is cached.
	private func createUnlock(of manager: FileProviderAdapterManager? = nil, providing cloud: CloudStub) -> () throws -> FileProviderAdapter {
		let manager = manager ?? createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = cloud.provider
		return { [domain, dbPath, localURLProviderMock, fileProviderNotificatorMock, taskRegistratorMock] in
			try manager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock!, notificator: fileProviderNotificatorMock!, taskRegistrator: taskRegistratorMock!)
			return try XCTUnwrap(manager.cachedAdapter(forDomainIdentifier: domain.identifier) as? FileProviderAdapter)
		}
	}

	private func awaitDelayedUploads(of adapter: FileProviderAdapter) async {
		await adapter.awaitWorkflows()
		// A finished upload can release one that waited for the same item.
		await adapter.awaitWorkflows()
	}

	private func setUpNewDatabase() throws {
		try FileManager.default.removeItem(at: tmpURL)
		try FileManager.default.createDirectory(at: tmpURL, withIntermediateDirectories: false)
	}

	/// Seeds an uploaded file that an editor saved again while the vault was locked. Its row comes from an earlier version, so only the date shows the save.
	private func seedUnreportedEdit() throws -> (DatabaseWriter, localURL: URL) {
		return try seedUploadedFile("Edit", cachingDate: Date().addingTimeInterval(-60), recordsGenerationIdentifier: false)
	}

	/**
	 - Parameter cachingDate: `nil` for now, which leaves the file without an edit.
	 - Parameter recordedHash: The column that gets the hash of the file. `nil` for none.
	 */
	private func seedUploadedFile(_ content: String = "Cloud", named name: String = "File", in parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue, cachingDate: Date? = nil, recordsGenerationIdentifier: Bool = true, recordedHash: LocalCachedFileInfo.Columns? = nil) throws -> (DatabaseWriter, localURL: URL) {
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let fileMetadata = ItemMetadata(name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: Self.baseDate, statusCode: .isUploaded, isPlaceholderItem: false)
		try ItemMetadataDBManager(database: database).cacheMetadata(fileMetadata)
		let fileID = try XCTUnwrap(fileMetadata.id)
		localURLProviderMock.domainIdentifier = domain.identifier
		let itemDirectory = tmpURL.appendingPathComponent("\(fileID)", isDirectory: true)
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		let localURL = itemDirectory.appendingPathComponent(name)
		try Data(content.utf8).write(to: localURL)
		try database.write { db in
			try LocalCachedFileInfo(lastModifiedDate: Self.baseDate, correspondingItem: fileID, localLastModifiedDate: cachingDate ?? Date(), localURL: localURL, generationIdentifier: recordsGenerationIdentifier ? localURL.generationIdentifier() : nil).insert(db)
			if let recordedHash = recordedHash {
				_ = try LocalCachedFileInfo.filter(key: fileID).updateAll(db, recordedHash.set(to: localURL.computeContentHash()))
			}
		}
		return (database, localURL)
	}

	private func assertSettled(_ database: DatabaseWriter, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssert(try UploadTaskDBManager(database: database, itemMetadataManager: ItemMetadataDBManager(database: database)).getIDsOfItemsWithUnreportedEdits().isEmpty, file: file, line: line)
		try readSynchronously(database) { db in
			XCTAssertEqual(0, try UploadTaskRecord.fetchCount(db), file: file, line: line)
			XCTAssertEqual(["isUploaded"], try String.fetchAll(db, sql: "SELECT statusCode FROM itemMetadata WHERE type = ?", arguments: [CloudItemType.file]), file: file, line: line)
		}
	}

	// MARK: Interrupted Deletions

	func testInterruptedDeletionOfItemGoneFromCloudIsFinished() async throws {
		let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let uploads = OSAllocatedUnfairLock(initialState: 0)
		provider.uploadFileResponse = { _, _, _ in
			uploads.withLock { $0 += 1 }
			throw CloudProviderError.noInternetConnection
		}
		let (database, fileID) = try seedInterruptedDeletionOfFile(uploadErrorCode: NSFileProviderError.serverUnreachable.rawValue)

		let adapter = try unlockVault(providing: provider)
		await adapter.awaitWorkflows()

		XCTAssertEqual(0, uploads.withLock { $0 }, "Re-sent the upload of an item the cloud no longer holds")
		try readSynchronously(database) { db in
			XCTAssertNil(try ItemMetadata.fetchOne(db, key: fileID))
			XCTAssertEqual(0, try UploadTaskRecord.fetchCount(db))
			XCTAssertEqual(0, try DeletionTaskRecord.fetchCount(db))
		}
	}

	func testInterruptedDeletionOfItemStillInCloudIsRestored() async throws {
		try await assertInterruptedDeletionIsRestored { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 7)
		}
	}

	func testInterruptedDeletionThatCannotBeCheckedIsRestored() async throws {
		try await assertInterruptedDeletionIsRestored { _ in
			throw CloudProviderError.noInternetConnection
		}
	}

	func testRestoredActiveUploadResumes() async throws {
		let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: Self.baseDate, size: 7)
		}
		provider.uploadFileResponse = { _, cloudPath, _ in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: Self.baseDate, size: 7)
		}
		let (database, _) = try seedInterruptedDeletionOfFile(uploadErrorCode: nil)

		let adapter = try unlockVault(providing: provider)
		await adapter.awaitWorkflows()
		// The restore submits the resumed upload, which the first wait can miss.
		await adapter.awaitWorkflows()

		try readSynchronously(database) { db in
			XCTAssertEqual(0, try UploadTaskRecord.fetchCount(db))
		}
		XCTAssertNoThrow(try MaintenanceDBManager(database: database).enableMaintenanceMode())
	}

	func testRestoredConnectivityFailedUploadResumes() async throws {
		let (provider, uploads) = makeProviderHoldingItems()
		// Held until the unlock returned, so that the restore runs after stuck upload recovery looked, and the counted upload is the restore's.
		let releaseCheck = OneShotSignal<Void>()
		let holdingResponse = try XCTUnwrap(provider.fetchItemMetadataResponse)
		provider.fetchItemMetadataResponse = { cloudPath in
			try await releaseCheck.value
			return try await holdingResponse(cloudPath)
		}
		_ = try seedInterruptedDeletionOfFile(uploadErrorCode: NSFileProviderError.serverUnreachable.rawValue)

		let adapter = try unlockVault(providing: provider)
		releaseCheck.fulfill(())
		await adapter.awaitWorkflows()
		// The restore submits the resumed upload, which the first wait can miss.
		await adapter.awaitWorkflows()

		XCTAssertEqual(1, uploads.withLock { $0 })
	}

	func testRestoredUploadThatFailedOtherwiseIsNotResumed() async throws {
		let (provider, uploads) = makeProviderHoldingItems()
		let (database, _) = try seedInterruptedDeletionOfFile(uploadErrorCode: NSFileProviderError.insufficientQuota.rawValue)

		let adapter = try unlockVault(providing: provider)
		await adapter.awaitWorkflows()
		await adapter.awaitWorkflows()

		XCTAssertEqual(0, uploads.withLock { $0 })
		try readSynchronously(database) { db in
			XCTAssertEqual([NSFileProviderError.insufficientQuota.rawValue], try UploadTaskRecord.fetchAll(db).map(\.uploadErrorCode))
		}
	}

	/// The folder's restore runs while the file's own record still hides it, so only the file's restore may resume its upload.
	func testUploadHiddenByAnotherRecordResumesWithTheLastRestore() async throws {
		let (provider, uploads) = makeProviderHoldingItems()
		let releaseFileCheck = OneShotSignal<Void>()
		let holdingResponse = try XCTUnwrap(provider.fetchItemMetadataResponse)
		provider.fetchItemMetadataResponse = { cloudPath in
			if cloudPath == CloudPath("/Folder/File") {
				try await releaseFileCheck.value
			}
			return try await holdingResponse(cloudPath)
		}
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let folderMetadata = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try ItemMetadataDBManager(database: database).cacheMetadata(folderMetadata)
		let fileMetadata = try seedFileWithActiveUpload(named: "File", in: XCTUnwrap(folderMetadata.id), database: database)
		let deletionTaskManager = createDeletionTaskManager(for: database)
		_ = try deletionTaskManager.createTask(for: folderMetadata, cloudPath: CloudPath("/Folder"))
		_ = try deletionTaskManager.createTask(for: fileMetadata, cloudPath: CloudPath("/Folder/File"))

		let adapter = try unlockVault(providing: provider)
		try await waitUntil { try database.read { db in try DeletionTaskRecord.fetchCount(db) == 1 } }
		// Lets the folder's restore run, along with any upload it wrongly submitted.
		await drainMainQueue()
		await drainMainQueue()
		releaseFileCheck.fulfill(())
		await adapter.awaitWorkflows()
		await adapter.awaitWorkflows()

		XCTAssertEqual(1, uploads.withLock { $0 })
		try readSynchronously(database) { db in
			XCTAssertEqual(0, try UploadTaskRecord.fetchCount(db))
		}
	}

	/// Stuck upload recovery skips the creations that a pending deletion hides, so the restore has to end them.
	func testRestoreMarksTheInterruptedCreationsBelowTheItemAsFailed() async throws {
		let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
		}
		provider.fetchItemListResponse = { cloudPath, _ in
			CloudItemList(items: [CloudItemMetadata(name: "Notes.rtfd", cloudPath: cloudPath.appendingPathComponent("Notes.rtfd"), itemType: .folder, lastModifiedDate: nil, size: nil)])
		}
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let folderMetadata = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folderMetadata)
		let folderID = try XCTUnwrap(folderMetadata.id)
		let packageMetadata = ItemMetadata(name: "Notes.rtfd", type: .folder, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(packageMetadata)
		let packageID = try XCTUnwrap(packageMetadata.id)
		let packageFileMetadata = ItemMetadata(name: "TXT.rtf", type: .file, size: nil, parentID: packageID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(packageFileMetadata)
		let packageFileID = try XCTUnwrap(packageFileMetadata.id)
		_ = try createDeletionTaskManager(for: database).createTask(for: folderMetadata, cloudPath: CloudPath("/Folder"))

		let adapter = try unlockVault(providing: provider)
		await adapter.awaitWorkflows()
		// The restore submits the folder's marking, which the first wait can miss.
		await adapter.awaitWorkflows()

		try readSynchronously(database) { db in
			XCTAssertEqual(0, try DeletionTaskRecord.fetchCount(db))
			XCTAssertEqual(.uploadError, try ItemMetadata.fetchOne(db, key: packageID)?.statusCode)
			XCTAssertEqual(.uploadError, try ItemMetadata.fetchOne(db, key: packageFileID)?.statusCode)
			let uploadTaskRecords = try UploadTaskRecord.fetchAll(db)
			XCTAssertEqual([packageFileID], uploadTaskRecords.map(\.correspondingItem))
			XCTAssertEqual([NSFileProviderError.noSuchItem.rawValue], uploadTaskRecords.map(\.uploadErrorCode))
		}
		let listing = try await adapter.enumerateItems(for: NSFileProviderItemIdentifier(domainIdentifier: domain.identifier, itemID: folderID), withPageToken: nil)
		XCTAssertEqual(2, listing.items.filter { $0.metadata.name == "Notes.rtfd" }.count, "A creation that nothing resumes kept the cloud item of its name out of Files")
	}

	func testConfirmationIsClaimedAcrossTwoUnlocks() async throws {
		let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		let fetchCount = OSAllocatedUnfairLock(initialState: 0)
		let fetchStarted = XCTestExpectation(description: "Fetch started")
		let releaseFetch = OneShotSignal<Void>()
		provider.fetchItemMetadataResponse = { _ in
			// Only the first fetch waits, so that a second confirmation fails the count instead of hanging the test.
			let isFirstFetch = fetchCount.withLock { count in
				defer { count += 1 }
				return count == 0
			}
			if isFirstFetch {
				fetchStarted.fulfill()
				try await releaseFetch.value
			}
			throw CloudProviderError.itemNotFound
		}
		_ = try seedInterruptedDeletionOfFile(uploadErrorCode: nil)

		let firstAdapter = try unlockVault(providing: provider)
		await fulfillment(of: [fetchStarted], timeout: 120.0)
		let secondAdapter = try unlockVault(providing: provider)
		await secondAdapter.awaitWorkflows()
		releaseFetch.fulfill(())
		await firstAdapter.awaitWorkflows()

		XCTAssertEqual(1, fetchCount.withLock { $0 })
	}

	func testForceLockedDeleteIsNotConfirmedByNextAdapter() async throws {
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let fileMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try ItemMetadataDBManager(database: database).cacheMetadata(fileMetadata)
		let fileID = try XCTUnwrap(fileMetadata.id)
		let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		let deleteStarted = XCTestExpectation(description: "Delete started")
		let releaseDelete = OneShotSignal<Void>()
		let deletions = OSAllocatedUnfairLock(initialState: 0)
		provider.deleteFileResponse = { _ in
			deleteStarted.fulfill()
			try await releaseDelete.value
			deletions.withLock { $0 += 1 }
		}
		let confirmations = OSAllocatedUnfairLock(initialState: 0)
		provider.fetchItemMetadataResponse = { _ in
			confirmations.withLock { $0 += 1 }
			throw CloudProviderError.itemNotFound
		}
		let firstAdapter = try unlockVault(providing: provider)
		let deleteAccepted = XCTestExpectation(description: "Delete accepted")
		firstAdapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: domain.identifier, itemID: fileID)) { error in
			XCTAssertNil(error)
			deleteAccepted.fulfill()
		}
		await fulfillment(of: [deleteAccepted, deleteStarted], timeout: 120.0)

		fileProviderAdapterManager.forceLockVault(with: domain.identifier)
		let secondAdapter = try unlockVault(providing: provider)
		await secondAdapter.awaitWorkflows()
		releaseDelete.fulfill(())
		await firstAdapter.awaitWorkflows()

		XCTAssertEqual(0, confirmations.withLock { $0 })
		XCTAssertEqual(1, deletions.withLock { $0 })
		try readSynchronously(database) { db in
			XCTAssertNil(try ItemMetadata.fetchOne(db, key: fileID))
		}
	}

	func testNewItemWaitsForTheDeletionThatAnEvictedAdapterStillRuns() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let (_, localURL) = try seedUploadedFile()
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		let release = hold("delete /File", to: cloud)
		let evictedAdapter = try createUnlock(of: manager, providing: cloud)()
		try await evictedAdapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: domain.identifier, itemID: getItemID(ofFileAt: localURL)))
		try await waitUntil { cloud.requests.contains("delete /File") }

		manager.forceLockVault(with: domain.identifier)
		let adapter = try createUnlock(of: manager, providing: cloud)()
		_ = try await adapter.createDirectory(withName: "File", inParentItemIdentifier: .rootContainer)

		try await Task.sleep(for: .milliseconds(200))
		XCTAssertFalse(cloud.requests.contains("createFolder /File"), "Sent the new folder before the old item was gone")
		release.fulfill(())
		await evictedAdapter.awaitWorkflows()
		await adapter.awaitWorkflows()
		XCTAssertEqual(["delete /File", "createFolder /File"], cloud.requests)
	}

	private func assertInterruptedDeletionIsRestored(fetchResponse: @escaping @Sendable (CloudPath) async throws -> CloudItemMetadata, file: StaticString = #filePath, line: UInt = #line) async throws {
		let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = fetchResponse
		let (database, fileID) = try seedInterruptedDeletionOfFile(uploadErrorCode: NSFileProviderError.insufficientQuota.rawValue)

		let adapter = try unlockVault(providing: provider)
		await adapter.awaitWorkflows()

		try readSynchronously(database) { db in
			XCTAssertNotNil(try ItemMetadata.fetchOne(db, key: fileID), file: file, line: line)
			XCTAssertEqual(0, try DeletionTaskRecord.fetchCount(db), file: file, line: line)
		}
		XCTAssert(fileProviderNotificatorMock.requestRelistOfReceivedInvocations.contains([.rootContainer]), "Never listed the restored item's folder again", file: file, line: line)
	}

	// MARK: Interrupted Moves

	func testInterruptedMoveEndsWhereTheCloudHoldsTheItem() async throws {
		for (cloudPaths, isNumbered, isOffline, expectedPath) in [
			(["/File"], true, false, "/Folder/Renamed"),
			(["/File"], false, false, "/File"),
			(["/File"], true, true, "/File"),
			(["/Folder/Renamed"], true, false, "/Folder/Renamed"),
			(["/File", "/Folder/Renamed"], true, false, "/File")
		] {
			try setUpNewDatabase()
			let message = "\(cloudPaths), numbered: \(isNumbered), offline: \(isOffline)"
			let vault = try seedInterruptedVault(["/Folder/", "/File"])
			vault.cloud[CloudPath("/File")] = nil
			for cloudPath in cloudPaths {
				vault.cloud[CloudPath(cloudPath)] = CloudStub.File(content: cloudPath)
			}
			try vault.move("/File", to: "Renamed", in: "/Folder/", isNumbered: isNumbered)
			if isOffline {
				vault.cloud.onRequest { _ in throw CloudProviderError.noInternetConnection }
			}

			let adapter = try createUnlock(providing: vault.cloud)()
			await adapter.awaitWorkflows()

			let isSent = cloudPaths == ["/File"] && expectedPath != "/File"
			XCTAssertEqual(isSent ? ["moveFile /File /Folder/Renamed"] : [], vault.moveRequests, message)
			XCTAssertEqual(expectedPath, try vault.path(of: "/File"), message)
			XCTAssertEqual(.isUploaded, try vault.metadata(of: "/File").statusCode, message)
			XCTAssertEqual([], try vault.reparentTaskManager.getInterruptedMoves(), message)
			if expectedPath == "/File" {
				XCTAssertEqual(try [.rootContainer, vault.identifier(of: "/Folder/")], relistedFolders, message)
			}
		}
	}

	func testInterruptedRenameOfANewFileSendsNoMove() async throws {
		let vault = try seedInterruptedVault(["/File"], edited: ["/File"], isNew: true)
		vault.cloud[CloudPath("/File")] = nil
		vault.cloud[CloudPath("/Renamed")] = CloudStub.File(content: "Foreign")
		try vault.move("/File", to: "Renamed")

		try await awaitDelayedUploads(of: createUnlock(providing: vault.cloud)())

		XCTAssertEqual([], vault.moveRequests)
		XCTAssertEqual("Foreign", vault.cloud[CloudPath("/Renamed")]?.content)
		XCTAssertEqual("/Renamed", try vault.path(of: "/File"))
		XCTAssertEqual([], try vault.reparentTaskManager.getInterruptedMoves())
		try readSynchronously(vault.database) { db in
			XCTAssertEqual([NSFileProviderError.filenameCollision.rawValue], try UploadTaskRecord.fetchAll(db).map(\.uploadErrorCode))
		}
	}

	/// The IDs don't follow the order of the moves, so that only the stored order lets every move through.
	func testInterruptedMovesAreSettledInTheOrderOfTheirAdmission() async throws {
		let vault = try seedInterruptedVault(["/C", "/A"])
		try vault.move("/A", to: "B")
		try vault.move("/C", to: "A")

		try await createUnlock(providing: vault.cloud)().awaitWorkflows()

		XCTAssertEqual(["moveFile /A /B", "moveFile /C /A"], vault.moveRequests)
		XCTAssertEqual(["/A", "/B"], try [vault.path(of: "/C"), vault.path(of: "/A")])

		try setUpNewDatabase()
		let nestedVault = try seedInterruptedVault(["/P/", "/P/X/", "/P/X/Y/"])
		try nestedVault.move("/P/X/", to: "X")
		try nestedVault.move("/P/X/Y/", to: "Y")
		try nestedVault.move("/P/", to: "P", in: "/P/X/Y/")

		try await createUnlock(providing: nestedVault.cloud)().awaitWorkflows()

		XCTAssertEqual(["moveFolder /P/X /X", "moveFolder /X/Y /Y", "moveFolder /P /Y/P"], nestedVault.moveRequests)
		XCTAssertEqual(["/Y/P", "/X", "/Y"], try ["/P/", "/P/X/", "/P/X/Y/"].map(nestedVault.path(of:)))

		// The new folder gets the name that the first move gives up.
		try setUpNewDatabase()
		let renamedVault = try seedInterruptedVault(["/Photos/", "/New/"])
		try renamedVault.move("/Photos/", to: "Photos", in: "/New/")
		try renamedVault.move("/New/", to: "Photos")

		try await createUnlock(providing: renamedVault.cloud)().awaitWorkflows()

		XCTAssertEqual(["moveFolder /Photos /New/Photos", "moveFolder /New /Photos"], renamedVault.moveRequests)
		XCTAssertEqual(["/Photos/Photos", "/Photos"], try ["/Photos/", "/New/"].map(renamedVault.path(of:)))
	}

	func testWaitingEditIsUploadedWhereTheInterruptedMoveEnded() async throws {
		for isTaken in [false, true] {
			try setUpNewDatabase()
			let vault = try seedInterruptedVault(["/File"], edited: ["/File"])
			if isTaken {
				vault.cloud[CloudPath("/Renamed")] = CloudStub.File(content: "Foreign")
			}
			try vault.move("/File", to: "Renamed")

			try await awaitDelayedUploads(of: createUnlock(providing: vault.cloud)())

			XCTAssertEqual(isTaken ? [] : ["moveFile /File /Renamed"], vault.moveRequests)
			XCTAssertEqual([isTaken ? "replace /File Content" : "replace /Renamed Content"], vault.cloud.uploads)
			XCTAssertEqual(isTaken ? "Foreign" : "Content", vault.cloud[CloudPath("/Renamed")]?.content)
		}
	}

	func testItemOfAnInterruptedDeletionShowsWhereItsMoveEnded() async throws {
		for (cloudPaths, expectedPath, moves) in [
			(["/File"], "/Renamed", ["moveFile /File /Renamed"]),
			(["/Renamed"], "/Renamed", []),
			(["/File", "/Renamed"], "/File", [])
		] {
			try await assertSettlement(moves: moves, relistedFolders: ["/"], paths: ["/File": expectedPath]) { cloud in
				let vault = try seedInterruptedVault(["/File"], in: cloud)
				cloud[CloudPath("/File")] = nil
				for cloudPath in cloudPaths {
					cloud[CloudPath(cloudPath)] = CloudStub.File(content: cloudPath)
				}
				try vault.move("/File", to: "Renamed")
				try vault.delete("/File")
				return vault
			}
		}
	}

	func testEditBesideAPutBackItemIsUploadedAlthoughItsFolderWasBeingDeleted() async throws {
		try await assertSettlement(uploads: ["replace /Old/Edited Content"], relistedFolders: ["/Old/", "/"], paths: ["/Old/Moved": "/Old/Moved"]) { cloud in
			let vault = try seedInterruptedVault(["/Old/", "/Old/Moved", "/Old/Edited"], edited: ["/Old/Edited"], in: cloud)
			cloud[CloudPath("/Moved")] = CloudStub.File(content: "Foreign")
			try vault.move("/Old/Moved", to: "Moved")
			try vault.delete("/Old/")
			return vault
		}
	}

	func testEditOfAPutBackItemIsUploadedAlthoughTheTargetFolderWasBeingDeleted() async throws {
		try await assertSettlement(uploads: ["replace /Edited Content"], relistedFolders: ["/Target/", "/"], paths: ["/Target/": "/Target", "/Edited": "/Edited"]) { cloud in
			let vault = try seedInterruptedVault(["/Target/", "/Edited"], edited: ["/Edited"], in: cloud)
			cloud[CloudPath("/Target/Edited")] = CloudStub.File(content: "Foreign")
			try vault.move("/Edited", to: "Edited", in: "/Target/")
			try vault.delete("/Target/")
			return vault
		}
	}

	func testEditOfAPutBackItemIsUploadedOnceAlthoughBothFoldersWereBeingDeleted() async throws {
		try await assertSettlement(uploads: ["replace /Old/Edited Content"], relistedFolders: ["/Old/", "/Target/", "/"], paths: ["/Target/": "/Target", "/Old/Edited": "/Old/Edited"]) { cloud in
			let vault = try seedInterruptedVault(["/Old/", "/Target/", "/Old/Edited"], edited: ["/Old/Edited"], in: cloud)
			cloud[CloudPath("/Target/Edited")] = CloudStub.File(content: "Foreign")
			try vault.move("/Old/Edited", to: "Edited", in: "/Target/")
			try vault.delete("/Old/")
			try vault.delete("/Target/")
			return vault
		}
	}

	func testEditOfAnItemThatGoesBackAfterAFailedLookupIsUploaded() async throws {
		let vault = try seedInterruptedVault(["/Target/", "/Edited"], edited: ["/Edited"])
		try vault.move("/Edited", to: "Edited", in: "/Target/")
		try vault.delete("/Target/")
		// A move that ends during the unlock can have its edit sent twice.
		let release = OneShotSignal<Void>()
		let failedLookups = OSAllocatedUnfairLock(initialState: 0)
		vault.cloud.onRequest { request in
			try await release.value
			if request == "fetch /Edited", failedLookups.withLock({ $0 += 1; return $0 == 1 }) {
				throw CloudProviderError.noInternetConnection
			}
		}

		let adapter = try createUnlock(providing: vault.cloud)()
		release.fulfill(())
		await awaitDelayedUploads(of: adapter)

		XCTAssertEqual([], vault.moveRequests)
		XCTAssertEqual("/Edited", try vault.path(of: "/Edited"))
		XCTAssertEqual(["replace /Edited Content"], vault.cloud.uploads)
	}

	func testEditBesideAFolderThatGoesBackWithAnotherItemIsUploaded() async throws {
		try await assertSettlement(uploads: ["replace /Old/Edited Content"], relistedFolders: ["/Old/", "/"], paths: ["/Old/P/": "/Old/P", "/Old/P/X/": "/Old/P/X"]) { cloud in
			let vault = try seedInterruptedVault(["/Old/", "/Old/P/", "/Old/P/X/", "/Old/Edited"], edited: ["/Old/Edited"], in: cloud)
			cloud[CloudPath("/X")] = CloudStub.File(itemType: .folder)
			try vault.move("/Old/P/X/", to: "X")
			try vault.move("/Old/P/", to: "P", in: "/Old/P/X/")
			try vault.delete("/Old/")
			return vault
		}
	}

	func testEditInAFolderThatGoesBackWithADeletedItemIsUploaded() async throws {
		try await assertSettlement(uploads: ["replace /P/Edited Content"], relistedFolders: ["/P/", "/"], paths: ["/P/": "/P", "/P/X/": "/P/X"]) { cloud in
			let vault = try seedInterruptedVault(["/P/", "/P/X/", "/P/Edited"], edited: ["/P/Edited"], in: cloud)
			cloud[CloudPath("/X")] = CloudStub.File(itemType: .folder)
			try vault.move("/P/X/", to: "X")
			try vault.move("/P/", to: "P", in: "/P/X/")
			try vault.delete("/P/X/")
			return vault
		}
	}

	func testEditBelowAnItemThatGoesBackToItsUnprovenSourceIsUploaded() async throws {
		try await assertSettlement(uploads: ["replace /Folder/Edited Content"], relistedFolders: ["/Folder/", "/"], paths: ["/Folder/Edited": "/Folder/Edited"]) { cloud in
			let vault = try seedInterruptedVault(["/Folder/", "/Folder/Edited"], edited: ["/Folder/Edited"], in: cloud)
			try vault.move("/Folder/", to: "Renamed", isNumbered: false)
			try vault.delete("/Folder/Edited")
			return vault
		}
	}

	/// An unlock reads its records while the moves run already, so the settlement can end before or after the confirmation of the deletions begins.
	///
	/// - Parameter expectedPaths: Where Files has to show the items in the end.
	private func assertSettlement(uploads: [String] = [], moves: [String] = [], relistedFolders expectedFolders: [String], paths expectedPaths: [String: String], of seedVault: (CloudStub) throws -> InterruptedVault, file: StaticString = #filePath, line: UInt = #line) async throws {
		for confirmsDeletionsFirst in [true, false] {
			let message = "Confirms the deletions first: \(confirmsDeletionsFirst)"
			try setUpNewDatabase()
			let cloud = CloudStub()
			let release = OneShotSignal<Void>()
			cloud.onRequest { _ in try await release.value }
			let adapter: FileProviderAdapter
			let vault: InterruptedVault
			if confirmsDeletionsFirst {
				vault = try seedVault(cloud)
				adapter = try createUnlock(providing: cloud)()
				// Lets the confirmations take their place behind the moves.
				await drainMainQueue()
				release.fulfill(())
			} else {
				// Resumes the work step by step, because nothing can hold the unlock between two steps.
				adapter = try createUnlock(providing: cloud)()
				vault = try seedVault(cloud)
				adapter.resumeInterruptedMoves()
				adapter.recoverStuckUploads()
				release.fulfill(())
				try await waitUntil { try vault.reparentTaskManager.getInterruptedMoves().isEmpty }
				await awaitDelayedUploads(of: adapter)
				adapter.confirmInterruptedDeletions()
			}
			await awaitDelayedUploads(of: adapter)

			XCTAssertEqual(uploads, vault.cloud.uploads, message, file: file, line: line)
			XCTAssertEqual(moves, vault.moveRequests, message, file: file, line: line)
			XCTAssertFalse(cloud.requests.contains { $0.hasPrefix("delete") }, message, file: file, line: line)
			for (path, expectedPath) in expectedPaths {
				XCTAssertEqual(expectedPath, try vault.path(of: path), message, file: file, line: line)
				XCTAssertNoThrow(try adapter.item(for: vault.identifier(of: path)), message, file: file, line: line)
			}
			XCTAssert(try relistedFolders.isSuperset(of: expectedFolders.map(vault.identifier(of:))), "\(message), \(relistedFolders)", file: file, line: line)
			let relistsOfOneFolder = fileProviderNotificatorMock.requestRelistOfReceivedInvocations.filter { $0.count == 1 && $0 != [.rootContainer] }
			XCTAssertEqual(Set(relistsOfOneFolder).count, relistsOfOneFolder.count, "\(message), restored an item twice", file: file, line: line)
			try readSynchronously(vault.database) { db in
				XCTAssertEqual(0, try ReparentTaskRecord.fetchCount(db) + DeletionTaskRecord.fetchCount(db) + UploadTaskRecord.fetchCount(db), message, file: file, line: line)
			}
		}
	}

	func testWorkOfTheNextAdapterWaitsForTheMoveThatAnEvictedOneStillRuns() async throws {
		let vault = try seedInterruptedVault(["/Old/", "/Old/Folder/"])
		let (_, localURL) = try seedUploadedFile(in: XCTUnwrap(vault.ids["/Old/Folder/"]))
		vault.cloud[CloudPath("/Old/Folder/File")] = CloudStub.File(content: "Cloud", lastModifiedDate: Self.baseDate)
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		let heldRequest = "moveFolder /Old/Folder /Folder"
		let release = hold(heldRequest, to: vault.cloud)
		let evictedAdapter = try createUnlock(of: manager, providing: vault.cloud)()
		_ = try await evictedAdapter.reparentItem(withIdentifier: vault.identifier(of: "/Old/Folder/"), toParentItemWithIdentifier: .rootContainer)
		try await waitUntil { vault.cloud.requests.contains(heldRequest) }

		manager.forceLockVault(with: domain.identifier)
		let adapter = try createUnlock(of: manager, providing: vault.cloud)()
		try localURL.saveEdit()
		adapter.itemChanged(at: localURL)
		_ = try await adapter.createDirectory(withName: "Folder", inParentItemIdentifier: vault.identifier(of: "/Old/"))
		try await adapter.deleteItem(withIdentifier: vault.identifier(of: "/Old/"))

		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual([heldRequest], vault.cloud.requests, "Didn't wait for the move")
		release.fulfill(())
		await evictedAdapter.awaitWorkflows()
		await awaitDelayedUploads(of: adapter)

		XCTAssertEqual([heldRequest], vault.moveRequests)
		XCTAssertEqual(["replace /Folder/File Edit"], vault.cloud.uploads)
		XCTAssertEqual(["createFolder /Old/Folder", "deleteFolder /Old"], vault.cloud.requests.filter { $0.hasPrefix("createFolder") || $0.hasPrefix("deleteFolder") })
		XCTAssertNil(try vault.itemMetadataManager.getCachedMetadata(for: XCTUnwrap(vault.ids["/Old/"])), "Cancelled the deletion")
		XCTAssertEqual("/Folder", try vault.path(of: "/Old/Folder/"))
	}

	/// The next adapter finds the file hidden and the move's record gone.
	func testEditIsUploadedOnceAnEvictedAdapterPutItsFileBack() async throws {
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		let cloud = CloudStub()
		let evictedAdapter = try createUnlock(of: manager, providing: cloud)()
		let vault = try seedInterruptedVault(["/Target/", "/File"], edited: ["/File"], in: cloud)
		try await vault.database.write { db in
			try db.execute(sql: "UPDATE uploadTasks SET uploadErrorCode = ?, uploadErrorDomain = ?, lastFailedUploadDate = ?", arguments: [NSFileProviderError.serverUnreachable.rawValue, NSFileProviderErrorDomain, Date()])
		}
		let release = OneShotSignal<Void>()
		cloud.onRequest { request in
			if request.hasPrefix("moveFile") {
				try await release.value
				throw CloudProviderError.invalidPath
			}
		}
		_ = try await evictedAdapter.reparentItem(withIdentifier: vault.identifier(of: "/File"), toParentItemWithIdentifier: vault.identifier(of: "/Target/"))
		try await evictedAdapter.deleteItem(withIdentifier: vault.identifier(of: "/Target/"))

		manager.forceLockVault(with: domain.identifier)
		let adapter = try createUnlock(of: manager, providing: cloud)()
		release.fulfill(())
		await evictedAdapter.awaitWorkflows()
		await awaitDelayedUploads(of: adapter)

		XCTAssertEqual(["moveFile /File /Target/File"], vault.moveRequests)
		XCTAssertEqual("/File", try vault.path(of: "/File"))
		XCTAssertEqual(["replace /File Content"], cloud.uploads)
	}

	func testInterruptedFolderMoveIsCompletedInAVaultWithAMoveLeftoverLock() async throws {
		let (lockDatabase, folderID) = try seedLockedVaultWithFolder()
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let folder = try XCTUnwrap(ItemMetadataDBManager(database: database).getCachedMetadata(for: folderID))
		_ = try ReparentTaskDBManager(database: database).admitMove(folder, sourceCloudPath: CloudPath("/Folder"), targetCloudPath: CloudPath("/Renamed"), newParentID: folder.parentID, newName: "Renamed")
		let provider = VaultProviderMock()
		provider.responses.fetchItemMetadata = { cloudPath in
			guard cloudPath == CloudPath("/Folder") else {
				throw CloudProviderError.itemNotFound
			}
			return CloudItemMetadata(name: "Folder", cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
		}

		let adapter = try withDependencies {
			$0.database = lockDatabase
		} operation: {
			try unlockVault(providing: provider)
		}
		await adapter.awaitWorkflows()

		XCTAssertEqual(["cleanupMoveSource", "moveFolder /Folder /Renamed"], provider.calls)
		XCTAssertEqual("Renamed", try ItemMetadataDBManager(database: database).getCachedMetadata(for: folderID)?.name)
		XCTAssertEqual([], try ReparentTaskDBManager(database: database).getInterruptedMoves())
	}

	func testOperationsAndLockAreRefusedUntilTheInterruptedMovesAreSettled() async throws {
		let vault = try seedInterruptedVault(["/File"])
		try vault.move("/File", to: "Renamed")
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		let release = hold("moveFile /File /Renamed", to: vault.cloud)
		let adapter = try createUnlock(of: manager, providing: vault.cloud)()
		try await waitUntil { !vault.moveRequests.isEmpty }

		for movesVault in [false, true] {
			assertRefusesOperation(in: manager, movesVault: movesVault, with: .runningCloudTask)
		}
		XCTAssertThrowsError(try manager.gracefulLockVault(with: domain.identifier)) { XCTAssertEqual(.runningCloudTask, $0 as? MaintenanceModeError) }
		XCTAssertNotNil(manager.cachedAdapter(forDomainIdentifier: domain.identifier))

		release.fulfill(())
		await adapter.awaitWorkflows()
		XCTAssertNoThrow(try performOperation(in: manager, movesVault: true))
		_ = try createUnlock(of: manager, providing: vault.cloud)()
		XCTAssertNoThrow(try manager.gracefulLockVault(with: domain.identifier))
		XCTAssertNil(manager.cachedAdapter(forDomainIdentifier: domain.identifier))
	}

	private var relistedFolders: Set<NSFileProviderItemIdentifier> {
		return Set(fileProviderNotificatorMock.requestRelistOfReceivedInvocations.flatMap { $0 })
	}

	/**
	 Seeds the items into the cloud and into the database.

	 - Parameter editedPaths: The files that have an active upload.
	 - Parameter isNew: Whether these files count as never uploaded. They are seeded into the cloud all the same.
	 */
	private func seedInterruptedVault(_ paths: [String], edited editedPaths: Set<String> = [], isNew: Bool = false, in cloud: CloudStub = CloudStub()) throws -> InterruptedVault {
		fileProviderNotificatorMock.requestRelistOfReceivedInvocations = []
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		var vault = InterruptedVault(domainIdentifier: domain.identifier, database: database, cloud: cloud, deletionTaskManager: createDeletionTaskManager(for: database))
		for path in paths {
			let cloudPath = CloudPath(path)
			let type: CloudItemType = path.hasSuffix("/") ? .folder : .file
			let parentPath = cloudPath.deletingLastPathComponent().path
			let parentID = try XCTUnwrap(vault.ids[parentPath == "/" ? parentPath : parentPath + "/"])
			let itemMetadata: ItemMetadata
			if editedPaths.contains(path) {
				itemMetadata = try seedFileWithActiveUpload(named: cloudPath.lastPathComponent, in: parentID, isPlaceholderItem: isNew, database: database)
			} else {
				itemMetadata = ItemMetadata(name: cloudPath.lastPathComponent, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
				try vault.itemMetadataManager.cacheMetadata(itemMetadata)
			}
			vault.ids[path] = itemMetadata.id
			cloud[cloudPath] = CloudStub.File(content: type == .file ? "Cloud" : "", lastModifiedDate: Self.baseDate, itemType: type)
		}
		return vault
	}

	/// What an extension leaves behind that ended before it sent any of the recorded changes. The items are known by the paths that they were seeded with, and those of folders end with a slash.
	private struct InterruptedVault {
		let domainIdentifier: NSFileProviderDomainIdentifier
		let database: DatabaseWriter
		let cloud: CloudStub
		let deletionTaskManager: DeletionTaskDBManager
		var ids = ["/": NSFileProviderItemIdentifier.rootContainerDatabaseValue]

		var itemMetadataManager: ItemMetadataDBManager {
			return ItemMetadataDBManager(database: database)
		}

		var reparentTaskManager: ReparentTaskDBManager {
			return ReparentTaskDBManager(database: database)
		}

		var moveRequests: [String] {
			return cloud.requests.filter { $0.hasPrefix("move") }
		}

		func identifier(of path: String) throws -> NSFileProviderItemIdentifier {
			guard path != "/" else {
				return .rootContainer
			}
			return try NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: XCTUnwrap(ids[path]))
		}

		func metadata(of path: String) throws -> ItemMetadata {
			return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: XCTUnwrap(ids[path])))
		}

		/// Where Files shows the item.
		func path(of path: String) throws -> String {
			return try itemMetadataManager.getCloudPath(for: XCTUnwrap(ids[path])).path
		}

		/// - Parameter isNumbered: `false` for a move that an earlier version admitted.
		func move(_ path: String, to name: String, in parentPath: String = "/", isNumbered: Bool = true) throws {
			let parentID = try XCTUnwrap(ids[parentPath])
			let targetCloudPath = try CloudPath(self.path(of: parentPath)).appendingPathComponent(name)
			let task = try reparentTaskManager.admitMove(metadata(of: path), sourceCloudPath: CloudPath(self.path(of: path)), targetCloudPath: targetCloudPath, newParentID: parentID, newName: name)
			if !isNumbered {
				_ = try database.write { db in
					try ReparentTaskRecord.filter(key: task.taskRecord.correspondingItem).updateAll(db, ReparentTaskRecord.Columns.admissionOrder.set(to: nil))
				}
			}
		}

		func delete(_ path: String) throws {
			_ = try deletionTaskManager.createTask(for: metadata(of: path), cloudPath: CloudPath(self.path(of: path)))
		}
	}

	// MARK: Operations on a Locked Vault

	func testRecordsWithoutAnAdapterRefuseOnlyAMoveOfTheVault() throws {
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let itemMetadata = try seedFileWithActiveUpload(named: "File", in: NSFileProviderItemIdentifier.rootContainerDatabaseValue, database: database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		_ = try ReparentTaskDBManager(database: database).admitMove(itemMetadata, sourceCloudPath: CloudPath("/File"), targetCloudPath: CloudPath("/Moved"), newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newName: "Moved")
		_ = try createDeletionTaskManager(for: database).createTask(for: itemMetadata, cloudPath: CloudPath("/Moved"))
		_ = try ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager).createTask(for: itemMetadata, pageToken: nil)
		_ = try DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager).createTask(for: itemMetadata, localURL: tmpURL.appendingPathComponent("Download"), onURLSessionTaskCreation: nil)

		XCTAssertNoThrow(try performOperation(in: fileProviderAdapterManager, movesVault: false))
		assertRefusesOperation(in: fileProviderAdapterManager, movesVault: true, with: .waitingChanges)

		try database.write { db in
			_ = try UploadTaskRecord.deleteAll(db)
			_ = try ReparentTaskRecord.deleteAll(db)
			_ = try DeletionTaskRecord.deleteAll(db)
		}
		XCTAssertNoThrow(try performOperation(in: fileProviderAdapterManager, movesVault: true))
	}

	func testAnInterruptedFolderCreationRefusesAMoveOfTheVaultUntilTheNextUnlock() async throws {
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		try ItemMetadataDBManager(database: database).cacheMetadata(ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true))
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		XCTAssertNoThrow(try performOperation(in: manager, movesVault: false))
		assertRefusesOperation(in: manager, movesVault: true, with: .waitingChanges)

		try await createUnlock(of: manager, providing: createCloud(lastModifiedDate: Self.baseDate))().awaitWorkflows()
		manager.forceLockVault(with: domain.identifier)

		try await waitUntil { (try? performOperation(in: manager, movesVault: true)) != nil }
	}

	func testAnotherUnlockedVaultRefusesNoOperation() throws {
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		_ = try createUnlock(of: manager, providing: createCloud(lastModifiedDate: Self.baseDate))()
		let otherDatabase = try DatabaseQueue()
		try DatabaseHelper.migrate(otherDatabase)
		let otherMaintenanceManager = MaintenanceDBManager(database: otherDatabase)

		for movesVault in [false, true] {
			XCTAssertNoThrow(try manager.enableMaintenanceModeAndLockVault(with: NSFileProviderDomainIdentifier("Other"), maintenanceManager: otherMaintenanceManager, operationID: "Test", movesVault: movesVault, isAbandoned: { false }))
			try otherMaintenanceManager.disableMaintenanceMode(operationID: "Test")
		}
		XCTAssertNotNil(manager.cachedAdapter(forDomainIdentifier: domain.identifier))
	}

	func testWaitingUploadAndDeletionAreLeftToTheNextUnlock() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		_ = try seedFileWithActiveUpload(named: "File", in: NSFileProviderItemIdentifier.rootContainerDatabaseValue, database: database)
		let deletedMetadata = ItemMetadata(name: "Deleted", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try ItemMetadataDBManager(database: database).cacheMetadata(deletedMetadata)
		_ = try createDeletionTaskManager(for: database).createTask(for: deletedMetadata, cloudPath: CloudPath("/Deleted"))
		func fetchRecords() throws -> [Row] {
			var records = [Row]()
			try readSynchronously(database) { db in
				records = try Row.fetchAll(db, sql: "SELECT * FROM uploadTasks") + Row.fetchAll(db, sql: "SELECT * FROM deletionTasks")
			}
			return records
		}
		let records = try fetchRecords()
		XCTAssertEqual(2, records.count)
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())

		try performOperation(in: manager, movesVault: false)

		XCTAssertEqual(records, try fetchRecords())
		try await awaitDelayedUploads(of: createUnlock(of: manager, providing: cloud)())
		XCTAssertEqual(["replace /File Content"], cloud.uploads)
		XCTAssertEqual([], try fetchRecords())
		try readSynchronously(database) { db in
			XCTAssertFalse(try ItemMetadata.exists(db, key: XCTUnwrap(deletedMetadata.id)))
		}
	}

	func testOperationsAreRefusedUntilTheWorkFromBeforeALockHasEnded() async throws {
		let work: [(heldRequest: String, start: (FileProviderAdapter, URL) throws -> Void)] = [
			("list /", { adapter, _ in
				Task { try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil) }
			}),
			("replace /File Edit", { adapter, localURL in
				try localURL.saveEdit()
				adapter.itemChanged(at: localURL)
			}),
			("delete /File", { adapter, localURL in
				try adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: self.domain.identifier, itemID: self.getItemID(ofFileAt: localURL))) { XCTAssertNil($0) }
			}),
			("createFolder /Folder", { adapter, _ in
				adapter.createDirectory(withName: "Folder", inParentItemIdentifier: .rootContainer) { _, error in XCTAssertNil(error) }
			})
		]
		for (heldRequest, start) in work {
			try setUpNewDatabase()
			let cloud = createCloud(lastModifiedDate: Self.baseDate)
			let (_, localURL) = try seedUploadedFile()
			let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
			let release = hold(heldRequest, to: cloud)
			// Weak, because the work itself has to keep the adapter alive.
			weak var adapter = try unlockVault(of: manager, providing: cloud) { try start($0, localURL) }
			try await waitUntil { cloud.requests.contains(heldRequest) }

			manager.forceLockVault(with: domain.identifier)

			XCTAssertNil(manager.cachedAdapter(forDomainIdentifier: domain.identifier))
			for movesVault in [false, true] {
				assertRefusesOperation(in: manager, movesVault: movesVault, with: .runningCloudTask, heldRequest)
			}
			release.fulfill(())
			try await waitUntil { adapter == nil }
			for movesVault in [false, true] {
				XCTAssertNoThrow(try performOperation(in: manager, movesVault: movesVault), heldRequest)
			}
		}
	}

	func testOperationsAreRefusedDuringAListingWhoseRecordTheNextUnlockRemoved() async throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		let release = hold("list /", to: cloud)
		weak var adapter = try unlockVault(of: manager, providing: cloud) { adapter in
			Task { try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil) }
		}
		try await waitUntil { cloud.requests.contains("list /") }

		manager.forceLockVault(with: domain.identifier)
		_ = try createUnlock(of: manager, providing: cloud)()

		try readSynchronously(database) { db in
			XCTAssertEqual(0, try ItemEnumerationTaskRecord.fetchCount(db))
		}
		for movesVault in [false, true] {
			assertRefusesOperation(in: manager, movesVault: movesVault, with: .runningCloudTask)
		}
		XCTAssertNotNil(manager.cachedAdapter(forDomainIdentifier: domain.identifier), "A refused operation locked the vault")
		release.fulfill(())
		try await waitUntil { adapter == nil }
		XCTAssertNoThrow(try performOperation(in: manager, movesVault: true))
	}

	func testOperationsOnAnUnlockedVaultAreRefusedByAnyOpenTask() throws {
		let cloud = createCloud(lastModifiedDate: Self.baseDate)
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		_ = try createUnlock(of: manager, providing: cloud)()
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		try database.write { db in
			try ItemEnumerationTaskRecord(correspondingItem: NSFileProviderItemIdentifier.rootContainerDatabaseValue, pageToken: nil).insert(db)
		}

		for movesVault in [false, true] {
			assertRefusesOperation(in: manager, movesVault: movesVault, with: .runningCloudTask)
		}
		XCTAssertNotNil(manager.cachedAdapter(forDomainIdentifier: domain.identifier), "A refused operation locked the vault")
	}

	/// Nothing would show the outcome of the work, and it would refuse operations on a vault that looks locked.
	func testFailedUnlockStartsNoWork() async throws {
		let vault = try seedInterruptedVault(["/File", "/Moved"], edited: ["/File"])
		try vault.move("/Moved", to: "Renamed")
		let manager = createFileProviderAdapterManager(adapterCache: FileProviderAdapterCache())
		vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDThrowableError = ErrorMock.test

		XCTAssertThrowsError(try createUnlock(of: manager, providing: vault.cloud)()) { XCTAssertEqual(.test, $0 as? ErrorMock) }
		await drainMainQueue()

		XCTAssertNil(manager.cachedAdapter(forDomainIdentifier: domain.identifier))
		try await waitUntil { (try? performOperation(in: manager, movesVault: false)) != nil }
		XCTAssertEqual([], vault.cloud.requests)
		XCTAssertEqual(1, try vault.reparentTaskManager.getInterruptedMoves().count)
	}

	/// For a caller that stores the adapter weakly. Only the cache and the work that `start` starts then keep it alive.
	private func unlockVault(of manager: FileProviderAdapterManager, providing cloud: CloudStub, start: (FileProviderAdapter) throws -> Void) throws -> FileProviderAdapter {
		let adapter = try createUnlock(of: manager, providing: cloud)()
		try start(adapter)
		return adapter
	}

	/// Holds the request until the returned signal is fulfilled.
	private func hold(_ heldRequest: String, to cloud: CloudStub) -> OneShotSignal<Void> {
		let release = OneShotSignal<Void>()
		cloud.onRequest { request in
			if request == heldRequest {
				try await release.value
			}
		}
		return release
	}

	private func performOperation(in manager: FileProviderAdapterManager, movesVault: Bool) throws {
		let maintenanceManager = try MaintenanceDBManager(database: DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier))
		try manager.enableMaintenanceModeAndLockVault(with: domain.identifier, maintenanceManager: maintenanceManager, operationID: "Test", movesVault: movesVault, isAbandoned: { false })
		XCTAssert(try maintenanceManager.isMaintenanceModeEnabled())
		try maintenanceManager.disableMaintenanceMode(operationID: "Test")
	}

	private func assertRefusesOperation(in manager: FileProviderAdapterManager, movesVault: Bool, with expectedError: MaintenanceModeError, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertThrowsError(try performOperation(in: manager, movesVault: movesVault), "\(message), moves the vault: \(movesVault)", file: file, line: line) { error in
			XCTAssertEqual(expectedError, error as? MaintenanceModeError, "\(message), moves the vault: \(movesVault)", file: file, line: line)
		}
		XCTAssertFalse(try MaintenanceDBManager(database: DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)).isMaintenanceModeEnabled(), message, file: file, line: line)
	}

	private func createDeletionTaskManager(for database: DatabaseWriter) -> DeletionTaskDBManager {
		return DeletionTaskDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: providerIdentifier), storageFolder: StorageFolder(url: tmpURL))
	}

	/// The date of the cloud version that the seeded edits are based on.
	private static let baseDate = Date(timeIntervalSince1970: 10)

	/// Reports every item as still in the cloud, so that each confirmation restores its item, and counts the uploads.
	private func makeProviderHoldingItems() -> (CloudTaskExecutorTestCase.CloudProviderErrorMock, OSAllocatedUnfairLock<Int>) {
		let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: Self.baseDate, size: nil)
		}
		let uploads = OSAllocatedUnfairLock(initialState: 0)
		provider.uploadFileResponse = { _, cloudPath, _ in
			uploads.withLock { $0 += 1 }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 7)
		}
		return (provider, uploads)
	}

	private func seedFileWithActiveUpload(named name: String, in parentID: Int64, isPlaceholderItem: Bool = false, database: DatabaseWriter) throws -> ItemMetadata {
		let fileMetadata = ItemMetadata(name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: isPlaceholderItem)
		try ItemMetadataDBManager(database: database).cacheMetadata(fileMetadata)
		let fileID = try XCTUnwrap(fileMetadata.id)
		let localURL = tmpURL.appendingPathComponent(name)
		try Data("Content".utf8).write(to: localURL)
		try CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: providerIdentifier), storageFolder: StorageFolder(url: tmpURL)).cacheLocalFileInfo(for: fileID, localURL: localURL, lastModifiedDate: nil)
		try database.write { db in
			try UploadTaskRecord(correspondingItem: fileID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date(), baseCloudDate: Self.baseDate).insert(db)
		}
		return fileMetadata
	}

	private func drainMainQueue() async {
		await withCheckedContinuation { continuation in
			DispatchQueue.main.async {
				continuation.resume()
			}
		}
	}

	/// Seeds a file with a cached copy, an upload record and the deletion record a restart left behind.
	private func seedInterruptedDeletionOfFile(uploadErrorCode: Int?) throws -> (DatabaseWriter, Int64) {
		let database = try DatabaseHelper.default.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
		let fileMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: uploadErrorCode == nil ? .isUploading : .uploadError, isPlaceholderItem: false)
		try ItemMetadataDBManager(database: database).cacheMetadata(fileMetadata)
		let fileID = try XCTUnwrap(fileMetadata.id)
		let localURL = tmpURL.appendingPathComponent("File")
		try Data("Content".utf8).write(to: localURL)
		try CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: providerIdentifier), storageFolder: StorageFolder(url: tmpURL)).cacheLocalFileInfo(for: fileID, localURL: localURL, lastModifiedDate: nil)
		try database.write { db in
			try UploadTaskRecord(correspondingItem: fileID, lastFailedUploadDate: uploadErrorCode.map { _ in Date() }, uploadErrorCode: uploadErrorCode, uploadErrorDomain: uploadErrorCode.map { _ in NSFileProviderErrorDomain }, uploadStartedAt: Date(), baseCloudDate: Self.baseDate).insert(db)
		}
		_ = try createDeletionTaskManager(for: database).createTask(for: fileMetadata, cloudPath: CloudPath("/File"))
		return (database, fileID)
	}

	/// Picks GRDB's synchronous read, which an async test would otherwise resolve to the async overload.
	private func readSynchronously(_ database: DatabaseWriter, _ block: (Database) throws -> Void) throws {
		try database.read(block)
	}

	private func unlockVault(providing provider: CloudProvider) throws -> FileProviderAdapter {
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = provider
		try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		return try XCTUnwrap(adapterCacheMock.cacheItemIdentifierReceivedArguments?.item.adapter as? FileProviderAdapter)
	}
}
