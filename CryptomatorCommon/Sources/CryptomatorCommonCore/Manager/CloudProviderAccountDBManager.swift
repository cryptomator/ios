//
//  CloudProviderAccountDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 20.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import Dependencies
import Foundation
import GRDB

public struct CloudProviderAccount: Decodable, FetchableRecord, TableRecord, Equatable, Sendable {
	public static let databaseTableName = "cloudProviderAccounts"
	static let accountUIDKey = "accountUID"
	static let cloudProviderTypeKey = "cloudProviderType"
	public let accountUID: String
	public let cloudProviderType: CloudProviderType

	public init(accountUID: String, cloudProviderType: CloudProviderType) {
		self.accountUID = accountUID
		self.cloudProviderType = cloudProviderType
	}
}

extension CloudProviderAccount: PersistableRecord {
	public func encode(to container: inout PersistenceContainer) throws {
		container[CloudProviderAccount.accountUIDKey] = accountUID
		container[CloudProviderAccount.cloudProviderTypeKey] = cloudProviderType
	}
}

public enum CloudProviderAccountError: Error {
	case accountNotFoundError
	case credentialMissing
	case loginHoldsOtherVaults
	case vaultsUnreadable
}

public protocol CloudProviderAccountManager {
	func getAccount(for accountUID: String) throws -> CloudProviderAccount
	/// Reads the UIDs without decoding `cloudProviderType`, so a row written by a newer build with an unknown type is included.
	func getAllAccountUIDs() throws -> [String]
	func getAllAccountUIDs(for type: CloudProviderType) throws -> [String]
	func saveNewAccount(_ account: CloudProviderAccount) throws
	/// Keeps the account UID, so the account's vaults stay attached. The account moves to the end of the new type's account list.
	func moveAccount(with accountUID: String, to type: CloudProviderType) throws
	func removeAccount(with accountUID: String) throws
}

public final class CloudProviderAccountDBManager: CloudProviderAccountManager, Sendable {
	private let databaseDependency = Dependency(\.database)
	private var database: DatabaseWriter {
		databaseDependency.wrappedValue
	}

	public static let shared = CloudProviderAccountDBManager()

	public func getAccount(for accountUID: String) throws -> CloudProviderAccount {
		let account = try database.read { db in
			return try CloudProviderAccount.fetchOne(db, key: accountUID)
		}
		guard let account = account else {
			throw CloudProviderAccountError.accountNotFoundError
		}
		return account
	}

	public func getAllAccountUIDs() throws -> [String] {
		try database.read { db in
			try String.fetchAll(db, sql: "SELECT accountUID FROM cloudProviderAccounts")
		}
	}

	public func getAllAccountUIDs(for type: CloudProviderType) throws -> [String] {
		let accounts: [CloudProviderAccount] = try database.read { db in
			return try CloudProviderAccount
				.filter(Column("cloudProviderType") == type)
				.fetchAll(db)
		}
		return accounts.map { $0.accountUID }
	}

	public func saveNewAccount(_ account: CloudProviderAccount) throws {
		try database.write { db in
			try account.save(db)
		}
	}

	public func moveAccount(with accountUID: String, to type: CloudProviderType) throws {
		try database.write { db in
			try db.execute(sql: "UPDATE cloudProviderAccounts SET cloudProviderType = ? WHERE accountUID = ?", arguments: [type, accountUID])
			guard db.changesCount == 1 else {
				throw CloudProviderAccountError.accountNotFoundError
			}
			try db.execute(sql: """
			UPDATE accountListPosition
			SET cloudProviderType = :type, position = (SELECT COALESCE(MAX(position), -1) + 1 FROM accountListPosition WHERE cloudProviderType = :type)
			WHERE accountUID = :accountUID
			""", arguments: ["type": type, "accountUID": accountUID])
		}
	}

	public func removeAccount(with accountUID: String) throws {
		try database.write { db in
			guard try CloudProviderAccount.deleteOne(db, key: accountUID) else {
				throw CloudProviderAccountError.accountNotFoundError
			}
		}
	}
}
