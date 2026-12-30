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
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import Dependencies
import FileProvider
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
	private let sftpCredentialManager: any ServerCredentialManaging<SFTPCredential>
	private let smbCredentialManager: any ServerCredentialManaging<SMBCredential>
	private let cloudProviderUpdating: CloudProviderUpdating
	private let providerManager: CloudProviderUpdating
	private let vaultLockTimeout: Duration
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	init(accountManager: CloudProviderAccountManager,
	     vaultManager: VaultManager = VaultDBManager.shared,
	     vaultAccountManager: VaultAccountManager = VaultAccountDBManager.shared,
	     microsoftGraphAccountManager: MicrosoftGraphAccountManager = MicrosoftGraphAccountDBManager.shared,
	     deauthenticateStoredLogin: @escaping (CloudProviderAccount) async throws -> Void = { try await OAuthLogins.deauthenticate(for: $0.cloudProviderType, accountUID: $0.accountUID) },
	     hasStoredLogin: @escaping (CloudProviderAccount) throws -> Bool = { try OAuthLogins.hasStoredLogin(for: $0.cloudProviderType, accountUID: $0.accountUID) },
	     deauthenticateMicrosoftGraphLogin: @escaping @MainActor (_ credentialID: String) throws -> Void = { try MicrosoftGraphLogins.deauthenticate(credentialID: $0, setup: CloudAccessSetups.microsoftGraph()) },
	     sftpCredentialManager: any ServerCredentialManaging<SFTPCredential> = ServerCredentialManager<SFTPCredential>.shared,
	     smbCredentialManager: any ServerCredentialManaging<SMBCredential> = ServerCredentialManager<SMBCredential>.shared,
	     cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	     providerManager: CloudProviderUpdating = CloudProviderDBManager.shared,
	     vaultLockTimeout: Duration = .seconds(10)) {
		self.accountManager = accountManager
		self.vaultManager = vaultManager
		self.vaultAccountManager = vaultAccountManager
		self.microsoftGraphAccountManager = microsoftGraphAccountManager
		self.deauthenticateStoredLogin = deauthenticateStoredLogin
		self.hasStoredLogin = hasStoredLogin
		self.deauthenticateMicrosoftGraphLogin = deauthenticateMicrosoftGraphLogin
		self.sftpCredentialManager = sftpCredentialManager
		self.smbCredentialManager = smbCredentialManager
		self.cloudProviderUpdating = cloudProviderUpdating
		self.providerManager = providerManager
		self.vaultLockTimeout = vaultLockTimeout
	}

	// swiftlint:disable:next cyclomatic_complexity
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
		case .sftp:
			return try await authenticateSFTP(from: viewController)
		case .smb:
			return try await authenticateSMB(from: viewController)
		case let .webDAV(type):
			return try await authenticateWebDAV(type: type, from: viewController)
		}
	}

	/// A new sign-in replaces the stored login of an account that may already be in use, so its vaults have to pick it up. The sign-in forms of S3, SFTP, SMB and WebDAV do this themselves.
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
	 A preset login that matches a stored credential can reuse that credential's identifier, so its account may exist already. A plain S3 account moves to the preset, while any other account stays as it is.
	 */
	func saveS3Account(for credential: S3Credential, type: S3Type) throws -> CloudProviderAccount {
		try saveAccount(with: credential.identifier, as: .s3(type: type), plainType: .s3(type: .custom))
	}

	func authenticateSFTP(from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await SFTPAuthenticator.authenticate(from: viewController)
		return try saveAccount(with: credential.identifier, as: .sftp, plainType: .sftp)
	}

	func authenticateSMB(from viewController: UIViewController) async throws -> CloudProviderAccount {
		let credential = try await SMBAuthenticator.authenticate(from: viewController)
		return try saveAccount(with: credential.identifier, as: .smb, plainType: .smb)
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
	 - Parameter acceptedLoss: The unsent files that the user agreed to lose with the account's vaults.
	 - Returns: `false` if the account stays, because a new login for it was stored while signing out.
	 - Throws: `CloudAuthenticatorError.signOutCleanupFailed` if removing the vaults or the account fails after the login is gone, or if more unsent files would be lost by then than `acceptedLoss`. Signing out again finishes the cleanup.
	 */
	@discardableResult
	func deauthenticate(account: CloudProviderAccount, acceptedLoss: UnsentFiles) async throws -> Bool {
		guard try await deauthenticateLogin(of: account, acceptedLoss: acceptedLoss) else {
			return false
		}
		let vaultUIDs = try vaultAccountManager.getVaultUIDs(forAccountUID: account.accountUID)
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
	private func deauthenticateLogin(of account: CloudProviderAccount, acceptedLoss: UnsentFiles) async throws -> Bool {
		switch account.cloudProviderType {
		case .box, .dropbox, .googleDrive, .pCloud:
			return try await deauthenticateOAuthLogin(of: account, acceptedLoss: acceptedLoss)
		case .localFileSystem:
			break
		case .microsoftGraph:
			try deauthenticateMicrosoftGraph(account: account)
		case .s3:
			try S3CredentialManager.shared.removeCredential(with: account.accountUID)
		case .sftp:
			return try await deauthenticateServerLogin(of: account, credentialManager: sftpCredentialManager, acceptedLoss: acceptedLoss)
		case .smb:
			return try await deauthenticateServerLogin(of: account, credentialManager: smbCredentialManager, acceptedLoss: acceptedLoss)
		case .webDAV:
			try ServerCredentialManager<WebDAVCredential>.shared.removeCredential(with: account.accountUID)
		}
		return true
	}

	/**
	 The provider of an SMB or SFTP account keeps its connection to the server open until it is released, in the app as well as in the File Provider extension.

	 The credential goes first. The user can add the same login again while the vaults are locked, and it would otherwise update the account that is about to be removed.

	 - Returns: `false` if the user signed in to the account again meanwhile, so the account and its vaults have to stay.
	 */
	private func deauthenticateServerLogin(of account: CloudProviderAccount, credentialManager: any ServerCredentialManaging, acceptedLoss: UnsentFiles) async throws -> Bool {
		let vaultUIDs = try vaultAccountManager.getVaultUIDs(forAccountUID: account.accountUID)
		try credentialManager.removeCredential(with: account.accountUID)
		for vaultUID in vaultUIDs {
			let domainIdentifier = NSFileProviderDomainIdentifier(vaultUID)
			await fileProviderConnector.callWithDeadline(serviceName: .vaultLocking, domainIdentifier: domainIdentifier, timeout: vaultLockTimeout, fallback: ()) { (proxy: VaultLocking, reply) in
				proxy.lockVault(domainIdentifier: domainIdentifier)
				// The lock itself has no reply, but the calls of a connection run in order.
				proxy.getIsUnlockedVault(domainIdentifier: domainIdentifier) { @Sendable _ in reply(()) }
			}
		}
		providerManager.providerShouldUpdate(with: account.accountUID)
		return try await vaultsCanBeRemoved(from: account, acceptedLoss: acceptedLoss)
	}

	/// - Returns: `false` if a new login for the account was stored while signing out, so the account and its vaults have to stay.
	private func deauthenticateOAuthLogin(of account: CloudProviderAccount, acceptedLoss: UnsentFiles) async throws -> Bool {
		do {
			try await deauthenticateStoredLogin(account)
		} catch {
			// Only Box and Dropbox revoke after the local deletion, so only for them can an error leave the login deleted.
			guard account.cloudProviderType == .box || account.cloudProviderType == .dropbox, (try? hasStoredLogin(account)) == false else {
				throw error
			}
			DDLogError("Revoking the login of account: \(account) failed with error: \(error)")
		}
		return try await vaultsCanBeRemoved(from: account, acceptedLoss: acceptedLoss)
	}

	/**
	 For a login whose removal can take seconds. Meanwhile, the user can save a file in one of the vaults or sign in again.

	 - Returns: `false` if a new login for the account was stored, so the account and its vaults have to stay.
	 */
	private func vaultsCanBeRemoved(from account: CloudProviderAccount, acceptedLoss: UnsentFiles) async throws -> Bool {
		var unsentFiles = acceptedLoss
		if acceptedLoss != .unknown {
			unsentFiles = try await fileProviderConnector.countUnsentFiles(inVaultsWithUIDs: vaultAccountManager.getVaultUIDs(forAccountUID: account.accountUID))
		}
		// Comes last, because it also has to notice a login that was stored during the count.
		guard try !newLoginWasStored(for: account) else {
			return false
		}
		guard acceptedLoss.covers(unsentFiles) else {
			DDLogError("Stopped signing out of account: \(account), because more files would be lost than the user accepted")
			throw CloudAuthenticatorError.signOutCleanupFailed
		}
		return true
	}

	private func newLoginWasStored(for account: CloudProviderAccount) throws -> Bool {
		let hasNewLogin = switch account.cloudProviderType {
		case .box, .dropbox, .googleDrive, .pCloud:
			try hasStoredLogin(account)
		case .sftp:
			try sftpCredentialManager.getCredential(with: account.accountUID) != nil
		case .smb:
			try smbCredentialManager.getCredential(with: account.accountUID) != nil
		default:
			false
		}
		if hasNewLogin {
			DDLogInfo("Kept account: \(account), because a new login for it was stored while signing out")
		}
		return hasNewLogin
	}

	func deauthenticateMicrosoftGraph(account: CloudProviderAccount) throws {
		let microsoftGraphAccount = try microsoftGraphAccountManager.getAccount(for: account.accountUID)
		if try !microsoftGraphAccountManager.getAccountUIDs(sharingLoginWith: account.accountUID).isEmpty {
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
