//
//  RecoveryKeyEntryViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import CryptomatorCryptoLib
import Foundation

class RecoveryKeyEntryViewModel: SingleSectionTableViewModel {
	override var title: String? {
		return vault.vaultName
	}

	override var cells: [TableViewCellViewModel] {
		return [fieldCellViewModel]
	}

	var recoveryKey: AnyPublisher<String, Never> {
		return fieldCellViewModel.input.$value.eraseToAnyPublisher()
	}

	let fieldCellViewModel = RecoveryKeyFieldCellViewModel()
	let accountAccess: VaultAccountAccess
	var errorText: String?

	private let vault: VaultInfo
	private let vaultManager: VaultManager

	init(vault: VaultInfo, vaultManager: VaultManager = VaultDBManager.shared, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager()) {
		self.vault = vault
		self.vaultManager = vaultManager
		self.accountAccess = VaultAccountAccess(vault: vault, signInStatusManager: signInStatusManager)
	}

	func unknownWordError(in recoveryKey: String) -> RecoveryKeyError? {
		return RecoveryKeyWordSuggestions.firstUnknownCompletedWord(in: recoveryKey).map(RecoveryKeyError.unknownWord)
	}

	func decodeRecoveryKey() throws -> Masterkey {
		return try RecoveryKeyDecoder.decode(fieldCellViewModel.input.value)
	}

	func verify(_ masterkey: Masterkey) async throws {
		try await accountAccess.perform {
			try await vaultManager.verifyRecoveryKey(masterkey, forVaultUID: vault.vaultUID)
		}
	}

	override func getHeaderTitle(for _: Int) -> String? {
		return LocalizedString.getValue("resetPassword.header.recoveryKey.title")
	}
}
