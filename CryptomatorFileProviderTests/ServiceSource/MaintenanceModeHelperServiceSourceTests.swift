//
//  MaintenanceModeHelperServiceSourceTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class MaintenanceModeHelperServiceSourceTests: CloudTaskExecutorTestCase {
	var database: DatabaseQueue!
	var maintenanceManager: MaintenanceDBManager!
	var provider: VaultProviderMock!
	private var masterkeyCacheManagerMock: MasterkeyCacheManagerMock!

	override func setUp() async throws {
		try await super.setUp()
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		maintenanceManager = MaintenanceDBManager(database: database)
		provider = VaultProviderMock()
		masterkeyCacheManagerMock = MasterkeyCacheManagerMock()
		moveLeftoverLockManagerMock.seedEntry()
	}

	func testEnablingWaitsForRunningCleanup() async throws {
		let (lock, releaseCleanup) = await createLockWithRunningCleanup()
		let serviceSource = createServiceSource(lock: lock)

		let enabling = Task {
			try await serviceSource.enableMaintenanceMode(operationID: "A", movesVault: false, isAbandoned: { false })
		}
		await assertStaysBlocked { try await enabling.value }
		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
		releaseCleanup.fulfill(())
		try await enabling.value
		XCTAssert(try maintenanceManager.isMaintenanceModeEnabled())
	}

	func testEnabledMaintenanceRefusesMutationsAndSkipsCleanupsUntilDisabled() async throws {
		let lock = createMoveLeftoverLock()
		let generation = activateGeneration(of: lock, provider: provider, maintenanceFlag: maintenanceFlag())
		try await createServiceSource(lock: lock).enableMaintenanceMode(operationID: "A", movesVault: false, isAbandoned: { false })

		await XCTAssertThrowsAsyncError(try await lock.withFolderMutation(token: generation.token, refusal: .folderDeletionLocked(name: "a")) { _ in })
		let skippedOutcome = await lock.cleanUp()
		XCTAssertEqual(.failed, skippedOutcome)
		XCTAssert(provider.calls.isEmpty)

		try maintenanceManager.disableMaintenanceMode(operationID: "A")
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
		try await createServiceSource().enableMaintenanceMode(operationID: "A", movesVault: false, isAbandoned: { false })
		XCTAssert(try maintenanceManager.isMaintenanceModeEnabled())
	}

	func testFailedLockLookupLeavesFlagUnset() async throws {
		let serviceSource = createServiceSource(lookup: { _ in throw CloudTaskTestError.correctPassthrough })
		await XCTAssertThrowsAsyncError(try await serviceSource.enableMaintenanceMode(operationID: "A", movesVault: false, isAbandoned: { false })) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
	}

	// MARK: - Connections

	func testClientThatGoesAwayDisablesItsMaintenanceMode() async throws {
		let serviceSource = createServiceSource()
		let connection = try connect(to: serviceSource)
		try await enableMaintenanceMode(operationID: "A", over: connection)
		XCTAssert(try maintenanceManager.isMaintenanceModeEnabled())

		connection.invalidate()
		await fulfillment(of: [serviceSource.connectionHandled], timeout: 120.0)

		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
	}

	func testClientThatGoesAwayWhileEnablingWaitsForACleanupLocksNothing() async throws {
		let (lock, releaseCleanup) = await createLockWithRunningCleanup()
		let lockLookedUp = XCTestExpectation(description: "Lock looked up")
		let serviceSource = createServiceSource(lookup: { _ in
			lockLookedUp.fulfill()
			return lock
		})
		let connection = try connect(to: serviceSource)
		sendEnableMaintenanceMode(operationID: "A", over: connection)
		await fulfillment(of: [lockLookedUp], timeout: 120.0)

		connection.invalidate()
		await fulfillment(of: [serviceSource.connectionHandled], timeout: 120.0)
		releaseCleanup.fulfill(())
		await fulfillment(of: [serviceSource.enablingEnded], timeout: 120.0)

		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
		XCTAssertFalse(masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDCalled, "Locked the vault for an operation that is gone")
	}

	/// Stands for a new connection that got the identifier of a lost one while the operation of the lost one still waits.
	func testLaterOperationWithTheSameConnectionIDReplacesTheWaitingOne() async throws {
		let (lock, releaseCleanup) = await createLockWithRunningCleanup()
		let lockLookedUp = XCTestExpectation(description: "Lock looked up for both")
		lockLookedUp.expectedFulfillmentCount = 2
		let serviceSource = createServiceSource(lookup: { _ in
			lockLookedUp.fulfill()
			return lock
		})
		let connection = try connect(to: serviceSource)
		let firstReply = sendEnableMaintenanceMode(operationID: "A", over: connection)
		let secondReply = sendEnableMaintenanceMode(operationID: "B", over: connection)
		await fulfillment(of: [lockLookedUp], timeout: 120.0)

		releaseCleanup.fulfill(())

		let firstError = try await firstReply.value
		let secondError = try await secondReply.value
		XCTAssertEqual((CancellationError() as NSError).domain, firstError?.domain, "\(String(describing: firstError))")
		XCTAssertNil(secondError)
		XCTAssertEqual("B", try maintenanceManager.maintenanceState().operationID)
		connection.invalidate()
	}

	func testClientThatGoesAwayRightBeforeTheWriteLeavesMaintenanceModeDisabled() async throws {
		try await assertClientLostAroundTheWriteLeavesMaintenanceModeDisabled(writesBeforeLoss: false)
	}

	func testClientThatGoesAwayRightAfterTheWriteLeavesMaintenanceModeDisabled() async throws {
		try await assertClientLostAroundTheWriteLeavesMaintenanceModeDisabled(writesBeforeLoss: true)
	}

	private func assertClientLostAroundTheWriteLeavesMaintenanceModeDisabled(writesBeforeLoss: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
		let enablingReached = XCTestExpectation(description: "Enabling reached")
		let clientIsGone = DispatchSemaphore(value: 0)
		let serviceSource = createServiceSource(enableMaintenanceModeAndLockVault: { maintenanceManager, operationID, _, _ in
			if writesBeforeLoss {
				try maintenanceManager.enableMaintenanceMode(operationID: operationID, requiring: .noOpenTask) {}
			}
			enablingReached.fulfill()
			XCTAssertEqual(.success, clientIsGone.wait(timeout: .now() + 120), file: file, line: line)
			if !writesBeforeLoss {
				try maintenanceManager.enableMaintenanceMode(operationID: operationID, requiring: .noOpenTask) {}
			}
		})
		let connection = try connect(to: serviceSource)
		sendEnableMaintenanceMode(operationID: "A", over: connection)
		await fulfillment(of: [enablingReached], timeout: 120.0)

		connection.invalidate()
		await fulfillment(of: [serviceSource.connectionHandled], timeout: 120.0)
		clientIsGone.signal()
		await fulfillment(of: [serviceSource.enablingEnded], timeout: 120.0)

		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled(), file: file, line: line)
	}

	func testClosingTheConnectionOfAnEndedOperationLeavesTheNextOne() async throws {
		let serviceSource = createServiceSource()
		let firstConnection = try connect(to: serviceSource)
		try await enableMaintenanceMode(operationID: "A", over: firstConnection)
		try await disableMaintenanceMode(operationID: "A", over: connect(to: serviceSource))
		let secondConnection = try connect(to: serviceSource)
		try await enableMaintenanceMode(operationID: "B", over: secondConnection)

		firstConnection.invalidate()
		await fulfillment(of: [serviceSource.connectionHandled], timeout: 120.0)

		XCTAssertEqual("B", try maintenanceManager.maintenanceState().operationID)
		secondConnection.invalidate()
	}

	func testClientReadsAndDisablesTheMaintenanceModeItFinds() async throws {
		let serviceSource = createServiceSource()
		let connection = try connect(to: serviceSource)
		let initialState = try await maintenanceState(over: connection)
		XCTAssertEqual(.disabled, initialState)

		for operationID in ["A", nil] {
			try await database.write { db in
				try db.execute(sql: "INSERT OR REPLACE INTO maintenanceMode (id, flag, operationID) VALUES (1, 1, ?)", arguments: [operationID])
			}
			let enabledState = try await maintenanceState(over: connection)
			XCTAssertEqual(.enabled(operationID: operationID), enabledState)

			try await sendDisableMaintenanceMode(operationID: operationID, over: connection)
			let disabledState = try await maintenanceState(over: connection)
			XCTAssertEqual(.disabled, disabledState)
		}
		connection.invalidate()
	}

	/// The app would otherwise take the vault for one that isn't being changed.
	func testUnreadableStateIsReportedAsAnError() async throws {
		let serviceSource = createServiceSource()
		let connection = try connect(to: serviceSource)
		try await database.write { db in
			try db.execute(sql: "DROP TABLE maintenanceMode")
		}

		await XCTAssertThrowsAsyncError(try await maintenanceState(over: connection)) { error in
			XCTAssertEqual(VaultDatabaseError.errorDomain, (error as NSError).domain)
		}
		connection.invalidate()
	}

	func testFailedLockIsReportedAndLeavesMaintenanceModeDisabled() async throws {
		masterkeyCacheManagerMock.removeCachedMasterkeyForVaultUIDThrowableError = CocoaError(.featureUnsupported)
		let serviceSource = createServiceSource()
		let connection = try connect(to: serviceSource)

		await XCTAssertThrowsAsyncError(try await enableMaintenanceMode(operationID: "A", over: connection)) { error in
			XCTAssertEqual(.featureUnsupported, (error as? CocoaError)?.code)
		}

		connection.invalidate()
		await fulfillment(of: [serviceSource.connectionHandled], timeout: 120.0)
		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
	}

	func testClientTellsWhetherItMovesTheVault() async throws {
		for lock in [nil, createActiveLock()] {
			let receivedMovesVault = OSAllocatedUnfairLock(initialState: [Bool]())
			let serviceSource = createServiceSource(lookup: { _ in lock }, enableMaintenanceModeAndLockVault: { _, _, movesVault, _ in
				receivedMovesVault.withLock { $0.append(movesVault) }
			})
			let connection = try connect(to: serviceSource)

			for movesVault in [true, false] {
				try await enableMaintenanceMode(operationID: "A", movesVault: movesVault, over: connection)
			}

			XCTAssertEqual([true, false], receivedMovesVault.withLock { $0 }, "With a lock: \(lock != nil)")
			connection.invalidate()
		}
	}

	func testWaitingUploadRefusesOnlyAnOperationThatMovesTheVault() async throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try ItemMetadataDBManager(database: database).cacheMetadata(itemMetadata)
		try await database.insertUploadTaskRecord(for: itemMetadata)
		let serviceSource = createServiceSource()
		let connection = try connect(to: serviceSource)
		defer {
			connection.invalidate()
		}

		let logger = try await CapturingLogger.capture {
			let error = try await sendEnableMaintenanceMode(operationID: "A", movesVault: true, over: connection).value
			XCTAssertEqual(XPCErrorHelper.bridgeError(MaintenanceModeError.waitingChanges), error)
		}
		XCTAssert(logger.messages(with: .error).contains { $0.contains("maintenance mode of vault \(NSFileProviderDomainIdentifier.test.rawValue) failed") }, "\(logger.messages)")

		try await enableMaintenanceMode(operationID: "A", movesVault: false, over: connection)
	}

	private func connect(to serviceSource: ServiceSource) throws -> NSXPCConnection {
		let connection = try NSXPCConnection(listenerEndpoint: serviceSource.makeListenerEndpoint())
		connection.remoteObjectInterface = NSXPCInterface(with: MaintenanceModeHelper.self)
		connection.resume()
		return connection
	}

	@discardableResult
	private func sendEnableMaintenanceMode(operationID: String, movesVault: Bool = false, over connection: NSXPCConnection) -> OneShotSignal<NSError?> {
		let reply = OneShotSignal<NSError?>()
		let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable in reply.reject($0) } as? MaintenanceModeHelper
		proxy?.enableMaintenanceMode(operationID: operationID, movesVault: movesVault) { @Sendable in reply.fulfill($0) }
		return reply
	}

	private func enableMaintenanceMode(operationID: String, movesVault: Bool = false, over connection: NSXPCConnection) async throws {
		if let error = try await sendEnableMaintenanceMode(operationID: operationID, movesVault: movesVault, over: connection).value {
			throw error
		}
	}

	private func disableMaintenanceMode(operationID: String, over connection: NSXPCConnection) async throws {
		try await sendDisableMaintenanceMode(operationID: operationID, over: connection)
		connection.invalidate()
	}

	private func sendDisableMaintenanceMode(operationID: String?, over connection: NSXPCConnection) async throws {
		let reply = OneShotSignal<NSError?>()
		let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable in reply.reject($0) } as? MaintenanceModeHelper
		proxy?.disableMaintenanceMode(operationID: operationID) { @Sendable in reply.fulfill($0) }
		let error = try await reply.value
		XCTAssertNil(error)
	}

	private func maintenanceState(over connection: NSXPCConnection) async throws -> MaintenanceState {
		let reply = OneShotSignal<MaintenanceState>()
		let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable in reply.reject($0) } as? MaintenanceModeHelper
		proxy?.getMaintenanceState { @Sendable isEnabled, operationID, error in
			if let error {
				reply.reject(error)
			} else {
				reply.fulfill(isEnabled ? .enabled(operationID: operationID) : .disabled)
			}
		}
		return try await reply.value
	}

	// MARK: - Helpers

	private func createLockWithRunningCleanup() async -> (VaultMoveLeftoverLock, OneShotSignal<Void>) {
		let lock = createActiveLock()
		let cleanupStarted = XCTestExpectation(description: "Cleanup started")
		let releaseCleanup = OneShotSignal<Void>()
		provider.responses.cleanupMoveSource = { _ in
			cleanupStarted.fulfill()
			try await releaseCleanup.value
			return .unresolved
		}
		lock.scheduleCleanUp()
		await fulfillment(of: [cleanupStarted], timeout: 120.0)
		return (lock, releaseCleanup)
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

	private func createServiceSource(lock: VaultMoveLeftoverLock) -> ObservedServiceSource {
		return createServiceSource(lookup: { _ in lock })
	}

	/// Locks through an adapter manager of its own unless the test replaces that call.
	private func createServiceSource(lookup: @escaping @Sendable (String) throws -> VaultMoveLeftoverLock? = { _ in nil }, enableMaintenanceModeAndLockVault: MaintenanceModeHelperServiceSource.EnableMaintenanceModeAndLockVault? = nil) -> ObservedServiceSource {
		let notificatorManagerMock = FileProviderNotificatorManagerTypeMock()
		notificatorManagerMock.getFileProviderNotificatorForReturnValue = FileProviderNotificatorTypeMock()
		let adapterManager = FileProviderAdapterManager(masterkeyCacheManager: masterkeyCacheManagerMock, vaultKeepUnlockedHelper: VaultKeepUnlockedHelperMock(), vaultKeepUnlockedSettings: VaultKeepUnlockedSettingsMock(), vaultManager: VaultManagerMock(), adapterCache: FileProviderAdapterCache(), notificatorManager: notificatorManagerMock, unlockMonitor: UnlockMonitor(), providerIdentifier: "Test", uploadsNeedRunningProcess: { _ in false })
		let domain = NSFileProviderDomain(identifier: .test, displayName: "Test", pathRelativeToDocumentStorage: "")
		return ObservedServiceSource(databaseHelper: InMemoryDatabaseHelper(database: database), providerIdentifier: "Test", domain: domain, moveLeftoverLockLookup: lookup, enableMaintenanceModeAndLockVault: enableMaintenanceModeAndLockVault ?? MaintenanceModeHelperServiceSource.enableMaintenanceModeAndLockVault(with: .test, through: adapterManager))
	}
}

private final class ObservedServiceSource: MaintenanceModeHelperServiceSource, @unchecked Sendable {
	/// Fulfilled for the first connection that enabled the maintenance mode, because others close as well.
	let connectionHandled = XCTestExpectation(description: "Lost connection handled")
	let enablingEnded = XCTestExpectation(description: "Enabling ended")
	private let firstEnablingConnectionID = OSAllocatedUnfairLock<ObjectIdentifier?>(initialState: nil)

	override func enableMaintenanceMode(operationID: String, movesVault: Bool, reply: @escaping (NSError?) -> Void) {
		let connectionID = NSXPCConnection.current().map { ObjectIdentifier($0) }
		firstEnablingConnectionID.withLock { $0 = $0 ?? connectionID }
		super.enableMaintenanceMode(operationID: operationID, movesVault: movesVault, reply: reply)
	}

	override func connectionDidInvalidate(_ connectionID: ObjectIdentifier) {
		super.connectionDidInvalidate(connectionID)
		if firstEnablingConnectionID.withLock({ $0 == connectionID }) {
			connectionHandled.fulfill()
		}
	}

	override func enableMaintenanceMode(operationID: String, movesVault: Bool, isAbandoned: @escaping @Sendable () -> Bool) async throws {
		defer {
			enablingEnded.fulfill()
		}
		try await super.enableMaintenanceMode(operationID: operationID, movesVault: movesVault, isAbandoned: isAbandoned)
	}
}

private struct InMemoryDatabaseHelper: DatabaseHelping {
	let database: DatabaseQueue

	func getDatabaseURL(for _: NSFileProviderDomain) -> URL {
		return FileManager.default.temporaryDirectory
	}

	func getMigratedDB(at _: URL, purposeIdentifier _: String) throws -> DatabaseWriter {
		return database
	}
}
