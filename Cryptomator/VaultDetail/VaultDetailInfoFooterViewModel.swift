//
//  VaultDetailInfoFooterViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 05.08.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import Foundation
import UIKit

class VaultDetailInfoFooterViewModel: BindableAttributedTextHeaderFooterViewModel {
	private let vault: VaultInfo
	private let credentialMissing: Bool
	private let cachedLoginInfo: (CloudProviderType, String) throws -> OAuthLoginInfo?
	private let fetchLoginInfo: (CloudProviderType, String) async throws -> OAuthLoginInfo

	init(vault: VaultInfo,
	     credentialMissing: Bool,
	     cachedLoginInfo: @escaping (CloudProviderType, String) throws -> OAuthLoginInfo? = OAuthLogins.cachedLoginInfo,
	     fetchLoginInfo: @escaping (CloudProviderType, String) async throws -> OAuthLoginInfo = OAuthLogins.fetchLoginInfo) {
		self.vault = vault
		self.credentialMissing = credentialMissing
		self.cachedLoginInfo = cachedLoginInfo
		self.fetchLoginInfo = fetchLoginInfo
		super.init(attributedText: NSAttributedString(string: ""))
		let loggedInText = createLoggedInText()
		let attributedText = createAttributedText(loggedInText: loggedInText)
		self.attributedText.value = attributedText
	}

	func createAttributedText(loggedInText: String) -> NSAttributedString {
		let infoText = loggedInText + LocalizedString.getValue("vaultDetail.info.footer.accessVault")
		let text = NSMutableAttributedString(string: infoText)
		text.append(NSAttributedString(string: " "))
		let learnMoreLink = NSAttributedString(string: LocalizedString.getValue("common.footer.learnMore"), attributes: [NSAttributedString.Key.link: URL(string: "https://docs.cryptomator.org/ios/access-vault/#enable-cryptomator-in-files-app")!])
		text.append(learnMoreLink)
		return text
	}

	func createLoggedInText() -> String {
		guard !credentialMissing, let username = getUsername() else {
			return ""
		}
		return createLoggedInText(forUsername: username)
	}

	func createLoggedInText(forUsername username: String) -> String {
		return String(format: LocalizedString.getValue("vaultDetail.info.footer.accountInfo"), username, vault.cloudProviderType.localizedString()) + " "
	}

	func getUsername() -> String? {
		switch vault.cloudProviderType {
		case .box, .dropbox, .pCloud:
			fetchUsername()
			return getCachedAccountName() ?? "(…)"
		case .googleDrive:
			return getCachedAccountName()
		case .localFileSystem:
			return nil
		case .microsoftGraph:
			guard let account = try? MicrosoftGraphAccountDBManager.shared.getAccount(for: vault.delegateAccountUID) else {
				return nil
			}
			return try? MicrosoftGraphLogins.username(for: account.credentialID, setup: CloudAccessSetups.microsoftGraph())
		case .s3:
			guard let displayName = try? S3CredentialManager.shared.getDisplayName(for: vault.delegateAccountUID) else {
				return nil
			}
			return displayName
		case .sftp:
			let credential = try? ServerCredentialManager<SFTPCredential>.shared.getCredential(with: vault.delegateAccountUID)
			return credential?.username
		case .smb:
			let credential = try? ServerCredentialManager<SMBCredential>.shared.getCredential(with: vault.delegateAccountUID)
			return credential?.qualifiedUsername
		case .webDAV:
			let credential = try? ServerCredentialManager<WebDAVCredential>.shared.getCredential(with: vault.delegateAccountUID)
			return credential?.username
		}
	}

	private func getCachedAccountName() -> String? {
		return (try? cachedLoginInfo(vault.cloudProviderType, vault.delegateAccountUID)).map(getAccountName)
	}

	private func getAccountName(from loginInfo: OAuthLoginInfo) -> String {
		guard let teamName = loginInfo.teamName else {
			return loginInfo.username
		}
		return "\(loginInfo.username) (\(teamName))"
	}

	func fetchUsername() {
		let cloudProviderType = vault.cloudProviderType
		let accountUID = vault.delegateAccountUID
		Task {
			guard let loginInfo = try? await fetchLoginInfo(cloudProviderType, accountUID) else {
				return
			}
			let loggedInText = createLoggedInText(forUsername: getAccountName(from: loginInfo))
			let attributedText = createAttributedText(loggedInText: loggedInText)
			self.attributedText.value = attributedText
		}
	}
}
