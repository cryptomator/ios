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

	let accountAccess: VaultAccountAccess

	private let vault: VaultInfo
	private let biometryTypeName: String
	private let passwordManager: VaultPasswordManager
	private let vaultManager: VaultManager

	init(vault: VaultInfo, biometryTypeName: String, passwordManager: VaultPasswordManager, vaultManager: VaultManager = VaultDBManager.shared, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager()) {
		self.vault = vault
		self.biometryTypeName = biometryTypeName
		self.passwordManager = passwordManager
		self.vaultManager = vaultManager
		self.accountAccess = VaultAccountAccess(vault: vault, signInStatusManager: signInStatusManager)
	}

	func unlockVault() async throws {
		let password = password
		try await accountAccess.perform {
			try await vaultManager.verifyPassword(password, forVaultUID: vault.vaultUID)
		}
		try passwordManager.setPassword(password, forVaultUID: vault.vaultUID)
	}

	override var passwordFooterHint: String {
		return String(format: LocalizedString.getValue("vaultDetail.unlockVault.footer"), vault.vaultName, biometryTypeName)
	}
}
