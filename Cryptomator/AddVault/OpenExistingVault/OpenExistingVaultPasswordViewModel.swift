//
//  OpenExistingVaultPasswordViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 29.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

protocol OpenExistingVaultPasswordViewModelProtocol: SinglePasswordViewModel {
	var vaultName: String { get }
	var vaultUID: String { get }
	/// Correct only after `addVault()`, because the ID of the vault is not cached before.
	var passwordManagerEntry: PasswordManagerEntry { get }
	func addVault() async throws
}

class OpenExistingVaultPasswordViewModel: OpenExistingLegacyVaultPasswordViewModel {
	let downloadedVaultConfig: DownloadedVaultConfig

	init(provider: CloudProvider, account: CloudProviderAccount, vault: VaultItem, vaultUID: String, downloadedVaultConfig: DownloadedVaultConfig, downloadedMasterkeyFile: DownloadedMasterkeyFile) {
		self.downloadedVaultConfig = downloadedVaultConfig
		super.init(provider: provider,
		           account: account,
		           vault: vault,
		           vaultUID: vaultUID,
		           downloadedMasterkeyFile: downloadedMasterkeyFile)
	}

	override func addVault() async throws {
		try await VaultDBManager.shared.createFromExisting(withVaultUID: vaultUID, delegateAccountUID: account.accountUID, downloadedVaultConfig: downloadedVaultConfig, downloadedMasterkey: downloadedMasterkeyFile, vaultItem: vault, password: password)
	}
}
