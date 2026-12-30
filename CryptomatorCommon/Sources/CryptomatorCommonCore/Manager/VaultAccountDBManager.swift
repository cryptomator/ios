//
//  VaultAccountDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 30.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Dependencies
import Foundation
import GRDB

public struct VaultAccount: Decodable, FetchableRecord, TableRecord, Equatable, Sendable {
	public static let databaseTableName = "vaultAccounts"
	static let vaultUIDKey = "vaultUID"
	static let delegateAccountUIDKey = "delegateAccountUID"
	static let vaultPathKey = "vaultPath"
	static let lastUpToDateCheckKey = "lastUpToDateCheck"
	static let vaultNameKey = "vaultName"

	public let vaultUID: String
	public let delegateAccountUID: String
	public let vaultPath: CloudPath
	public let vaultName: String

	public static let delegateAccount = belongsTo(CloudProviderAccount.self)

	public init(vaultUID: String, delegateAccountUID: String, vaultPath: CloudPath, vaultName: String) {
		self.vaultUID = vaultUID
		self.delegateAccountUID = delegateAccountUID
		self.vaultPath = vaultPath
		self.vaultName = vaultName
	}
}

extension VaultAccount: PersistableRecord {
	public func encode(to container: inout PersistenceContainer) throws {
		container[VaultAccount.vaultUIDKey] = vaultUID
		container[VaultAccount.delegateAccountUIDKey] = delegateAccountUID
		container[VaultAccount.vaultPathKey] = vaultPath
		container[VaultAccount.vaultNameKey] = vaultName
	}
}

public protocol VaultAccountManager {
	func saveNewAccount(_ account: VaultAccount) throws
	func removeAccount(with vaultUID: String) throws
	func removeAccounts(with vaultUIDs: [String]) throws
	func getAccount(with vaultUID: String) throws -> VaultAccount
	func getAllAccounts() throws -> [VaultAccount]
	func updateAccount(_ account: VaultAccount) throws
}

public extension VaultAccountManager {
	func getVaultUIDs(forAccountUID accountUID: String) throws -> [String] {
		return try getAllAccounts().filter { $0.delegateAccountUID == accountUID }.map(\.vaultUID)
	}

	/// A File Provider domain can keep the previous name of a renamed vault.
	func currentVaultName(forVaultUID vaultUID: String, domainName: String) -> String {
		do {
			return try getAccount(with: vaultUID).vaultName
		} catch {
			DDLogError("Getting the name of vault \(vaultUID) failed with error: \(error)")
			return domainName
		}
	}
}

public enum VaultAccountManagerError: Error {
	case vaultAccountAlreadyExists
}

public final class VaultAccountDBManager: VaultAccountManager, Sendable {
	public static let shared = VaultAccountDBManager()
	private let databaseDependency = Dependency(\.database)
	private var database: DatabaseWriter {
		databaseDependency.wrappedValue
	}

	public func saveNewAccount(_ account: VaultAccount) throws {
		do {
			try database.write { db in
				try account.save(db)
			}
		} catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY {
			throw CloudProviderAccountError.accountNotFoundError
		} catch let error as DatabaseError where error.resultCode == .SQLITE_CONSTRAINT {
			throw VaultAccountManagerError.vaultAccountAlreadyExists
		}
	}

	public func removeAccount(with vaultUID: String) throws {
		try database.write { db in
			guard try VaultAccount.deleteOne(db, key: vaultUID) else {
				throw CloudProviderAccountError.accountNotFoundError
			}
		}
	}

	public func removeAccounts(with vaultUIDs: [String]) throws {
		guard !vaultUIDs.isEmpty else {
			return
		}
		let deletedCount = try database.write { db in
			try VaultAccount.deleteAll(db, keys: vaultUIDs)
		}
		if deletedCount != vaultUIDs.count {
			DDLogError("Expected to delete \(vaultUIDs.count) vault accounts, but only deleted \(deletedCount)")
		}
	}

	public func getAccount(with vaultUID: String) throws -> VaultAccount {
		let fetchedAccount = try database.read { db in
			return try VaultAccount.fetchOne(db, key: vaultUID)
		}
		guard let account = fetchedAccount else {
			DDLogError("No vault account for vault \(vaultUID)")
			throw CloudProviderAccountError.accountNotFoundError
		}
		return account
	}

	public func getAllAccounts() throws -> [VaultAccount] {
		try database.read { db in
			try VaultAccount.fetchAll(db)
		}
	}

	public func updateAccount(_ account: VaultAccount) throws {
		try database.write { db in
			try account.update(db)
		}
	}
}
