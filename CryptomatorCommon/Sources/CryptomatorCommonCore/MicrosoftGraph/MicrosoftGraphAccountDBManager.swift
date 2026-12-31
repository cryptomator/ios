//
//  MicrosoftGraphAccountDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 10.03.25.
//  Copyright © 2025 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import Foundation
import GRDB

public struct MicrosoftGraphAccount: Codable, FetchableRecord, TableRecord, Equatable {
	public static let databaseTableName = "microsoftGraphAccounts"
	static let accountUIDKey = "accountUID"
	static let credentialIDKey = "credentialID"
	static let driveIDKey = "driveID"
	static let siteURLKey = "siteURL"
	static let typeKey = "type"

	public let accountUID: String
	public let credentialID: String
	public let driveID: String?
	public let siteURL: URL?
	public let type: MicrosoftGraphType

	public init(accountUID: String, credentialID: String, driveID: String? = nil, siteURL: URL? = nil, type: MicrosoftGraphType) {
		self.accountUID = accountUID
		self.credentialID = credentialID
		self.driveID = driveID
		self.siteURL = siteURL
		self.type = type
	}
}

extension MicrosoftGraphAccount: PersistableRecord {
	public func encode(to container: inout PersistenceContainer) {
		container[MicrosoftGraphAccount.accountUIDKey] = accountUID
		container[MicrosoftGraphAccount.credentialIDKey] = credentialID
		container[MicrosoftGraphAccount.driveIDKey] = driveID
		container[MicrosoftGraphAccount.siteURLKey] = siteURL
		container[MicrosoftGraphAccount.typeKey] = type
	}
}

public enum MicrosoftGraphAccountError: Error {
	case accountNotFoundError
}

public protocol MicrosoftGraphAccountManager {
	func getAccount(for accountUID: String) throws -> MicrosoftGraphAccount
	func getAccount(credentialID: String, driveID: String?, type: MicrosoftGraphType) throws -> MicrosoftGraphAccount
	/// - Returns: The other accounts with the same `credentialID`, or none if `accountUID` is no Microsoft account.
	func getAccountUIDs(sharingLoginWith accountUID: String) throws -> [String]
	func saveNewAccount(_ account: MicrosoftGraphAccount) throws
}

public final class MicrosoftGraphAccountDBManager: MicrosoftGraphAccountManager, Sendable {
	private let databaseDependency = Dependency(\.database)
	private var database: DatabaseWriter {
		databaseDependency.wrappedValue
	}

	public static let shared = MicrosoftGraphAccountDBManager()

	public func getAccount(for accountUID: String) throws -> MicrosoftGraphAccount {
		let account = try database.read { db in
			try MicrosoftGraphAccount.fetchOne(db, key: accountUID)
		}
		guard let account = account else {
			throw MicrosoftGraphAccountError.accountNotFoundError
		}
		return account
	}

	public func getAccount(credentialID: String, driveID: String?, type: MicrosoftGraphType) throws -> MicrosoftGraphAccount {
		let account = try database.read { db in
			return try MicrosoftGraphAccount
				.filter(Column(MicrosoftGraphAccount.credentialIDKey) == credentialID && Column(MicrosoftGraphAccount.driveIDKey) == driveID && Column(MicrosoftGraphAccount.typeKey) == type.databaseValue)
				.fetchOne(db)
		}
		guard let account = account else {
			throw MicrosoftGraphAccountError.accountNotFoundError
		}
		return account
	}

	public func getAccountUIDs(sharingLoginWith accountUID: String) throws -> [String] {
		return try database.read { db in
			guard let account = try MicrosoftGraphAccount.fetchOne(db, key: accountUID) else {
				return []
			}
			return try MicrosoftGraphAccount
				.filter(Column(MicrosoftGraphAccount.credentialIDKey) == account.credentialID && Column(MicrosoftGraphAccount.accountUIDKey) != accountUID)
				.select(Column(MicrosoftGraphAccount.accountUIDKey), as: String.self)
				.fetchAll(db)
		}
	}

	public func saveNewAccount(_ account: MicrosoftGraphAccount) throws {
		try database.write { db in
			try account.save(db)
		}
	}
}
