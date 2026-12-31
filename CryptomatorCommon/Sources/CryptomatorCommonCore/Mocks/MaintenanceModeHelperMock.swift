//
//  MaintenanceModeHelperMock.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 26.10.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import Foundation

/// Keeps a maintenance state and answers as the service does, unless a closure replaces the answer.
final class MaintenanceModeHelperMock: MaintenanceModeHelper {
	var isMaintenanceModeEnabled = false
	var operationID: String?

	// MARK: - enableMaintenanceMode

	var enableMaintenanceModeReceivedOperationIDs = [String]()
	var enableMaintenanceModeReceivedMovesVault = [Bool]()
	var enableMaintenanceModeCalled: Bool {
		!enableMaintenanceModeReceivedOperationIDs.isEmpty
	}

	var enableMaintenanceModeClosure: ((String, @escaping (NSError?) -> Void) -> Void)?

	func enableMaintenanceMode(operationID: String, movesVault: Bool, reply: @escaping (NSError?) -> Void) {
		enableMaintenanceModeReceivedOperationIDs.append(operationID)
		enableMaintenanceModeReceivedMovesVault.append(movesVault)
		if let enableMaintenanceModeClosure {
			enableMaintenanceModeClosure(operationID, reply)
			return
		}
		guard !isMaintenanceModeEnabled else {
			reply(MaintenanceModeError.runningCloudTask as NSError)
			return
		}
		isMaintenanceModeEnabled = true
		self.operationID = operationID
		reply(nil)
	}

	// MARK: - disableMaintenanceMode

	var disableMaintenanceModeReceivedOperationIDs = [String?]()
	var disableMaintenanceModeCalled: Bool {
		!disableMaintenanceModeReceivedOperationIDs.isEmpty
	}

	var disableMaintenanceModeClosure: ((String?, @escaping (NSError?) -> Void) -> Void)?

	func disableMaintenanceMode(operationID: String?, reply: @escaping (NSError?) -> Void) {
		disableMaintenanceModeReceivedOperationIDs.append(operationID)
		if let disableMaintenanceModeClosure {
			disableMaintenanceModeClosure(operationID, reply)
			return
		}
		disableIfMatching(operationID)
		reply(nil)
	}

	func disableIfMatching(_ operationID: String?) {
		if self.operationID == operationID {
			isMaintenanceModeEnabled = false
			self.operationID = nil
		}
	}

	// MARK: - getMaintenanceState

	var getMaintenanceStateClosure: ((@escaping (Bool, String?, NSError?) -> Void) -> Void)?

	func getMaintenanceState(reply: @escaping (Bool, String?, NSError?) -> Void) {
		if let getMaintenanceStateClosure {
			getMaintenanceStateClosure(reply)
			return
		}
		reply(isMaintenanceModeEnabled, operationID, nil)
	}
}

#endif
