//
//  MaintenanceManagerMock.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 12.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Foundation
@testable import CryptomatorFileProvider

/// @unchecked Sendable: test double, never touched concurrently
final class MaintenanceManagerMock: MaintenanceManager, @unchecked Sendable {
	// MARK: - enableMaintenanceMode

	var enableMaintenanceModeThrowableError: Error?
	var enableMaintenanceModeReceivedOperationIDs = [String]()
	var enableMaintenanceModeClosure: ((String, MaintenanceRequirement, () throws -> Void) throws -> Void)?

	func enableMaintenanceMode(operationID: String, requiring requirement: MaintenanceRequirement, locking: () throws -> Void) throws {
		if let error = enableMaintenanceModeThrowableError {
			throw error
		}
		enableMaintenanceModeReceivedOperationIDs.append(operationID)
		if let closure = enableMaintenanceModeClosure {
			try closure(operationID, requirement, locking)
		} else {
			try locking()
		}
	}

	// MARK: - disableMaintenanceMode

	var disableMaintenanceModeThrowableError: Error?
	var disableMaintenanceModeReceivedOperationIDs = [String?]()

	func disableMaintenanceMode(operationID: String?) throws {
		if let error = disableMaintenanceModeThrowableError {
			throw error
		}
		disableMaintenanceModeReceivedOperationIDs.append(operationID)
	}

	// MARK: - performWhileNoTaskRuns

	var performWhileNoTaskRunsThrowableError: Error?
	var performWhileNoTaskRunsCallsCount = 0

	func performWhileNoTaskRuns(_ body: () throws -> Void) throws {
		if let error = performWhileNoTaskRunsThrowableError {
			throw error
		}
		performWhileNoTaskRunsCallsCount += 1
		try body()
	}

	// MARK: - maintenanceState

	var maintenanceStateThrowableError: Error?
	var maintenanceStateReturnValue: (isEnabled: Bool, operationID: String?) = (false, nil)

	func maintenanceState() throws -> (isEnabled: Bool, operationID: String?) {
		if let error = maintenanceStateThrowableError {
			throw error
		}
		return maintenanceStateReturnValue
	}
}

extension MaintenanceManager {
	/// For tests that only need the vault to be in maintenance.
	func enableMaintenanceMode() throws {
		try enableMaintenanceMode(operationID: "Test", requiring: .noOpenTask) {}
	}
}
