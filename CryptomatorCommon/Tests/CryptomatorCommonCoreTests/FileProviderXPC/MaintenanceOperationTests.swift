//
//  MaintenanceOperationTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 24.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Dependencies
import FileProvider
import os
import XCTest
@testable import CryptomatorCommonCore

@MainActor
final class MaintenanceOperationTests: XCTestCase {
	private let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("vault-1"), displayName: "Vault", pathRelativeToDocumentStorage: "vault-1")
	private let connectionError = NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionInterrupted)
	private var connector: FileProviderConnectorMock!
	private var helper: MaintenanceModeHelperMock!
	/// Whether the connection that enabled the maintenance mode was still open at each call that disables it.
	private var enablingConnectionWasOpen = [Bool]()

	override func setUp() async throws {
		try await super.setUp()
		connector = FileProviderConnectorMock()
		helper = MaintenanceModeHelperMock()
		connector.connections.setProxy(helper!, for: .maintenanceModeHelper)
		helper.disableMaintenanceModeClosure = { [unowned self] operationID, reply in
			enablingConnectionWasOpen.append(!invalidatedConnections.contains(1))
			helper.disableIfMatching(operationID)
			reply(nil)
		}
	}

	// MARK: - performWithLockedVault

	func testOperationRunsWhileMaintenanceModeIsEnabledAndItsConnectionIsOpen() async throws {
		var runCount = 0
		try await connector.performWithLockedVault(domain: domain, movesVault: false) {
			runCount += 1
			XCTAssert(helper.isMaintenanceModeEnabled)
			XCTAssert(isRunning(helper.operationID))
		}

		XCTAssertEqual(1, runCount)
		XCTAssertFalse(helper.isMaintenanceModeEnabled)
		XCTAssertFalse(isRunning(helper.enableMaintenanceModeReceivedOperationIDs.first))
		XCTAssertEqual([true], enablingConnectionWasOpen)
		try await assertReleasesConnections(3)
	}

	/// The cleanup can run at any time and would otherwise release the maintenance mode of an operation that still waits for the reply.
	func testOperationCountsAsRunningBeforeItEnablesTheMaintenanceMode() async throws {
		var enablingCount = 0
		helper.enableMaintenanceModeClosure = { [unowned self] operationID, reply in
			enablingCount += 1
			XCTAssert(isRunning(operationID))
			reply(nil)
		}

		try await connector.performWithLockedVault(domain: domain, movesVault: false) {}

		XCTAssertEqual(1, enablingCount)
	}

	func testFailedOperationDisablesMaintenanceModeAndThrowsItsError() async throws {
		let error = await performFailingOperation { throw CocoaError(.featureUnsupported) }

		XCTAssertEqual(.featureUnsupported, (error as? CocoaError)?.code)

		XCTAssertFalse(helper.isMaintenanceModeEnabled)
		XCTAssertFalse(isRunning(helper.enableMaintenanceModeReceivedOperationIDs.first))
		XCTAssertEqual([true], enablingConnectionWasOpen)
		try await assertReleasesConnections(3)
	}

	func testRefusedOperationNeverRuns() async throws {
		helper.enableMaintenanceModeClosure = { _, reply in reply(MaintenanceModeError.runningCloudTask as NSError) }

		let error = await performFailingOperation { XCTFail("Ran although it was refused") }

		XCTAssertEqual(.runningCloudTask, error as? MaintenanceModeError)

		XCTAssertFalse(helper.disableMaintenanceModeCalled)
		XCTAssertFalse(isRunning(helper.enableMaintenanceModeReceivedOperationIDs.first))
		try await assertReleasesConnections(2)
	}

	func testLostReplyToEnablingUndoesItAndNeverRunsTheOperation() async throws {
		connector.connections.setErrors([nil, connectionError], for: .maintenanceModeHelper)

		let error = await performFailingOperation { XCTFail("Ran without knowing whether the vault is locked") }

		XCTAssertEqual(connectionError, error as NSError?)

		XCTAssertEqual(1, helper.enableMaintenanceModeReceivedOperationIDs.count)
		XCTAssertEqual(helper.enableMaintenanceModeReceivedOperationIDs, helper.disableMaintenanceModeReceivedOperationIDs)
		XCTAssertFalse(helper.isMaintenanceModeEnabled)
		XCTAssertFalse(isRunning(helper.enableMaintenanceModeReceivedOperationIDs.first))
		XCTAssertEqual([false], enablingConnectionWasOpen, "The service would keep an enabling that is still on its way")
		try await assertReleasesConnections(3)
	}

	func testOperationSucceedsWhenMaintenanceModeCannotBeDisabled() async throws {
		helper.disableMaintenanceModeClosure = { _, reply in reply(NSError(domain: "Test", code: 1)) }
		var runCount = 0

		try await connector.performWithLockedVault(domain: domain, movesVault: false) { runCount += 1 }

		XCTAssertEqual(1, runCount)
		XCTAssertFalse(isRunning(helper.operationID), "The cleanup would leave the maintenance mode alone until the app restarts")
		try await assertReleasesConnections(3)
	}

	func testUnansweredStateAndDisablingEndAtTheDeadline() async {
		var unansweredCalls = [String]()
		helper.getMaintenanceStateClosure = { _ in unansweredCalls.append("state") }
		helper.disableMaintenanceModeClosure = { _, _ in unansweredCalls.append("disabling") }
		let ended = XCTestExpectation(description: "Operation ended")
		Task {
			try await withDependencies {
				$0.maintenanceCallTimeout = .milliseconds(100)
			} operation: {
				try await connector.performWithLockedVault(domain: domain, movesVault: false) {}
			}
			ended.fulfill()
		}
		await fulfillment(of: [ended], timeout: 120.0)
		XCTAssertEqual(1, helper.enableMaintenanceModeReceivedOperationIDs.count)
		XCTAssertEqual(["state", "disabling"], unansweredCalls)
	}

	func testEndOfAnOperationLeavesTheOneOfAnotherVault() async throws {
		let otherDomain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("vault-2"), displayName: "Other", pathRelativeToDocumentStorage: "vault-2")
		let otherConnector = FileProviderConnectorMock()
		let otherHelper = MaintenanceModeHelperMock()
		otherConnector.connections.setProxy(otherHelper, for: .maintenanceModeHelper)

		try await connector.performWithLockedVault(domain: domain, movesVault: false) {
			try await otherConnector.performWithLockedVault(domain: otherDomain, movesVault: false) {
				XCTAssert(otherHelper.isMaintenanceModeEnabled)
			}
			XCTAssertFalse(otherHelper.isMaintenanceModeEnabled)
			XCTAssert(helper.isMaintenanceModeEnabled)
			XCTAssert(isRunning(helper.operationID))
		}
	}

	func testOperationReleasesAnAbandonedMaintenanceModeFirst() async throws {
		helper.isMaintenanceModeEnabled = true
		helper.operationID = "Abandoned"
		var runCount = 0

		try await connector.performWithLockedVault(domain: domain, movesVault: false) { runCount += 1 }

		XCTAssertEqual(1, runCount)
	}

	// MARK: - releaseAbandonedMaintenanceMode

	func testReleaseLeavesTheMaintenanceModeOfARunningOperation() async throws {
		try await connector.performWithLockedVault(domain: domain, movesVault: false) {
			await connector.releaseAbandonedMaintenanceMode(domainIdentifier: domain.identifier)
			XCTAssert(helper.isMaintenanceModeEnabled)
			XCTAssertFalse(helper.disableMaintenanceModeCalled)
		}
	}

	func testReleaseDisablesAMaintenanceModeThatNoOperationHolds() async {
		for operationID in ["Abandoned", nil] {
			helper.isMaintenanceModeEnabled = true
			helper.operationID = operationID
			await connector.releaseAbandonedMaintenanceMode(domainIdentifier: domain.identifier)
			XCTAssertFalse(helper.isMaintenanceModeEnabled, "Left the ID \(operationID ?? "nil")")
		}
	}

	func testReleaseLeavesAnOperationThatStartedAfterItReadTheState() async {
		helper.getMaintenanceStateClosure = { [helper] reply in
			reply(true, "Abandoned", nil)
			helper?.isMaintenanceModeEnabled = true
			helper?.operationID = "Newer"
		}

		await connector.releaseAbandonedMaintenanceMode(domainIdentifier: domain.identifier)

		XCTAssertEqual(["Abandoned"], helper.disableMaintenanceModeReceivedOperationIDs)
		XCTAssertEqual("Newer", helper.operationID)
	}

	func testUnreadableStateIsUnavailable() async {
		helper.getMaintenanceStateClosure = { reply in reply(false, nil, NSError(domain: "Test", code: 1)) }
		let state = await connector.maintenanceState(domainIdentifier: domain.identifier)
		XCTAssertEqual(.unavailable, state)
	}

	// MARK: - Real Connections

	/// XPC delivers the replies on a queue of its own.
	func testOperationRunsOverARealConnection() async throws {
		let service = MaintenanceService()
		let connector = RealConnectionConnector(service: service)
		var runCount = 0

		try await connector.performWithLockedVault(domain: domain, movesVault: false) {
			runCount += 1
			XCTAssertEqual(service.enabledOperationIDs, service.operationID.map { [$0] })
			XCTAssert(isRunning(service.operationID))
		}

		XCTAssertEqual(1, runCount)
		XCTAssertEqual(1, service.enabledOperationIDs.count)
		XCTAssertNil(service.operationID)
	}

	func testRealConnectionThatBreaksDuringEnablingEndsTheOperation() async {
		let service = MaintenanceService(breaksConnectionWhenEnabling: true)
		let connector = RealConnectionConnector(service: service)
		let ended = XCTestExpectation(description: "Operation ended")
		let domain = domain
		Task {
			do {
				try await connector.performWithLockedVault(domain: domain, movesVault: false) { XCTFail("Ran without knowing whether the vault is locked") }
				XCTFail("Succeeded without knowing whether the vault is locked")
			} catch {
				XCTAssertEqual(NSCocoaErrorDomain, (error as NSError).domain, "\(error)")
			}
			ended.fulfill()
		}
		await fulfillment(of: [ended], timeout: 120.0)

		XCTAssertEqual(1, service.enabledOperationIDs.count)
		XCTAssertNil(service.operationID)
	}

	// MARK: - Helpers

	private var invalidatedConnections: [Int] {
		connector.connections.invalidatedConnections(for: .maintenanceModeHelper)
	}

	private func isRunning(_ operationID: String?) -> Bool {
		return operationID.map(RunningMaintenanceOperations.operationIDs.contains) ?? false
	}

	private func performFailingOperation(_ operation: @MainActor () async throws -> Void) async -> Error? {
		do {
			try await connector.performWithLockedVault(domain: domain, movesVault: false, operation: operation)
			return nil
		} catch {
			return error
		}
	}

	/// A call with a deadline can return its result before it releases its connection.
	private func assertReleasesConnections(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
		let deadline = Date().addingTimeInterval(120)
		while invalidatedConnections.count < count, Date() < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		XCTAssertEqual(Array(0 ..< count), invalidatedConnections.sorted(), file: file, line: line)
	}
}

private struct RealConnectionConnector: FileProviderConnector {
	let service: MaintenanceService

	func getXPC<T>(serviceName _: NSFileProviderServiceName, domain _: NSFileProviderDomain?) async throws -> XPC<T> {
		return try XPC(connection: NSXPCConnection(listenerEndpoint: service.listener.endpoint))
	}

	func getXPC<T>(serviceName: NSFileProviderServiceName, domainIdentifier _: NSFileProviderDomainIdentifier) async throws -> XPC<T> {
		return try await getXPC(serviceName: serviceName, domain: nil)
	}
}

/// @unchecked Sendable: `state` is guarded by its lock, and nothing else is mutated after init
private final class MaintenanceService: NSObject, MaintenanceModeHelper, NSXPCListenerDelegate, @unchecked Sendable {
	private struct State {
		var operationID: String?
		var enabledOperationIDs = [String]()
	}

	let listener = NSXPCListener.anonymous()
	private let breaksConnectionWhenEnabling: Bool
	private let state = OSAllocatedUnfairLock(initialState: State())

	init(breaksConnectionWhenEnabling: Bool = false) {
		self.breaksConnectionWhenEnabling = breaksConnectionWhenEnabling
		super.init()
		listener.delegate = self
		listener.resume()
	}

	var operationID: String? {
		state.withLock { $0.operationID }
	}

	var enabledOperationIDs: [String] {
		state.withLock { $0.enabledOperationIDs }
	}

	func listener(_: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
		newConnection.exportedInterface = NSXPCInterface(with: MaintenanceModeHelper.self)
		newConnection.exportedObject = self
		newConnection.resume()
		return true
	}

	func enableMaintenanceMode(operationID: String, movesVault _: Bool, reply: @escaping (NSError?) -> Void) {
		state.withLock {
			$0.operationID = operationID
			$0.enabledOperationIDs.append(operationID)
		}
		if breaksConnectionWhenEnabling {
			NSXPCConnection.current()?.invalidate()
		} else {
			reply(nil)
		}
	}

	func disableMaintenanceMode(operationID: String?, reply: @escaping (NSError?) -> Void) {
		state.withLock {
			if $0.operationID == operationID {
				$0.operationID = nil
			}
		}
		reply(nil)
	}

	func getMaintenanceState(reply: @escaping (Bool, String?, NSError?) -> Void) {
		reply(operationID != nil, operationID, nil)
	}
}
