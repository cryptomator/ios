//
//  VaultOptionsProvider.swift
//  CryptomatorIntents
//
//  Created by Philipp Schmid on 22.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation
import Intents

struct VaultOptionsProvider {
	let vaultAccountManager: VaultAccountManager
	let cloudProviderAccountManager: CloudProviderAccountManager

	func provideVaultOptionsCollection() async throws -> INObjectCollection<Vault> {
		let vaultAccounts = try vaultAccountManager.getAllAccounts()
		let vaults: [Vault] = try vaultAccounts.map {
			let cloudProviderAccount = try cloudProviderAccountManager.getAccount(for: $0.delegateAccountUID)
			return Vault(identifier: $0.vaultUID,
			             display: $0.vaultName,
			             subtitle: $0.vaultPath.path,
			             image: .init(type: cloudProviderAccount.cloudProviderType))
		}
		return INObjectCollection(items: vaults)
	}
}

extension VaultOptionsProvider {
	static var shared: VaultOptionsProvider {
		VaultOptionsProvider(vaultAccountManager: VaultAccountDBManager.shared, cloudProviderAccountManager: CloudProviderAccountDBManager.shared)
	}
}
