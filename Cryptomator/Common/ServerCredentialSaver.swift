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
	 - Returns: `nil` if the user declined.
	 */
	func save(_ credential: Credential, askAboutChangedVaults: ChangedVaultsQuestion, makeProvider: () throws -> CloudProvider) async throws -> Credential? {
		var savedCredential = credential
		switch mode {
		case .adding:
			do {
				try credentialManager.saveCredential(credential)
			} catch let ServerCredentialManagerError.credentialDuplicate(existingIdentifier) {
				guard try await vaultManager.confirmLoginHoldsAccountVaults(accountUID: existingIdentifier, provider: makeProvider(), ask: askAboutChangedVaults) else {
					return nil
				}
				savedCredential = credential.withIdentifier(existingIdentifier)
				try credentialManager.saveCredential(savedCredential)
			}
		case .editing, .repairing:
			guard try credentialManager.identifierOfOtherAccount(withSameLoginAs: credential) == nil else {
				throw ServerAuthenticationError.credentialBelongsToAnotherAccount
			}
			guard try await vaultManager.confirmLoginHoldsAccountVaults(accountUID: credential.identifier, provider: makeProvider(), ask: askAboutChangedVaults) else {
				return nil
			}
			try credentialManager.saveCredential(credential)
		}
		cloudProviderUpdating.providerShouldUpdate(with: savedCredential.identifier)
		return savedCredential
	}
}
