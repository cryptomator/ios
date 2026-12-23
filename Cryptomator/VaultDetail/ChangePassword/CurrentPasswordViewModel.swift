//
//  CurrentPasswordViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

class CurrentPasswordViewModel: SinglePasswordViewModel {
	override var title: String? {
		return vault.vaultName
	}

	let accountAccess: VaultAccountAccess

	private let vault: VaultInfo
	private let vaultManager: VaultManager

	init(vault: VaultInfo, vaultManager: VaultManager = VaultDBManager.shared, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager()) {
		self.vault = vault
		self.vaultManager = vaultManager
		self.accountAccess = VaultAccountAccess(vault: vault, signInStatusManager: signInStatusManager)
	}

	func verifyPassword(_ password: String) async throws {
		try await accountAccess.perform {
			try await vaultManager.verifyPassword(password, forVaultUID: vault.vaultUID)
		}
	}

	override func getHeaderTitle(for _: Int) -> String? {
		return LocalizedString.getValue("changePassword.header.currentPassword.title")
	}
}
