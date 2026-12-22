//
//  ShowRecoveryKeyViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import Foundation
import LocalAuthentication

class ShowRecoveryKeyViewModel: SingleSectionTableViewModel, ReturnButtonSupport {
	var lastReturnButtonPressed: AnyPublisher<Void, Never> {
		return setupReturnButtonSupport(for: [passwordCellViewModel], subscribers: &subscribers)
	}

	override var title: String? {
		return LocalizedString.getValue("recoveryKey.title")
	}

	override var cells: [TableViewCellViewModel] {
		return [passwordCellViewModel]
	}

	var enableShowButton: AnyPublisher<Bool, Never> {
		return passwordCellViewModel.input.$value.map { input in
			return !input.isEmpty
		}.eraseToAnyPublisher()
	}

	var password: String {
		return passwordCellViewModel.input.value
	}

	var passwordFooterHint: String {
		return String(format: LocalizedString.getValue("recoveryKey.password.footer"), vault.vaultName)
	}

	var accountAccessDeniedAlert: (title: String, message: String) {
		let providerName = vault.cloudProviderType.localizedString()
		switch vault.cloudProviderType.accountRecoveryMode {
		case .editExisting:
			return (LocalizedString.getValue("vaultList.cell.accountAccessDenied"), String(format: LocalizedString.getValue("vaultDetail.signIn.editAccount.footer"), providerName))
		case .reauthenticate, .unsupported:
			return (LocalizedString.getValue("cloudProvider.error.unauthorized.reauth.title"), String(format: LocalizedString.getValue("cloudProvider.error.unauthorized.reauth.message"), providerName))
		}
	}

	let passwordCellViewModel = TextFieldCellViewModel(type: .password, isInitialFirstResponder: true)
	var showsIncorrectPasswordError = false

	private let vault: VaultInfo
	private let passwordManager: VaultPasswordManager
	private let recoveryKeyLoader: RecoveryKeyLoader
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let context: LAContext
	private lazy var subscribers = Set<AnyCancellable>()

	init(vault: VaultInfo, passwordManager: VaultPasswordManager = VaultPasswordKeychainManager(), recoveryKeyLoader: RecoveryKeyLoader = RecoveryKeyLoader(), signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(), context: LAContext = LAContext()) {
		self.vault = vault
		self.passwordManager = passwordManager
		self.recoveryKeyLoader = recoveryKeyLoader
		self.signInStatusManager = signInStatusManager
		self.context = context
	}

	func getSavedPassword() async -> String? {
		do {
			guard try passwordManager.hasPassword(forVaultUID: vault.vaultUID), context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
				return nil
			}
			try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: LocalizedString.getValue("recoveryKey.evaluatePolicy.reason"))
			return try passwordManager.getPassword(forVaultUID: vault.vaultUID, context: context)
		} catch {
			DDLogInfo("Getting the saved password for the recovery key failed with error: \(error)")
			return nil
		}
	}

	func loadRecoveryKey(password: String) async throws -> String {
		do {
			return try await recoveryKeyLoader.loadRecoveryKey(forVaultUID: vault.vaultUID, password: password)
		} catch where error.isUnauthorizedError {
			DDLogError("Loading the recovery key of vault \(vault.vaultUID) failed with error: \(error)")
			signInStatusManager.markSignInRequired(forVaultUID: vault.vaultUID)
			NotificationCenter.default.post(name: .accountAccessWasDenied, object: vault.delegateAccountUID)
			throw error
		}
	}

	func focusPassword() {
		passwordCellViewModel.becomeFirstResponder()
	}
}
