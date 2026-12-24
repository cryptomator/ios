//
//  MaintenanceDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation
import GRDB

public protocol MaintenanceManager: Sendable {
	/**
	 Enables the maintenance mode for the FileProviderAdapter.

	 Maintenance Mode prevents the creation of new `CloudTasks` so that vault-level operations (e.g. moving the entire vault) can be performed and consistency can be guaranteed.
	 Maintenance Mode is only successfully activated if there are no running / waiting `CloudTasks`, failed `CloudTasks` are ignored.

	 - Parameter operationID: Identifies the operation that needs the maintenance mode. Only the same ID disables it again.
	 - Parameter locking: Runs in the same write, so that the maintenance mode stays disabled when it throws. It must not access the vault's database.
	 - Throws: `MaintenanceModeError.runningCloudTask` if there is at least one running / pending `CloudTask` or the maintenance mode is already enabled. A `DatabaseError` is thrown as `VaultDatabaseError`, and any other error of `locking` as it is.
	 */
	func enableMaintenanceMode(operationID: String, locking: () throws -> Void) throws

	/**
	 Disables the maintenance mode for the FileProviderAdapter, but only if it was enabled with the same ID.

	 `nil` matches only a maintenance mode without an ID, as earlier app versions enabled it.
	 */
	func disableMaintenanceMode(operationID: String?) throws

	/**
	 Runs `body` under the same conditions as `enableMaintenanceMode(operationID:locking:)`, but never stores the maintenance mode, so that nothing is left to disable when the process dies.

	 `body` must not access the vault's database.
	 */
	func performWhileNoTaskRuns(_ body: () throws -> Void) throws

	func maintenanceState() throws -> (isEnabled: Bool, operationID: String?)
}

extension MaintenanceManager {
	func isMaintenanceModeEnabled() throws -> Bool {
		return try maintenanceState().isEnabled
	}
}

public final class MaintenanceDBManager: MaintenanceManager {
	private let database: DatabaseWriter

	public init(database: DatabaseWriter) {
		self.database = database
	}

	public func enableMaintenanceMode(operationID: String, locking: () throws -> Void) throws {
		try updateMaintenanceMode {
			try database.write { db in
				try enableMaintenanceMode(operationID: operationID, db)
				try locking()
			}
		}
	}

	public func disableMaintenanceMode(operationID: String?) throws {
		try updateMaintenanceMode {
			try database.write { db in
				guard let entry = try MaintenanceModeEntry.fetchOne(db), entry.flag, entry.operationID == operationID else {
					return
				}
				try MaintenanceModeEntry(id: 1, flag: false, operationID: nil).save(db)
			}
		}
	}

	public func performWhileNoTaskRuns(_ body: () throws -> Void) throws {
		try updateMaintenanceMode {
			try database.writeWithoutTransaction { db in
				try db.inTransaction(.immediate) {
					try enableMaintenanceMode(operationID: nil, db)
					try body()
					return .rollback
				}
			}
		}
	}

	public func maintenanceState() throws -> (isEnabled: Bool, operationID: String?) {
		return try VaultDatabaseError.wrapDatabaseError(during: "Reading the maintenance mode") {
			let entry = try database.read { db in
				try MaintenanceModeEntry.fetchOne(db)
			}
			return (entry?.flag ?? false, entry?.operationID)
		}
	}

	/// The trigger refuses this while a task runs, but it doesn't look at the existing entry.
	private func enableMaintenanceMode(operationID: String?, _ db: Database) throws {
		guard try MaintenanceModeEntry.fetchOne(db)?.flag != true else {
			throw MaintenanceModeError.runningCloudTask
		}
		try MaintenanceModeEntry(id: 1, flag: true, operationID: operationID).save(db)
	}

	private func updateMaintenanceMode(_ update: () throws -> Void) throws {
		try VaultDatabaseError.wrapDatabaseError(during: "Updating the maintenance mode") {
			do {
				try update()
			} catch let error as DatabaseError where error.message == "Running Task" {
				throw MaintenanceModeError.runningCloudTask
			}
		}
	}
}

private struct MaintenanceModeEntry: Decodable, FetchableRecord, TableRecord, PersistableRecord {
	static let databaseTableName = "maintenanceMode"
	let id: Int64
	let flag: Bool
	let operationID: String?

	enum Columns: String, ColumnExpression {
		case id, flag, operationID
	}

	func encode(to container: inout PersistenceContainer) throws {
		container[Columns.id] = id
		container[Columns.flag] = flag
		container[Columns.operationID] = operationID
	}
}
