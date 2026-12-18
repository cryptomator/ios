//
//  MaintenanceModeHelperServiceSourceTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class MaintenanceModeHelperServiceSourceTests: CloudTaskExecutorTestCase {
	var database: DatabaseQueue!
	var maintenanceManager: MaintenanceDBManager!
	var provider: VaultProviderMock!

	override func setUp() async throws {
		try await super.setUp()
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		maintenanceManager = MaintenanceDBManager(database: database)
		provider = VaultProviderMock()
		moveLeftoverLockManagerMock.seedEntry()
	}

	func testEnablingWaitsForRunningCleanup() async throws {
		let lock = createActiveLock()
		let cleanupStarted = XCTestExpectation(description: "Cleanup started")
		let releaseCleanup = OneShotSignal<Void>()
		provider.responses.cleanupMoveSource = { _ in
			cleanupStarted.fulfill()
			try await releaseCleanup.value
			return .unresolved
		}
		lock.scheduleCleanUp()
		await fulfillment(of: [cleanupStarted], timeout: 5.0)
		let serviceSource = createServiceSource(lock: lock)

		let enabling = Task {
			try await serviceSource.enableMaintenanceMode()
		}
		await assertStaysBlocked({ try await enabling.value }, for: 0.3)
		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
		releaseCleanup.fulfill(())
		try await enabling.value
		XCTAssert(try maintenanceManager.isMaintenanceModeEnabled())
	}

	func testEnabledMaintenanceRefusesMutationsAndSkipsCleanupsUntilDisabled() async throws {
		let lock = createMoveLeftoverLock()
		let generation = activateGeneration(of: lock, provider: provider, maintenanceFlag: maintenanceFlag())
		try await createServiceSource(lock: lock).enableMaintenanceMode()

		await XCTAssertThrowsAsyncError(try await lock.withFolderMutation(token: generation.token, refusal: .folderDeletionLocked(name: "a")) { _ in })
		let skippedOutcome = await lock.cleanUp()
		XCTAssertEqual(.failed, skippedOutcome)
		XCTAssert(provider.calls.isEmpty)

		try maintenanceManager.disableMaintenanceMode()
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.noEntries, outcome)
	}

	func testRestartedLockSkipsScheduledCleanupInMaintenance() async throws {
		try maintenanceManager.enableMaintenanceMode()
		let lock = createActiveLock()
		await lock.scheduleCleanUp().value
		XCTAssert(provider.calls.isEmpty)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testEnablingWithoutLockSetsFlag() async throws {
		try await createServiceSource(lookup: { _ in nil }).enableMaintenanceMode()
		XCTAssert(try maintenanceManager.isMaintenanceModeEnabled())
	}

	func testFailedLockLookupLeavesFlagUnset() async throws {
		let serviceSource = createServiceSource(lookup: { _ in throw CloudTaskTestError.correctPassthrough })
		await XCTAssertThrowsAsyncError(try await serviceSource.enableMaintenanceMode()) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
	}

	private func createActiveLock() -> VaultMoveLeftoverLock {
		let lock = createMoveLeftoverLock()
		_ = activateGeneration(of: lock, provider: provider, maintenanceFlag: maintenanceFlag())
		return lock
	}

	private func maintenanceFlag() -> @Sendable () -> Bool {
		let maintenanceManager = maintenanceManager!
		return {
			(try? maintenanceManager.isMaintenanceModeEnabled()) ?? true
		}
	}

	private func createServiceSource(lock: VaultMoveLeftoverLock) -> MaintenanceModeHelperServiceSource {
		return createServiceSource(lookup: { _ in lock })
	}

	private func createServiceSource(lookup: @escaping @Sendable (String) throws -> VaultMoveLeftoverLock?) -> MaintenanceModeHelperServiceSource {
		let domain = NSFileProviderDomain(identifier: .test, displayName: "Test", pathRelativeToDocumentStorage: "")
		return MaintenanceModeHelperServiceSource(databaseHelper: InMemoryDatabaseHelper(database: database), providerIdentifier: "Test", domain: domain, moveLeftoverLockLookup: lookup)
	}
}

private struct InMemoryDatabaseHelper: DatabaseHelping {
	let database: DatabaseQueue

	func getDatabaseURL(for domain: NSFileProviderDomain) -> URL {
		return FileManager.default.temporaryDirectory
	}

	func getMigratedDB(at databaseURL: URL, purposeIdentifier: String) throws -> DatabaseWriter {
		return database
	}
}
