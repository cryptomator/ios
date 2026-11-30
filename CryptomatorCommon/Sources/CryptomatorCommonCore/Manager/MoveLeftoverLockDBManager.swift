//
//  MoveLeftoverLockDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import Foundation
import GRDB

/**
 Records moves whose source may still hold leftovers that refer to a moved folder's directory.

 While a vault has an entry, deleting a folder in it could erase a moved folder's content. An entry is keyed by the cloud account and the vault path, not by the vault, so that it survives removing and re-adding the vault.
 */
public protocol MoveLeftoverLockManager: Sendable {
	func addEntry(accountUID: String, vaultPath: CloudPath) throws -> String
	func removeEntry(operationID: String, accountUID: String, vaultPath: CloudPath) throws
	func entries(accountUID: String, vaultPath: CloudPath) throws -> [String]
	/// - Returns: The operation IDs that were inserted at `targetVaultPath`, i.e., without those it already had.
	func copyEntries(accountUID: String, from sourceVaultPath: CloudPath, to targetVaultPath: CloudPath) throws -> [String]
	func removeEntries(_ operationIDs: [String], accountUID: String, vaultPath: CloudPath) throws
	func removeAllEntries(accountUID: String, vaultPath: CloudPath) throws
}

public final class MoveLeftoverLockDBManager: MoveLeftoverLockManager {
	private let databaseDependency = Dependency(\.database)
	private var database: DatabaseWriter {
		databaseDependency.wrappedValue
	}

	public init() {}

	public func addEntry(accountUID: String, vaultPath: CloudPath) throws -> String {
		let operationID = UUID().uuidString
		try database.write { db in
			try db.execute(sql: "INSERT INTO moveLeftoverLocks (accountUID, vaultPath, operationID) VALUES (?, ?, ?)", arguments: [accountUID, Self.key(for: vaultPath), operationID])
		}
		return operationID
	}

	public func removeEntry(operationID: String, accountUID: String, vaultPath: CloudPath) throws {
		try removeEntries([operationID], accountUID: accountUID, vaultPath: vaultPath)
	}

	public func entries(accountUID: String, vaultPath: CloudPath) throws -> [String] {
		try database.read { db in
			try Self.fetchOperationIDs(db, accountUID: accountUID, vaultPath: vaultPath)
		}
	}

	public func copyEntries(accountUID: String, from sourceVaultPath: CloudPath, to targetVaultPath: CloudPath) throws -> [String] {
		try database.write { db in
			var insertedOperationIDs = [String]()
			for operationID in try Self.fetchOperationIDs(db, accountUID: accountUID, vaultPath: sourceVaultPath) {
				try db.execute(sql: "INSERT OR IGNORE INTO moveLeftoverLocks (accountUID, vaultPath, operationID) VALUES (?, ?, ?)", arguments: [accountUID, Self.key(for: targetVaultPath), operationID])
				if db.changesCount > 0 {
					insertedOperationIDs.append(operationID)
				}
			}
			return insertedOperationIDs
		}
	}

	public func removeEntries(_ operationIDs: [String], accountUID: String, vaultPath: CloudPath) throws {
		try database.write { db in
			for operationID in operationIDs {
				try db.execute(sql: "DELETE FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ? AND operationID = ?", arguments: [accountUID, Self.key(for: vaultPath), operationID])
			}
		}
	}

	public func removeAllEntries(accountUID: String, vaultPath: CloudPath) throws {
		try database.write { db in
			try db.execute(sql: "DELETE FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ?", arguments: [accountUID, Self.key(for: vaultPath)])
		}
	}

	private static func fetchOperationIDs(_ db: Database, accountUID: String, vaultPath: CloudPath) throws -> [String] {
		try String.fetchAll(db, sql: "SELECT operationID FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ?", arguments: [accountUID, key(for: vaultPath)])
	}

	/// A vault path chosen in a folder listing can carry a trailing slash that the same vault's stored path lacks.
	private static func key(for vaultPath: CloudPath) -> String {
		let path = vaultPath.path
		guard path.count > 1, path.hasSuffix("/") else {
			return path
		}
		return String(path.dropLast())
	}
}
