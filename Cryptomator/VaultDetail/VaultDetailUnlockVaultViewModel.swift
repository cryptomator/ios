//
//  VaultDetailUnlockVaultViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 04.08.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

class VaultDetailUnlockVaultViewModel: SinglePasswordViewModel {
	override var title: String? {
		return vault.vaultName
	}

	private let vault: VaultInfo
	private let biometryTypeName: String
	private let passwordManager: VaultPasswordManager

	init(vault: VaultInfo, biometryTypeName: String, passwordManager: VaultPasswordManager) {
		self.vault = vault
		self.biometryTypeName = biometryTypeName
		self.passwordManager = passwordManager
	}

	func unlockVault() throws {
		try VaultDBCache().verifyPassword(password, forVaultUID: vault.vaultUID)
		try passwordManager.setPassword(password, forVaultUID: vault.vaultUID)
	}

	override var passwordFooterHint: String {
		return String(format: LocalizedString.getValue("vaultDetail.unlockVault.footer"), vault.vaultName, biometryTypeName)
	}
}
