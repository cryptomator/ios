//
//  OpenExistingLegacyVaultPasswordViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 15.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

class OpenExistingLegacyVaultPasswordViewModel: SinglePasswordViewModel, OpenExistingVaultPasswordViewModelProtocol {
	override var title: String? {
		return LocalizedString.getValue("addVault.openExistingVault.title")
	}

	let provider: CloudProvider
	let account: CloudProviderAccount

	let vault: VaultItem
	var vaultName: String {
		return vault.name
	}

	let vaultUID: String

	var passwordManagerEntry: PasswordManagerEntry {
		return .password(vaultName: vaultName, vaultUID: vaultUID)
	}

	let downloadedMasterkeyFile: DownloadedMasterkeyFile

	init(provider: CloudProvider, account: CloudProviderAccount, vault: VaultItem, vaultUID: String, downloadedMasterkeyFile: DownloadedMasterkeyFile) {
		self.provider = provider
		self.account = account
		self.vault = vault
		self.vaultUID = vaultUID
		self.downloadedMasterkeyFile = downloadedMasterkeyFile
	}

	func addVault() async throws {
		try await VaultDBManager.shared.createLegacyFromExisting(withVaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultItem: vault, password: password, storePasswordInKeychain: false)
	}

	override var passwordFooterHint: String {
		return String(format: LocalizedString.getValue("addVault.openExistingVault.password.footer"), vaultName)
	}
}
