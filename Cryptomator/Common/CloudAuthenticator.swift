//
//  CloudAuthenticator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 21.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccess
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import UIKit

class CloudAuthenticator {
	let accountManager: CloudProviderAccountManager
	private let vaultManager: VaultManager
	private let vaultAccountManager: VaultAccountManager
	private let microsoftGraphAccountManager: MicrosoftGraphAccountManager
	private let deauthenticateStoredLogin: (CloudProviderAccount) async throws -> Void
	private let hasStoredLogin: (CloudProviderAccount) throws -> Bool
	private let deauthenticateMicrosoftGraphLogin: @MainActor (_ credentialID: String) throws -> Void
	private let cloudProviderUpdating: CloudProviderUpdating

	init(accountManager: CloudProviderAccountManager,
	     vaultManager: VaultManager = VaultDBManager.shared,
	     vaultAccountManager: VaultAccountManager = VaultAccountDBManager.shared,
	     microsoftGraphAccountManager: MicrosoftGraphAccountManager = MicrosoftGraphAccountDBManager.shared,
	     deauthenticateStoredLogin: @escaping (CloudProviderAccount) async throws -> Void = { try await OAuthLogins.deauthenticate(for: $0.cloudProviderType, accountUID: $0.accountUID) },
	     hasStoredLogin: @escaping (CloudProviderAccount) throws -> Bool = { try OAuthLogins.hasStoredLogin(for: $0.cloudProviderType, accountUID: $0.accountUID) },
	     deauthenticateMicrosoftGraphLogin: @escaping @MainActor (_ credentialID: String) throws -> Void = { try MicrosoftGraphLogins.deauthenticate(credentialID: $0, setup: CloudAccessSetups.microsoftGraph()) },
	     cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared) {
		self.accountManager = accountManager
		self.vaultManager = vaultManager
		self.vaultAccountManager = vaultAccountManager
		self.microsoftGraphAccountManager = microsoftGraphAccountManager
		self.deauthenticateStoredLogin = deauthenticateStoredLogin
		self.hasStoredLogin = hasStoredLogin
		self.deauthenticateMicrosoftGraphLogin = deauthenticateMicrosoftGraphLogin
		self.cloudProviderUpdating = cloudProviderUpdating
	}

	func authenticate(_ cloudProviderType: CloudProviderType, from viewController: UIViewController) async throws -> CloudProviderAccount {
		switch cloudProviderType {
		case .box:
			return try await restoreAccess(to: authenticateBox(from: viewController))
		case .dropbox:
			return try await restoreAccess(to: authenticateDropbox(from: viewController))
		case .googleDrive:
			return try await restoreAccess(to: authenticateGoogleDrive(from: viewController))
		case .localFileSystem:
			throw CloudAuthenticatorError.functionNotYetSupported
		case .microsoftGraph(type: .oneDrive):
			return try await restoreAccess(to: authenticateOneDrive(from: viewController))
		case .microsoftGraph(type: .sharePoint):
			return try await restoreAccess(to: authenticateSharePoint(from: viewController))
		case .pCloud:
			return try await restoreAccess(to: authenticatePCloud(from: viewController))
		case let .s3(type):
			return try await authenticateS3(type: type, from: viewController)
		case let .webDAV(type):
			return try await authenticateWebDAV(type: type, from: viewController)
		}
	}

	/// A new sign-in replaces the stored login of an account that may already be in use, so its vaults have to pick it up. The S3 and WebDAV sign-in forms do this themselves.
	private func restoreAccess(to account: CloudProviderAccount) -> CloudProviderAccount {
		cloudProviderUpdating.providerShouldUpdate(with: account.accountUID)
		return account
	}

	func authenticateDropbox(from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await DropboxAuthenticator.authenticate(from: viewController, setup: CloudAccessSetups.dropbox)
		let account = CloudProviderAccount(accountUID: credential.userID, cloudProviderType: .dropbox)
		try accountManager.saveNewAccount(account)
		return account
	}

	func authenticateGoogleDrive(from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await GoogleDriveAuthenticator.authenticate(from: viewController, setup: CloudAccessSetups.googleDrive)
		let account = CloudProviderAccount(accountUID: credential.userID, cloudProviderType: .googleDrive)
		try accountManager.saveNewAccount(account)
		return account
	}

	func authenticateOneDrive(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try await OneDriveAuthenticator.authenticate(from: viewController, cloudProviderAccountManager: accountManager, microsoftGraphAccountManager: microsoftGraphAccountManager)
	}

	func authenticateSharePoint(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try await SharePointAuthenticator.authenticate(from: viewController, cloudProviderAccountManager: accountManager, microsoftGraphAccountManager: microsoftGraphAccountManager)
	}

	func authenticatePCloud(from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await PCloudAuthenticator.authenticate(from: viewController, setup: CloudAccessSetups.pCloud)
		let account = CloudProviderAccount(accountUID: credential.userID, cloudProviderType: .pCloud)
		try accountManager.saveNewAccount(account)
		return account
	}

	func authenticateBox(from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await BoxAuthenticator.authenticate(from: viewController, setup: CloudAccessSetups.box)
		let account = CloudProviderAccount(accountUID: credential.userID, cloudProviderType: .box)
		try accountManager.saveNewAccount(account)
		return account
	}

	func authenticateWebDAV(type: WebDAVType, from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await WebDAVAuthenticator.authenticate(type: type, from: viewController)
		return try saveWebDAVAccount(for: credential, type: type)
	}

	/**
	 A login with the URL and username of a stored credential reuses that credential's identifier, so its account may exist already. A preset login moves a plain WebDAV account to the preset, while any other match keeps the account as it is.
	 */
	func saveWebDAVAccount(for credential: WebDAVCredential, type: WebDAVType) throws -> CloudProviderAccount {
		try saveAccount(with: credential.identifier, as: .webDAV(type: type), plainType: .webDAV(type: .custom))
	}

	func authenticateS3(type: S3Type, from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await S3Authenticator.authenticate(type: type, from: viewController)
		return try saveS3Account(for: credential, type: type)
	}

	/**
	 A preset login that matches a stored credential reuses that credential's identifier, so its account may exist already. A plain S3 account moves to the preset, while any other account stays as it is.
	 */
	func saveS3Account(for credential: S3Credential, type: S3Type) throws -> CloudProviderAccount {
		try saveAccount(with: credential.identifier, as: .s3(type: type), plainType: .s3(type: .custom))
	}

	private func saveAccount(with accountUID: String, as cloudProviderType: CloudProviderType, plainType: CloudProviderType) throws -> CloudProviderAccount {
		let existingAccount: CloudProviderAccount
		do {
			existingAccount = try accountManager.getAccount(for: accountUID)
		} catch CloudProviderAccountError.accountNotFoundError {
			let account = CloudProviderAccount(accountUID: accountUID, cloudProviderType: cloudProviderType)
			try accountManager.saveNewAccount(account)
			return account
		}
		guard existingAccount.cloudProviderType == plainType, cloudProviderType != plainType else {
			return existingAccount
		}
		try accountManager.moveAccount(with: accountUID, to: cloudProviderType)
		return CloudProviderAccount(accountUID: accountUID, cloudProviderType: cloudProviderType)
	}

	/**
	 - Returns: `false` if the account stays, because a new login for it was stored while signing out.
	 - Throws: `CloudAuthenticatorError.signOutCleanupFailed` if removing the vaults or the account fails after the login is gone. Signing out again finishes the cleanup.
	 */
	@discardableResult
	func deauthenticate(account: CloudProviderAccount) async throws -> Bool {
		switch account.cloudProviderType {
		case .box, .dropbox, .googleDrive, .pCloud:
			guard try await deauthenticateOAuthLogin(of: account) else {
				return false
			}
		case .localFileSystem:
			break
		case .microsoftGraph:
			try deauthenticateMicrosoftGraph(account: account)
		case .s3:
			try S3CredentialManager.shared.removeCredential(with: account.accountUID)
		case .webDAV:
			try WebDAVCredentialManager.shared.removeCredentialFromKeychain(with: account.accountUID)
		}
		let correspondingVaults = try vaultAccountManager.getAllAccounts().filter { $0.delegateAccountUID == account.accountUID }
		let vaultUIDs = correspondingVaults.map { $0.vaultUID }
		if !vaultUIDs.isEmpty {
			do {
				try await vaultManager.removeVaults(withUIDs: vaultUIDs)
				DDLogInfo("Removed \(vaultUIDs.count) vaults for deauthenticated account: \(account)")
			} catch {
				DDLogError("Removing the vaults of deauthenticated account: \(account) failed with error: \(error)")
				throw CloudAuthenticatorError.signOutCleanupFailed
			}
			// Nothing awaits between this check and the account removal, so a login stored during the vault removal keeps its account.
			guard try !newLoginWasStored(for: account) else {
				return false
			}
		}
		do {
			try accountManager.removeAccount(with: account.accountUID)
		} catch {
			DDLogError("Removing deauthenticated account: \(account) failed with error: \(error)")
			throw CloudAuthenticatorError.signOutCleanupFailed
		}
		return true
	}

	/// - Returns: `false` if a new login for the account was stored while signing out, so the account and its vaults have to stay.
	private func deauthenticateOAuthLogin(of account: CloudProviderAccount) async throws -> Bool {
		do {
			try await deauthenticateStoredLogin(account)
		} catch {
			// Only Box and Dropbox revoke after the local deletion, so only for them can an error leave the login deleted.
			guard account.cloudProviderType == .box || account.cloudProviderType == .dropbox, (try? hasStoredLogin(account)) == false else {
				throw error
			}
			DDLogError("Revoking the login of account: \(account) failed with error: \(error)")
		}
		return try !newLoginWasStored(for: account)
	}

	private func newLoginWasStored(for account: CloudProviderAccount) throws -> Bool {
		switch account.cloudProviderType {
		case .box, .dropbox, .googleDrive, .pCloud:
			guard try hasStoredLogin(account) else {
				return false
			}
			DDLogInfo("Kept account: \(account), because a new login for it was stored while signing out")
			return true
		default:
			return false
		}
	}

	func deauthenticateMicrosoftGraph(account: CloudProviderAccount) throws {
		let microsoftGraphAccount = try microsoftGraphAccountManager.getAccount(for: account.accountUID)
		if try microsoftGraphAccountManager.multipleAccountsExist(for: microsoftGraphAccount.credentialID) {
			DDLogInfo("Skipped deauthentication for accountUID \(microsoftGraphAccount.accountUID) because the credentialID \(microsoftGraphAccount.credentialID) appears multiple times in the database.")
		} else {
			try deauthenticateMicrosoftGraphLogin(microsoftGraphAccount.credentialID)
		}
	}
}

enum CloudAuthenticatorError: LocalizedError {
	case functionNotYetSupported
	case signOutCleanupFailed

	var errorDescription: String? {
		switch self {
		case .functionNotYetSupported:
			return nil
		case .signOutCleanupFailed:
			return LocalizedString.getValue("accountList.signOut.error.cleanupFailed")
		}
	}
}
