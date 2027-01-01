//
//  MaintenanceDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Foundation
import GRDB

/// What must not be left in the vault's database, so that an operation can enable the maintenance mode. A failed or paused upload never counts.
public enum MaintenanceRequirement: Sendable {
	/// For an unlocked vault. Doesn't notice an unfinished creation, which has no task record.
	case noOpenTask
	/// For a locked vault whose folder is about to move. Even if nothing runs in it anymore, the system can still finish an upload at the old path. Moving or deleting an item with a long name can upload that name, and creating a folder uploads its directory ID.
	case noWaitingChange
	/// For a locked vault whose folder stays where it is. The next unlock settles the moves and resumes or clears what the other records stand for.
	case none
}

public protocol MaintenanceManager: Sendable {
	/**
	 Enables the maintenance mode for the FileProviderAdapter.

	 Maintenance Mode prevents the creation of new `CloudTasks` so that vault-level operations (e.g. moving the entire vault) can be performed and consistency can be guaranteed.
	 The task records alone don't tell whether a task still runs, because they stay when the process ends. The caller has to make sure that nothing runs before it requires anything other than `noOpenTask`.

	 - Parameter operationID: Identifies the operation that needs the maintenance mode. Only the same ID disables it again.
	 - Parameter requirement: Checked in the write that enables the maintenance mode.
	 - Parameter locking: Runs in the same write, so that the maintenance mode stays disabled when it throws. It must not access the vault's database.
	 - Throws: `MaintenanceModeError.runningCloudTask` if the maintenance mode is already enabled or `noOpenTask` isn't met, and `MaintenanceModeError.waitingChanges` if `noWaitingChange` isn't met. A `DatabaseError` is thrown as `VaultDatabaseError`, and any other error of `locking` as it is.
	 */
	func enableMaintenanceMode(operationID: String, requiring requirement: MaintenanceRequirement, locking: () throws -> Void) throws

	/**
	 Disables the maintenance mode for the FileProviderAdapter, but only if it was enabled with the same ID.

	 `nil` matches only a maintenance mode without an ID, as earlier app versions enabled it.
	 */
	func disableMaintenanceMode(operationID: String?) throws

	/**
	 Runs `body` under the same conditions as `enableMaintenanceMode(operationID:requiring:locking:)` with `noOpenTask`. No task can start before `body` returns. The maintenance mode is never stored, so that nothing is left to disable when the process dies.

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

	public func enableMaintenanceMode(operationID: String, requiring requirement: MaintenanceRequirement, locking: () throws -> Void) throws {
		try updateMaintenanceMode {
			try database.write { db in
				let state = try TaskState(db, for: requirement)
				if let refusal = state.refusal {
					DDLogError("Refused to enable the maintenance mode with error: \(refusal), \(state.description)")
					throw refusal
				}
				try MaintenanceModeEntry(id: 1, flag: true, operationID: operationID).save(db)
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
					if let refusal = try TaskState(db, for: .noOpenTask).refusal {
						throw refusal
					}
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

	static func isMaintenanceModeEnabled(in db: Database) throws -> Bool {
		return try MaintenanceModeEntry.fetchOne(db)?.flag ?? false
	}

	private func updateMaintenanceMode(_ update: () throws -> Void) throws {
		try VaultDatabaseError.wrapDatabaseError(during: "Updating the maintenance mode", update)
	}
}

private struct TaskState {
	private let requirement: MaintenanceRequirement
	let isMaintenanceModeEnabled: Bool
	let uploads: Int
	let moves: Int
	let deletions: Int
	let listings: Int
	let downloads: Int
	/// Of folders, and of imported files that aren't registered for upload yet. Counted only if the requirement needs it, because that reads the metadata of every item. Otherwise `nil`.
	let creations: Int?

	init(_ db: Database, for requirement: MaintenanceRequirement) throws {
		self.requirement = requirement
		self.isMaintenanceModeEnabled = try MaintenanceDBManager.isMaintenanceModeEnabled(in: db)
		self.uploads = try UploadTaskRecord.filter(UploadTaskRecord.Columns.uploadErrorCode == nil).fetchCount(db)
		self.moves = try ReparentTaskRecord.fetchCount(db)
		self.deletions = try DeletionTaskRecord.fetchCount(db)
		self.listings = try ItemEnumerationTaskRecord.fetchCount(db)
		self.downloads = try DownloadTaskRecord.fetchCount(db)
		self.creations = requirement == .noWaitingChange ? try ItemMetadataDBManager.unfinishedPlaceholdersWithoutUploadTask().fetchCount(db) : nil
	}

	var refusal: MaintenanceModeError? {
		if isMaintenanceModeEnabled {
			return .runningCloudTask
		}
		switch requirement {
		case .noOpenTask:
			return uploads + moves + deletions + listings + downloads == 0 ? nil : .runningCloudTask
		case .noWaitingChange:
			return uploads + moves + deletions + (creations ?? 0) == 0 ? nil : .waitingChanges
		case .none:
			return nil
		}
	}

	var description: String {
		return "already enabled: \(isMaintenanceModeEnabled ? "yes" : "no"), open tasks: \(uploads) upload(s), \(moves) move(s), \(deletions) deletion(s), \(listings) listing(s), \(downloads) download(s)\(creations.map { ", \($0) creation(s)" } ?? "")"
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
