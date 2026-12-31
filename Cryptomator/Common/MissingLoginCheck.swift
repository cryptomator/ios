//
//  MissingLoginCheck.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Foundation

/// Covers the accounts that are restored by signing in again. `VaultManager.credentialMissing(forVaultUID:)` covers those whose credential the user edits.
struct MissingLoginCheck {
	private let microsoftGraphAccountManager: MicrosoftGraphAccountManager
	private let hasStoredLogin: (CloudProviderAccount) throws -> Bool
	private let hasMicrosoftGraphLogin: @MainActor (_ credentialID: String) throws -> Bool

	init(microsoftGraphAccountManager: MicrosoftGraphAccountManager = MicrosoftGraphAccountDBManager.shared,
	     hasStoredLogin: @escaping (CloudProviderAccount) throws -> Bool = { try OAuthLogins.hasStoredLogin(for: $0.cloudProviderType, accountUID: $0.accountUID) },
	     hasMicrosoftGraphLogin: @escaping @MainActor (_ credentialID: String) throws -> Bool = { try MicrosoftGraphLogins.hasStoredLogin(for: $0, setup: CloudAccessSetups.microsoftGraph()) }) {
		self.microsoftGraphAccountManager = microsoftGraphAccountManager
		self.hasStoredLogin = hasStoredLogin
		self.hasMicrosoftGraphLogin = hasMicrosoftGraphLogin
	}

	/// An unreadable keychain or a missing account row counts as present, so that neither sends the user to sign in again.
	func isLoginMissing(for account: CloudProviderAccount) -> Bool {
		do {
			switch account.cloudProviderType {
			case .box, .dropbox, .googleDrive, .pCloud:
				return try !hasStoredLogin(account)
			case .microsoftGraph:
				return try !hasMicrosoftGraphLogin(microsoftGraphAccountManager.getAccount(for: account.accountUID).credentialID)
			case .localFileSystem, .s3, .sftp, .smb, .webDAV:
				return false
			}
		} catch {
			DDLogError("Checking whether the login of account \(account.accountUID) is missing failed with error: \(error)")
			return false
		}
	}
}
