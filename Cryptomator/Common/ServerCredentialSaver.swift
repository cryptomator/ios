//
//  ServerCredentialSaver.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

struct ServerCredentialSaver<Credential: ServerCredential> {
	let mode: CredentialEditorMode
	let credentialManager: any ServerCredentialManaging<Credential>
	let vaultManager: VaultManager
	let cloudProviderUpdating: CloudProviderUpdating

	/**
	 When adding, a login of an account that exists already updates that account. Editing and repairing refuse it.

	 - Parameter makeProvider: Used to look for the vaults of an account that is in use. In another network, the same address can belong to another server.
	 */
	func save(_ credential: Credential, makeProvider: () throws -> CloudProvider) async throws -> Credential {
		var savedCredential = credential
		switch mode {
		case .adding:
			do {
				try credentialManager.saveCredential(credential)
			} catch let ServerCredentialManagerError.credentialDuplicate(existingIdentifier) {
				try await vaultManager.checkLoginHoldsAccountVaults(accountUID: existingIdentifier, provider: makeProvider())
				savedCredential = credential.withIdentifier(existingIdentifier)
				try credentialManager.saveCredential(savedCredential)
			}
		case .editing, .repairing:
			guard try credentialManager.identifierOfOtherAccount(withSameLoginAs: credential) == nil else {
				throw ServerAuthenticationError.credentialBelongsToAnotherAccount
			}
			try await vaultManager.checkLoginHoldsAccountVaults(accountUID: credential.identifier, provider: makeProvider())
			try credentialManager.saveCredential(credential)
		}
		cloudProviderUpdating.providerShouldUpdate(with: savedCredential.identifier)
		return savedCredential
	}
}
