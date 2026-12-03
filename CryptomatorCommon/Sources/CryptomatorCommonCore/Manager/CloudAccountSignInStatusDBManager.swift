//
//  CloudAccountSignInStatusDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Dependencies
import Foundation
import GRDB

/**
 Records which cloud accounts the cloud refused, so that the app can ask the user to sign in again.

 Marking and clearing never fail the operation that triggered them, thus they log their errors instead of throwing. A local file system account is never marked, because it has no sign-in.
 */
public protocol CloudAccountSignInStatusManager: Sendable {
	func markSignInRequired(forVaultUID vaultUID: String)
	func clearSignInRequired(forVaultUID vaultUID: String)
	func clearSignInRequired(forAccountUID accountUID: String)
	func isSignInRequired(forVaultUID vaultUID: String) -> Bool
	func isSignInRequired(forAccountUID accountUID: String) -> Bool
}

public final class CloudAccountSignInStatusDBManager: CloudAccountSignInStatusManager, Sendable {
	private static let needsSignIn = Column("needsSignIn")
	private let databaseDependency = Dependency(\.database)
	private var database: DatabaseWriter {
		databaseDependency.wrappedValue
	}

	public init() {}

	public func markSignInRequired(forVaultUID vaultUID: String) {
		do {
			try database.write { db in
				guard let accountUID = try Self.cloudAccountUID(forVaultUID: vaultUID, in: db) else {
					return
				}
				try Self.setSignInRequired(true, forAccountUID: accountUID, in: db)
			}
		} catch {
			DDLogError("Marking the account of vault \(vaultUID) as needing sign-in failed with error: \(error)")
		}
	}

	public func clearSignInRequired(forVaultUID vaultUID: String) {
		do {
			guard let accountUID = try database.read({ db in try Self.cloudAccountUID(forVaultUID: vaultUID, in: db) }) else {
				return
			}
			try clearSignInRequiredIfSet(forAccountUID: accountUID)
		} catch {
			DDLogError("Clearing the sign-in marker of the account of vault \(vaultUID) failed with error: \(error)")
		}
	}

	public func clearSignInRequired(forAccountUID accountUID: String) {
		do {
			try clearSignInRequiredIfSet(forAccountUID: accountUID)
		} catch {
			DDLogError("Clearing the sign-in marker of account \(accountUID) failed with error: \(error)")
		}
	}

	public func isSignInRequired(forVaultUID vaultUID: String) -> Bool {
		do {
			return try database.read { db in
				guard let accountUID = try Self.cloudAccountUID(forVaultUID: vaultUID, in: db) else {
					return false
				}
				return try Self.isSignInRequired(forAccountUID: accountUID, in: db)
			}
		} catch {
			DDLogError("Reading the sign-in marker of the account of vault \(vaultUID) failed with error: \(error)")
			return false
		}
	}

	public func isSignInRequired(forAccountUID accountUID: String) -> Bool {
		do {
			return try database.read { db in try Self.isSignInRequired(forAccountUID: accountUID, in: db) }
		} catch {
			DDLogError("Reading the sign-in marker of account \(accountUID) failed with error: \(error)")
			return false
		}
	}

	/// Reads first, so that clearing a healthy account costs no write transaction.
	private func clearSignInRequiredIfSet(forAccountUID accountUID: String) throws {
		guard try database.read({ db in try Self.isSignInRequired(forAccountUID: accountUID, in: db) }) else {
			return
		}
		try database.write { db in
			try Self.setSignInRequired(false, forAccountUID: accountUID, in: db)
		}
	}

	private static func cloudAccountUID(forVaultUID vaultUID: String, in db: Database) throws -> String? {
		guard let vaultAccount = try VaultAccount.fetchOne(db, key: vaultUID), let account = try CloudProviderAccount.fetchOne(db, key: vaultAccount.delegateAccountUID) else {
			return nil
		}
		if case .localFileSystem = account.cloudProviderType {
			return nil
		}
		return account.accountUID
	}

	private static func isSignInRequired(forAccountUID accountUID: String, in db: Database) throws -> Bool {
		return try Bool.fetchOne(db, CloudProviderAccount.filter(key: accountUID).select(needsSignIn)) ?? false
	}

	private static func setSignInRequired(_ signInRequired: Bool, forAccountUID accountUID: String, in db: Database) throws {
		_ = try CloudProviderAccount.filter(key: accountUID).updateAll(db, needsSignIn.set(to: signInRequired))
	}
}
