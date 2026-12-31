//
//  MaintenanceModeHelper.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 26.10.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Foundation

@objc public protocol MaintenanceModeHelper {
	/// Enables the maintenance mode for the operation and locks the vault. The service disables it again when the calling connection goes away.
	///
	/// - Parameter movesVault: Whether the operation moves or renames the vault folder in the cloud. In a locked vault, an unfinished upload, move, deletion or creation then refuses it, because the system may still finish an upload at the old path.
	func enableMaintenanceMode(operationID: String, movesVault: Bool, reply: @escaping (NSError?) -> Void)
	/// Does nothing unless the maintenance mode was enabled with the same ID. `nil` stands for one that an earlier app version enabled without an ID.
	func disableMaintenanceMode(operationID: String?, reply: @escaping (NSError?) -> Void)
	func getMaintenanceState(reply: @escaping (_ isEnabled: Bool, _ operationID: String?, _ error: NSError?) -> Void)
}

public extension NSFileProviderServiceName {
	static let maintenanceModeHelper = NSFileProviderServiceName("org.cryptomator.ios.maintenance-mode-helper")
}

public enum MaintenanceModeError: Error {
	case runningCloudTask
	case operationRunning
	case waitingChanges
}
