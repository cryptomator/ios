//
//  VaultDetailInfoFooterViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 05.08.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import UIKit

class VaultDetailInfoFooterViewModel: BindableAttributedTextHeaderFooterViewModel {
	private let vault: VaultInfo
	private let credentialMissing: Bool

	init(vault: VaultInfo, credentialMissing: Bool) {
		self.vault = vault
		self.credentialMissing = credentialMissing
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
			return (try? OAuthLogins.cachedLoginInfo(for: vault.cloudProviderType, accountUID: vault.delegateAccountUID))?.username ?? "(…)"
		case .googleDrive:
			return (try? OAuthLogins.cachedLoginInfo(for: vault.cloudProviderType, accountUID: vault.delegateAccountUID))?.username
		case .localFileSystem:
			return nil
		case let .microsoftGraph(type):
			guard let account = try? MicrosoftGraphAccountDBManager.shared.getAccount(for: vault.delegateAccountUID), let setup = try? CloudAccessSetups.microsoftGraph() else {
				return nil
			}
			let credential = MicrosoftGraphCredential(identifier: account.credentialID, type: type, setup: setup)
			return try? credential.getUsername()
		case .s3:
			guard let displayName = try? S3CredentialManager.shared.getDisplayName(for: vault.delegateAccountUID) else {
				return nil
			}
			return displayName
		case .webDAV:
			let credential = try? WebDAVCredentialManager.shared.getCredentialFromKeychain(with: vault.delegateAccountUID)
			return credential?.username
		}
	}

	func fetchUsername() {
		let cloudProviderType = vault.cloudProviderType
		let accountUID = vault.delegateAccountUID
		Task {
			guard let loginInfo = try? await OAuthLogins.fetchLoginInfo(for: cloudProviderType, accountUID: accountUID) else {
				return
			}
			let loggedInText = createLoggedInText(forUsername: loginInfo.username)
			let attributedText = createAttributedText(loggedInText: loggedInText)
			self.attributedText.value = attributedText
		}
	}
}
