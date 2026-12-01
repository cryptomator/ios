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
		localURLProviderMock = LocalURLProviderMock()
		taskRegistratorMock = SessionTaskRegistratorMock()
		fileProviderAdapterManager = FileProviderAdapterManager(masterkeyCacheManager: masterkeyCacheManagerMock, vaultKeepUnlockedHelper: vaultKeepUnlockedHelperMock, vaultKeepUnlockedSettings: vaultKeepUnlockedSettingsMock, vaultManager: vaultManagerMock, adapterCache: adapterCacheMock, notificatorManager: notificatorManagerMock, unlockMonitor: UnlockMonitor(), providerIdentifier: providerIdentifier)
		tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		dbPath = tmpURL.appendingPathComponent("db.sqlite", isDirectory: false)
		try FileManager.default.createDirectory(at: tmpURL, withIntermediateDirectories: false)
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
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = CustomCloudProviderMock()
		vaultManagerMock.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))
		masterkeyCacheManagerMock.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		_ = try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		XCTAssertEqual([vaultUID], vaultManagerMock.moveLeftoverLockBindingForVaultUIDReceivedInvocations)
		XCTAssertEqual(1, adapterCacheMock.cacheItemIdentifierCallsCount)
	}

	func testGetAdapterOfLockedVaultRefusesFolderDelete() throws {
		vaultKeepUnlockedHelperMock.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		vaultManagerMock.createVaultProviderWithUIDMasterkeyReturnValue = CustomCloudProviderMock()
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
		vaultManagerMock.manualUnlockVaultWithUIDKekReturnValue = CustomCloudProviderMock()
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		let (lockDatabase, folderID) = try seedLockedVaultWithFolder()
		try withDependencies {
			$0.database = lockDatabase
		} operation: {
			try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)
		}
		let adapter = try XCTUnwrap(adapterCacheMock.cacheItemIdentifierReceivedArguments).item.adapter
		assertFolderDeleteIsRefused(by: adapter, folderID: folderID)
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
			_ = try MoveLeftoverLockDBManager().addEntry(accountUID: binding.accountUID, vaultPath: binding.vaultPath)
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
		wait(for: [deleteRefused], timeout: 5.0)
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
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: fileProviderAdapterStub, maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.defaultLock, error as? UnlockMonitorError)
		}
		XCTAssertEqual(1, maintenanceManagerMock.enableMaintenanceModeCallsCount)
		XCTAssertEqual(1, maintenanceManagerMock.disableMaintenanceModeCallsCount)
		XCTAssertEqual([domain.identifier], adapterCacheMock.removeItemIdentifierReceivedInvocations)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
	}

	func testGetAdapterCachedShouldAutoLockEnableMaintenanceModeFailed() throws {
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		let fileProviderAdapterStub = FileProviderAdapterTypeMock()
		let maintenanceManagerMock = MaintenanceManagerMock()
		maintenanceManagerMock.enableMaintenanceModeThrowableError = ErrorMock.test
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: fileProviderAdapterStub, maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		XCTAssertThrowsError(try fileProviderAdapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.defaultLock, error as? UnlockMonitorError)
		}
		XCTAssertFalse(maintenanceManagerMock.disableMaintenanceModeCalled)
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
		let notificactorMock = FileProviderNotificatorTypeMock()
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = notificactorMock
		fileProviderAdapterManager.forceLockVault(with: domain.identifier)
		XCTAssertEqual([domain.identifier], adapterCacheMock.removeItemIdentifierReceivedInvocations)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
		XCTAssertEqual(1, notificatorManagerMock.getFileProviderNotificatorForCallsCount)
		XCTAssertEqual(domain.identifier, notificatorManagerMock.getFileProviderNotificatorForReceivedDomain?.identifier)
		XCTAssertEqual(1, notificactorMock.refreshWorkingSetCallsCount)
	}

	func testGracefulLockVaultDisablesMaintenanceModeIfLockFailed() {
		let maintenanceManagerMock = MaintenanceManagerMock()
		masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDThrowableError = ErrorMock.test
		adapterCacheMock.getItemIdentifierReturnValue = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		XCTAssertThrowsError(try fileProviderAdapterManager.gracefulLockVault(with: domain.identifier)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertEqual(1, maintenanceManagerMock.enableMaintenanceModeCallsCount)
		XCTAssertEqual(1, maintenanceManagerMock.disableMaintenanceModeCallsCount)
	}

	func testGracefulLockVaultAdapterNotCached() throws {
		adapterCacheMock.getItemIdentifierReturnValue = nil
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		try fileProviderAdapterManager.gracefulLockVault(with: domain.identifier)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
		XCTAssertEqual(1, fileProviderNotificatorMock.refreshWorkingSetCallsCount)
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
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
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
		XCTAssertEqual(.success, unlockReachedVaultManager.wait(timeout: .now() + 5))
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
		XCTAssertEqual(.success, operationStarted.wait(timeout: .now() + 5))
		XCTAssertEqual(.timedOut, operationFinished.wait(timeout: .now() + 0.5))
		unlockMayContinue.signal()
		XCTAssertEqual(.success, operationFinished.wait(timeout: .now() + 5))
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
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: kek, dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)

		XCTAssertEqual(1, vaultManagerMock.manualUnlockVaultWithUIDKekCallsCount)
		XCTAssertEqual(vaultUID, vaultManagerMock.manualUnlockVaultWithUIDKekReceivedArguments?.vaultUID)
		XCTAssertEqual(kek, vaultManagerMock.manualUnlockVaultWithUIDKekReceivedArguments?.kek)

		XCTAssertEqual(1, adapterCacheMock.cacheItemIdentifierCallsCount)
		let cacheItemIdentifierReceivedArguments = try XCTUnwrap(adapterCacheMock.cacheItemIdentifierReceivedArguments)
		XCTAssertEqual(domain.identifier, cacheItemIdentifierReceivedArguments.identifier)

		try assertLastUsedDateSet()
	}

	func testUnlockVaultWithKekVaultManagerFailed() {
		vaultManagerMock.manualUnlockVaultWithUIDKekThrowableError = ErrorMock.test
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, kek: [UInt8](repeating: 0x55, count: 32), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertFalse(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCalled)
	}

	func testUnlockVaultWithRawKeyVaultManagerFailed() {
		vaultManagerMock.manualUnlockVaultWithUIDRawKeyThrowableError = ErrorMock.test
		XCTAssertThrowsError(try fileProviderAdapterManager.unlockVault(with: domain.identifier, rawKey: [UInt8](repeating: 0x55, count: 64), dbPath: dbPath, delegate: localURLProviderMock, notificator: fileProviderNotificatorMock, taskRegistrator: taskRegistratorMock)) { error in
			XCTAssertEqual(.test, error as? ErrorMock)
		}
		XCTAssertFalse(adapterCacheMock.cacheItemIdentifierCalled)
		XCTAssertFalse(vaultKeepUnlockedSettingsMock.setLastUsedDateForVaultUIDCalled)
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
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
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
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		let maintenanceManagerMock = MaintenanceManagerMock()
		let adapterCacheItem = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		var cache = [NSFileProviderDomainIdentifier: AdapterCacheItem]()
		cache[domain.identifier] = adapterCacheItem
		adapterCacheMock.getItemIdentifierClosure = { return cache[$0] }
		adapterCacheMock.removeItemIdentifierClosure = { cache[$0] = nil }
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		XCTAssertFalse(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
		XCTAssertEqual([vaultUID], vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReceivedInvocations)
		XCTAssertEqual(1, maintenanceManagerMock.enableMaintenanceModeCallsCount)
		XCTAssertEqual(1, maintenanceManagerMock.disableMaintenanceModeCallsCount)
		XCTAssert(cache.isEmpty)
	}

	func testVaultIsUnlockedAutoLocksEnableMaintenanceModeFailed() {
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = fileProviderNotificatorMock
		let maintenanceManagerMock = MaintenanceManagerMock()
		maintenanceManagerMock.enableMaintenanceModeThrowableError = ErrorMock.test
		let adapterCacheItem = AdapterCacheItem(adapter: FileProviderAdapterTypeMock(), maintenanceManager: maintenanceManagerMock, workingSetObserver: workingSetObservationMock)
		var cache = [NSFileProviderDomainIdentifier: AdapterCacheItem]()
		cache[domain.identifier] = adapterCacheItem
		adapterCacheMock.getItemIdentifierClosure = { return cache[$0] }
		adapterCacheMock.removeItemIdentifierClosure = { cache[$0] = nil }
		vaultKeepUnlockedHelperMock.shouldAutoLockVaultWithVaultUIDReturnValue = true
		XCTAssertFalse(fileProviderAdapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier))
		XCTAssertFalse(maintenanceManagerMock.disableMaintenanceModeCalled)
		XCTAssertEqual([vaultUID], masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDReceivedInvocations)
		XCTAssert(cache.isEmpty)
	}
}
