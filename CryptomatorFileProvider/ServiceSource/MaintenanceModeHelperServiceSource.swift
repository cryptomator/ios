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

/// @unchecked Sendable: nothing is mutated after init
public class MaintenanceModeHelperServiceSource: ServiceSource, MaintenanceModeHelper, @unchecked Sendable {
	private let databaseHelper: DatabaseHelping
	private let providerIdentifier: String
	private let domain: NSFileProviderDomain
	private let moveLeftoverLockLookup: @Sendable (String) throws -> VaultMoveLeftoverLock?

	public convenience init(databaseHelper: DatabaseHelping, providerIdentifier: String, domain: NSFileProviderDomain) {
		self.init(databaseHelper: databaseHelper, providerIdentifier: providerIdentifier, domain: domain, moveLeftoverLockLookup: { try FileProviderAdapterManager.shared.moveLeftoverLock(forVaultUID: $0) })
	}

	init(databaseHelper: DatabaseHelping, providerIdentifier: String, domain: NSFileProviderDomain, moveLeftoverLockLookup: @escaping @Sendable (String) throws -> VaultMoveLeftoverLock?) {
		self.databaseHelper = databaseHelper
		self.providerIdentifier = providerIdentifier
		self.domain = domain
		self.moveLeftoverLockLookup = moveLeftoverLockLookup
		super.init(serviceName: .maintenanceModeHelper, exportedInterface: .init(with: MaintenanceModeHelper.self))
	}

	// MARK: - MaintenanceModeHelper

	public func enableMaintenanceMode(reply: @escaping (NSError?) -> Void) {
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		Task {
			do {
				try await enableMaintenanceMode()
				reply(nil)
			} catch {
				reply(XPCErrorHelper.bridgeError(error))
			}
		}
	}

	func enableMaintenanceMode() async throws {
		let database: DatabaseWriter
		do {
			database = try getDatabaseWriter()
		} catch {
			DDLogError("Get database failed for enableMaintenanceMode with error: \(error)")
			throw error
		}
		let maintenanceManager = MaintenanceDBManager(database: database)
		guard let moveLeftoverLock = try moveLeftoverLockLookup(domain.identifier.rawValue) else {
			try maintenanceManager.enableMaintenanceMode()
			return
		}
		try await moveLeftoverLock.drainForMaintenance {
			try maintenanceManager.enableMaintenanceMode()
		}
	}

	public func disableMaintenanceMode(reply: @escaping (NSError?) -> Void) {
		let database: DatabaseWriter
		do {
			database = try getDatabaseWriter()
		} catch {
			DDLogError("Get database failed for disableMaintenanceMode with error: \(error)")
			reply(XPCErrorHelper.bridgeError(error))
			return
		}
		let maintenanceManager = MaintenanceDBManager(database: database)
		do {
			try maintenanceManager.disableMaintenanceMode()
		} catch {
			reply(XPCErrorHelper.bridgeError(error))
			return
		}
		reply(nil)
	}

	private func getDatabaseWriter() throws -> DatabaseWriter {
		let databaseURL = databaseHelper.getDatabaseURL(for: domain)
		return try databaseHelper.getMigratedDB(at: databaseURL, purposeIdentifier: providerIdentifier)
	}
}
