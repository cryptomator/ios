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
 Records which cloud accounts the cloud refused, so that the app can ask the user to sign in again, and which ones belong to a server that presented another key, so that the app can ask whether to trust it.

 Marking and clearing never fail the operation that triggered them, thus they log their errors instead of throwing. A local file system account is never marked, because it has no sign-in.
 */
public protocol CloudAccountSignInStatusManager: Sendable {
	func markSignInRequired(forVaultUID vaultUID: String)
	/// - Returns: Whether the marker is new.
	@discardableResult
	func markServerKeyChanged(forVaultUID vaultUID: String) -> Bool
	func markServerKeyChanged(forAccountUID accountUID: String)
	/// Both functions also clear the marker of a changed server key, because an account that works again needs neither.
	func clearSignInRequired(forVaultUID vaultUID: String)
	func clearSignInRequired(forAccountUID accountUID: String)
	func isSignInRequired(forVaultUID vaultUID: String) -> Bool
	func isSignInRequired(forAccountUID accountUID: String) -> Bool
	func isServerKeyChanged(forVaultUID vaultUID: String) -> Bool
	func isServerKeyChanged(forAccountUID accountUID: String) -> Bool
}

public final class CloudAccountSignInStatusDBManager: CloudAccountSignInStatusManager, Sendable {
	private static let needsSignIn = Column("needsSignIn")
	private static let serverKeyChanged = Column("serverKeyChanged")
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
				_ = try CloudProviderAccount.filter(key: accountUID).updateAll(db, Self.needsSignIn.set(to: true))
			}
		} catch {
			DDLogError("Marking the account of vault \(vaultUID) as needing sign-in failed with error: \(error)")
		}
	}

	@discardableResult
	public func markServerKeyChanged(forVaultUID vaultUID: String) -> Bool {
		do {
			return try database.write { db in
				guard let accountUID = try Self.cloudAccountUID(forVaultUID: vaultUID, in: db) else {
					return false
				}
				return try Self.markServerKeyChanged(forAccountUID: accountUID, in: db)
			}
		} catch {
			DDLogError("Marking the server key of the account of vault \(vaultUID) as changed failed with error: \(error)")
			return false
		}
	}

	public func markServerKeyChanged(forAccountUID accountUID: String) {
		do {
			_ = try database.write { db in try Self.markServerKeyChanged(forAccountUID: accountUID, in: db) }
		} catch {
			DDLogError("Marking the server key of account \(accountUID) as changed failed with error: \(error)")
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
		return isMarked(Self.needsSignIn, forVaultUID: vaultUID)
	}

	public func isSignInRequired(forAccountUID accountUID: String) -> Bool {
		return isMarked(Self.needsSignIn, forAccountUID: accountUID)
	}

	public func isServerKeyChanged(forVaultUID vaultUID: String) -> Bool {
		return isMarked(Self.serverKeyChanged, forVaultUID: vaultUID)
	}

	public func isServerKeyChanged(forAccountUID accountUID: String) -> Bool {
		return isMarked(Self.serverKeyChanged, forAccountUID: accountUID)
	}

	private func isMarked(_ marker: Column, forVaultUID vaultUID: String) -> Bool {
		do {
			return try database.read { db in
				guard let accountUID = try Self.cloudAccountUID(forVaultUID: vaultUID, in: db) else {
					return false
				}
				return try Self.isMarked(marker, forAccountUID: accountUID, in: db)
			}
		} catch {
			DDLogError("Reading a sign-in marker of the account of vault \(vaultUID) failed with error: \(error)")
			return false
		}
	}

	private func isMarked(_ marker: Column, forAccountUID accountUID: String) -> Bool {
		do {
			return try database.read { db in try Self.isMarked(marker, forAccountUID: accountUID, in: db) }
		} catch {
			DDLogError("Reading a sign-in marker of account \(accountUID) failed with error: \(error)")
			return false
		}
	}

	/// Reads first, so that clearing a healthy account costs no write transaction.
	private func clearSignInRequiredIfSet(forAccountUID accountUID: String) throws {
		let isMarked = try database.read { db in
			try Self.isMarked(Self.needsSignIn, forAccountUID: accountUID, in: db) || Self.isMarked(Self.serverKeyChanged, forAccountUID: accountUID, in: db)
		}
		guard isMarked else {
			return
		}
		_ = try database.write { db in
			try CloudProviderAccount.filter(key: accountUID).updateAll(db, Self.needsSignIn.set(to: false), Self.serverKeyChanged.set(to: false))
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

	private static func isMarked(_ marker: Column, forAccountUID accountUID: String, in db: Database) throws -> Bool {
		return try Bool.fetchOne(db, CloudProviderAccount.filter(key: accountUID).select(marker)) ?? false
	}

	/// - Returns: Whether the marker is new.
	private static func markServerKeyChanged(forAccountUID accountUID: String, in db: Database) throws -> Bool {
		return try CloudProviderAccount.filter(key: accountUID).filter(serverKeyChanged == false).updateAll(db, serverKeyChanged.set(to: true)) > 0
	}
}
