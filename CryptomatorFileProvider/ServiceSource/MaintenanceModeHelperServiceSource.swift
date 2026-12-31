//
//  MaintenanceModeHelperServiceSource.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 26.10.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import FileProvider
import Foundation
import GRDB
import os

/// @unchecked Sendable: nothing but `enablingOperationIDs` is mutated after init, and its lock guards it
public class MaintenanceModeHelperServiceSource: ServiceSource, MaintenanceModeHelper, @unchecked Sendable {
	typealias EnableMaintenanceModeAndLockVault = @Sendable (_ maintenanceManager: MaintenanceManager, _ operationID: String, _ movesVault: Bool, _ isAbandoned: () -> Bool) throws -> Void

	private let databaseHelper: DatabaseHelping
	private let providerIdentifier: String
	private let domain: NSFileProviderDomain
	private let moveLeftoverLockLookup: @Sendable (String) throws -> VaultMoveLeftoverLock?
	private let enableMaintenanceModeAndLockVault: EnableMaintenanceModeAndLockVault
	/// The operation that each open connection asked to enable the maintenance mode for.
	private let enablingOperationIDs = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: String]())

	public convenience init(databaseHelper: DatabaseHelping, providerIdentifier: String, domain: NSFileProviderDomain) {
		self.init(databaseHelper: databaseHelper, providerIdentifier: providerIdentifier, domain: domain, moveLeftoverLockLookup: { try FileProviderAdapterManager.shared.moveLeftoverLock(forVaultUID: $0) }, enableMaintenanceModeAndLockVault: Self.enableMaintenanceModeAndLockVault(with: domain.identifier, through: .shared))
	}

	init(databaseHelper: DatabaseHelping, providerIdentifier: String, domain: NSFileProviderDomain, moveLeftoverLockLookup: @escaping @Sendable (String) throws -> VaultMoveLeftoverLock?, enableMaintenanceModeAndLockVault: @escaping EnableMaintenanceModeAndLockVault) {
		self.databaseHelper = databaseHelper
		self.providerIdentifier = providerIdentifier
		self.domain = domain
		self.moveLeftoverLockLookup = moveLeftoverLockLookup
		self.enableMaintenanceModeAndLockVault = enableMaintenanceModeAndLockVault
		super.init(serviceName: .maintenanceModeHelper, exportedInterface: .init(with: MaintenanceModeHelper.self))
	}

	static func enableMaintenanceModeAndLockVault(with domainIdentifier: NSFileProviderDomainIdentifier, through adapterManager: FileProviderAdapterManager) -> EnableMaintenanceModeAndLockVault {
		return { maintenanceManager, operationID, movesVault, isAbandoned in
			try adapterManager.enableMaintenanceModeAndLockVault(with: domainIdentifier, maintenanceManager: maintenanceManager, operationID: operationID, movesVault: movesVault, isAbandoned: isAbandoned)
		}
	}

	// MARK: - MaintenanceModeHelper

	public func enableMaintenanceMode(operationID: String, movesVault: Bool, reply: @escaping (NSError?) -> Void) {
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		let connectionID = NSXPCConnection.current().map { ObjectIdentifier($0) }
		// Before the task starts, because the connection can go away before the task runs.
		if let connectionID {
			enablingOperationIDs.withLock { $0[connectionID] = operationID }
		}
		Task {
			do {
				try await enableMaintenanceMode(operationID: operationID, movesVault: movesVault, isAbandoned: {
					guard let connectionID else {
						return false
					}
					return self.enablingOperationIDs.withLock { $0[connectionID] != operationID }
				})
				reply(nil)
			} catch {
				DDLogError("Enabling the maintenance mode of vault \(self.domain.identifier.rawValue) failed with error: \(error)")
				reply(XPCErrorHelper.bridgeError(error))
			}
		}
	}

	func enableMaintenanceMode(operationID: String, movesVault: Bool, isAbandoned: @escaping @Sendable () -> Bool) async throws {
		let maintenanceManager = try getMaintenanceManager()
		if let moveLeftoverLock = try moveLeftoverLockLookup(domain.identifier.rawValue) {
			try await moveLeftoverLock.drainForMaintenance {
				try enableMaintenanceModeAndLockVault(maintenanceManager, operationID, movesVault, isAbandoned)
			}
		} else {
			try enableMaintenanceModeAndLockVault(maintenanceManager, operationID, movesVault, isAbandoned)
		}
		// `connectionDidInvalidate(_:)` may have run before the write and found nothing to disable.
		if isAbandoned() {
			disableAbandonedMaintenanceMode(operationID: operationID)
			throw CancellationError()
		}
	}

	public func disableMaintenanceMode(operationID: String?, reply: @escaping (NSError?) -> Void) {
		do {
			try getMaintenanceManager().disableMaintenanceMode(operationID: operationID)
		} catch {
			reply(XPCErrorHelper.bridgeError(error))
			return
		}
		reply(nil)
	}

	public func getMaintenanceState(reply: @escaping (Bool, String?, NSError?) -> Void) {
		do {
			let (isEnabled, operationID) = try getMaintenanceManager().maintenanceState()
			reply(isEnabled, operationID, nil)
		} catch {
			reply(false, nil, XPCErrorHelper.bridgeError(error))
		}
	}

	// MARK: - Abandoned Operations

	/// Disables what the connection enabled. After an operation that ended normally, the maintenance mode no longer has its ID, so nothing happens, even if another operation enabled it since.
	override func connectionDidInvalidate(_ connectionID: ObjectIdentifier) {
		guard let operationID = enablingOperationIDs.withLock({ $0.removeValue(forKey: connectionID) }) else {
			return
		}
		disableAbandonedMaintenanceMode(operationID: operationID)
	}

	/// Only logs a failure, because the app disables an abandoned maintenance mode the next time it is opened.
	private func disableAbandonedMaintenanceMode(operationID: String) {
		do {
			try getMaintenanceManager().disableMaintenanceMode(operationID: operationID)
		} catch {
			DDLogError("Disabling an abandoned maintenance mode failed with error: \(error)")
		}
	}

	private func getMaintenanceManager() throws -> MaintenanceManager {
		let databaseURL = databaseHelper.getDatabaseURL(for: domain)
		return try MaintenanceDBManager(database: databaseHelper.getMigratedDB(at: databaseURL, purposeIdentifier: providerIdentifier))
	}
}
