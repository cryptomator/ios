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
 Records moves whose source may still hold leftovers that refer to a moved folder's directory, each with the receipt that its cleanup needs.

 While a vault has an entry, deleting a folder in it could erase a moved folder's content. An entry is keyed by the cloud account and the vault path, not by the vault, so that it survives removing and re-adding the vault.
 */
public protocol MoveLeftoverLockManager: Sendable {
	func addEntry(accountUID: String, vaultPath: CloudPath, receipt: Data) throws -> String
	func removeEntry(operationID: String, accountUID: String, vaultPath: CloudPath) throws
	func entries(accountUID: String, vaultPath: CloudPath) throws -> [String]
	func entriesWithReceipts(accountUID: String, vaultPath: CloudPath) throws -> [MoveLeftoverLockEntry]
	/// - Returns: The operation IDs that were inserted at `targetVaultPath`, i.e., without those it already had.
	func copyEntries(accountUID: String, from sourceVaultPath: CloudPath, to targetVaultPath: CloudPath) throws -> [String]
	func removeEntries(_ operationIDs: [String], accountUID: String, vaultPath: CloudPath) throws
	func removeAllEntries(accountUID: String, vaultPath: CloudPath) throws
}

/// The receipt stays encoded, so that one receipt that fails to decode doesn't fail reading the others.
public struct MoveLeftoverLockEntry: Equatable, Sendable {
	public let operationID: String
	public let receipt: Data

	public init(operationID: String, receipt: Data) {
		self.operationID = operationID
		self.receipt = receipt
	}
}

public final class MoveLeftoverLockDBManager: MoveLeftoverLockManager {
	private let databaseDependency = Dependency(\.database)
	private var database: DatabaseWriter {
		databaseDependency.wrappedValue
	}

	public init() {}

	public func addEntry(accountUID: String, vaultPath: CloudPath, receipt: Data) throws -> String {
		let operationID = UUID().uuidString
		try database.write { db in
			try db.execute(sql: "INSERT INTO moveLeftoverLocks (accountUID, vaultPath, operationID, receipt) VALUES (?, ?, ?, ?)", arguments: [accountUID, Self.normalizedVaultPathKey(vaultPath), operationID, receipt])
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

	public func entriesWithReceipts(accountUID: String, vaultPath: CloudPath) throws -> [MoveLeftoverLockEntry] {
		try database.read { db in
			try Row.fetchAll(db, sql: "SELECT operationID, receipt FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ?", arguments: [accountUID, Self.normalizedVaultPathKey(vaultPath)]).map { row in
				MoveLeftoverLockEntry(operationID: row["operationID"], receipt: row["receipt"])
			}
		}
	}

	public func copyEntries(accountUID: String, from sourceVaultPath: CloudPath, to targetVaultPath: CloudPath) throws -> [String] {
		try database.write { db in
			var insertedOperationIDs = [String]()
			for operationID in try Self.fetchOperationIDs(db, accountUID: accountUID, vaultPath: sourceVaultPath) {
				try db.execute(sql: "INSERT OR IGNORE INTO moveLeftoverLocks (accountUID, vaultPath, operationID, receipt) SELECT accountUID, ?, operationID, receipt FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ? AND operationID = ?", arguments: [Self.normalizedVaultPathKey(targetVaultPath), accountUID, Self.normalizedVaultPathKey(sourceVaultPath), operationID])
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
				try db.execute(sql: "DELETE FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ? AND operationID = ?", arguments: [accountUID, Self.normalizedVaultPathKey(vaultPath), operationID])
			}
		}
	}

	public func removeAllEntries(accountUID: String, vaultPath: CloudPath) throws {
		try database.write { db in
			try db.execute(sql: "DELETE FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ?", arguments: [accountUID, Self.normalizedVaultPathKey(vaultPath)])
		}
	}

	private static func fetchOperationIDs(_ db: Database, accountUID: String, vaultPath: CloudPath) throws -> [String] {
		try String.fetchAll(db, sql: "SELECT operationID FROM moveLeftoverLocks WHERE accountUID = ? AND vaultPath = ?", arguments: [accountUID, normalizedVaultPathKey(vaultPath)])
	}

	/// A vault path chosen in a folder listing can carry a trailing slash that the same vault's stored path lacks.
	public static func normalizedVaultPathKey(_ vaultPath: CloudPath) -> String {
		let path = vaultPath.path
		guard path.count > 1, path.hasSuffix("/") else {
			return path
		}
		return String(path.dropLast())
	}
}
