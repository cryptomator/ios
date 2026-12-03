//
//  DatabaseManager.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 07.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import Dependencies
import Foundation
import GRDB

class DatabaseManager {
	static var shared: DatabaseManager!

	@Dependency(\.database) private var database

	func getAllVaults() throws -> [VaultInfo] {
		try database.read { db in
			let request = VaultAccount.including(required: VaultAccount.delegateAccount).including(required: VaultAccount.vaultListPosition)
			return try VaultInfo.fetchAll(db, request)
		}
	}

	/**
	 Since SQLite does not allow deferred unique constraints, we temporarily disable the `NOT NULL` check, change all positions to `NULL` and then save the correct positions.
	 */
	func updateVaultListPositions(_ positions: [VaultListPosition]) throws {
		var tempPositions = positions
		for i in tempPositions.indices {
			tempPositions[i].position = nil
		}
		try database.write { db in
			try db.execute(sql: "PRAGMA ignore_check_constraints=YES")
			for position in tempPositions {
				try position.update(db)
			}
			try db.execute(sql: "PRAGMA ignore_check_constraints=NO")
			for position in positions {
				try position.update(db)
			}
		}
	}

	/**
	 Observes changes to the `vaultAccounts` table.

	 Note: additionally the delegate account's `cloudProviderType` is monitored, so that onChange is triggered also when an account moves to another WebDAV type.
	 */
	func observeVaultAccounts(onError: @escaping @MainActor (Error) -> Void, onChange: @escaping @MainActor ([VaultAccount]) -> Void) -> DatabaseCancellable {
		let request = VaultAccount.including(required: VaultAccount.delegateAccount)
		let observation = ValueObservation
			.tracking { db in try VaultAccountWithDelegateAccount.fetchAll(db, request) }
			.removeDuplicates()
			.map { annotatedVaultAccounts in annotatedVaultAccounts.map(\.vaultAccount) }
		return observation.start(in: database, scheduling: .immediate, onError: onError, onChange: onChange)
	}

	func observeVaultAccount(withVaultUID vaultUID: String, onError: @escaping @MainActor (Error) -> Void, onChange: @escaping @MainActor (VaultAccount?) -> Void) -> DatabaseCancellable {
		let observation = ValueObservation.tracking { db in
			try VaultAccount.fetchOne(db, key: vaultUID)
		}
		return observation.start(in: database, scheduling: .immediate, onError: onError, onChange: onChange)
	}

	func getAllAccounts(for cloudProviderType: CloudProviderType) throws -> [AccountInfo] {
		try database.read { db in
			let accountWithCloudProviderType = AccountListPosition.account.filter(Column("cloudProviderType") == cloudProviderType)
			let request = AccountListPosition.including(required: accountWithCloudProviderType).order(Column("position"))
			return try AccountInfo.fetchAll(db, request)
		}
	}

	/**
	 A local file system account counts only while a vault uses it, because its account rows are created per vault and stay when the vault is removed.
	 */
	func hasAccounts(for cloudProviderType: CloudProviderType) throws -> Bool {
		try database.read { db in
			switch cloudProviderType {
			case .localFileSystem:
				return try VaultAccount.joining(required: VaultAccount.delegateAccount.filter(Column("cloudProviderType") == cloudProviderType)).fetchCount(db) > 0
			default:
				return try CloudProviderAccount.filter(Column("cloudProviderType") == cloudProviderType).fetchCount(db) > 0
			}
		}
	}

	/**
	 Since SQLite does not allow deferred unique constraints, we temporarily disable the `NOT NULL` check, change all positions to `NULL` and then save the correct positions.
	 */
	func updateAccountListPositions(_ positions: [AccountListPosition]) throws {
		var tempPositions = positions
		for i in tempPositions.indices {
			tempPositions[i].position = nil
		}
		try database.write { db in
			try db.execute(sql: "PRAGMA ignore_check_constraints=YES")
			for position in tempPositions {
				try position.update(db)
			}
			try db.execute(sql: "PRAGMA ignore_check_constraints=NO")
			for position in positions {
				try position.update(db)
			}
		}
	}

	/**
	 Observes changes to the `cloudProviderAccounts` table.

	 At the beginning all entries of the `cloudProviderAccounts` table are returned immediately.
	 Note: additionally the table `s3DisplayNames` is monitored, so that onChange is triggered also in case of changes within this table.
	 */
	func observeCloudProviderAccounts(onError: @escaping @MainActor (Error) -> Void, onChange: @escaping @MainActor ([CloudProviderAccount]) -> Void) -> DatabaseCancellable {
		let request = CloudProviderAccount.including(optional: CloudProviderAccount.s3DisplayName)
		let observation = ValueObservation
			.tracking { db in try AccountWithDisplayName.fetchAll(db, request) }
			.removeDuplicates()
			.map { annotatedAccounts in annotatedAccounts.map(\.account) }
		return observation.start(in: database, scheduling: .immediate, onError: onError, onChange: onChange)
	}
}

extension VaultAccount {
	static let vaultListPosition = hasOne(VaultListPosition.self)
}

private nonisolated struct AccountWithDisplayName: Equatable, Decodable, FetchableRecord, Sendable {
	let account: CloudProviderAccount
	let s3DisplayName: S3DisplayName?
}

private nonisolated struct VaultAccountWithDelegateAccount: Equatable, Decodable, FetchableRecord, Sendable {
	let vaultAccount: VaultAccount
	let cloudProviderAccount: CloudProviderAccount
}
