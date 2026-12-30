//
//  VaultAccountAccess.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Foundation

struct VaultAccountAccess {
	var deniedAlert: (title: String, message: String) {
		let providerName = vault.cloudProviderType.localizedString()
		switch vault.cloudProviderType.accountRecoveryMode {
		case .editExisting:
			return (LocalizedString.getValue("vaultList.cell.accountAccessDenied"), String(format: LocalizedString.getValue("vaultDetail.signIn.editAccount.footer"), providerName))
		case .reauthenticate, .unsupported:
			return (LocalizedString.getValue("cloudProvider.error.unauthorized.reauth.title"), String(format: LocalizedString.getValue("cloudProvider.error.unauthorized.reauth.message"), providerName))
		}
	}

	private let vault: VaultInfo
	private let signInStatusManager: CloudAccountSignInStatusManager

	init(vault: VaultInfo, signInStatusManager: CloudAccountSignInStatusManager) {
		self.vault = vault
		self.signInStatusManager = signInStatusManager
	}

	/// Marks the account if `operation` finds its login refused or meets another server key.
	func perform<T>(_ operation: () async throws -> T) async throws -> T {
		do {
			return try await operation()
		} catch where error.isUnauthorizedError {
			DDLogError("Accessing the account of vault \(vault.vaultUID) failed with error: \(error)")
			signInStatusManager.markSignInRequired(forVaultUID: vault.vaultUID)
			NotificationCenter.default.post(name: .accountAccessWasDenied, object: vault.delegateAccountUID)
			throw error
		} catch where error.isServerKeyChangedError {
			DDLogError("Accessing the account of vault \(vault.vaultUID) failed with error: \(error)")
			signInStatusManager.markServerKeyChanged(forVaultUID: vault.vaultUID)
			NotificationCenter.default.post(name: .accountAccessWasDenied, object: vault.delegateAccountUID)
			throw error
		}
	}
}
