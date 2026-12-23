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
		return vaultAccount.vaultName
	}

	private let vaultAccount: VaultAccount
	private let vaultCache: VaultCache

	init(vaultAccount: VaultAccount, vaultCache: VaultCache = VaultDBCache()) {
		self.vaultAccount = vaultAccount
		self.vaultCache = vaultCache
	}

	func verifyPassword() throws {
		try vaultCache.verifyPassword(password, forVaultUID: vaultAccount.vaultUID)
	}

	override func getHeaderTitle(for _: Int) -> String? {
		return LocalizedString.getValue("changePassword.header.currentPassword.title")
	}
}
