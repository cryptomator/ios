//
//  ChangePasswordViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 28.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import CryptomatorCryptoLib
import Dependencies
import FileProvider
import Foundation

protocol ChangePasswordViewModelProtocol: TableViewModel<ChangePasswordSection>, ReturnButtonSupport {
	var newPasswordForm: NewPasswordForm { get }
	var accountAccess: VaultAccountAccess { get }
	func changePassword() async throws
}

enum ChangePasswordAuthorization {
	case currentPassword(String)
	case recoveryKey(Masterkey)
}

nonisolated enum ChangePasswordSection: Int {
	case newPassword = 0
	case newPasswordConfirmation
}

class ChangePasswordViewModel: TableViewModel<ChangePasswordSection>, ChangePasswordViewModelProtocol {
	override var title: String? {
		return vault.vaultName
	}

	var lastReturnButtonPressed: AnyPublisher<Void, Never> {
		return setupReturnButtonSupport(for: [newPasswordForm.passwordCellViewModel, newPasswordForm.confirmationCellViewModel], subscribers: &subscribers)
	}

	override var sections: [Section<ChangePasswordSection>] {
		return _sections
	}

	private lazy var _sections: [Section<ChangePasswordSection>] = [
		Section(id: .newPassword, elements: [newPasswordForm.passwordCellViewModel]),
		Section(id: .newPasswordConfirmation, elements: [newPasswordForm.confirmationCellViewModel])
	]

	let newPasswordForm: NewPasswordForm
	let accountAccess: VaultAccountAccess

	private let vault: VaultInfo
	private let domain: NSFileProviderDomain
	private let authorization: ChangePasswordAuthorization
	private let vaultManager: VaultManager
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	private lazy var subscribers = Set<AnyCancellable>()

	init(vault: VaultInfo, domain: NSFileProviderDomain, authorization: ChangePasswordAuthorization, passwordManagerEntry: PasswordManagerEntry, vaultManager: VaultManager = VaultDBManager.shared, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager()) {
		self.vault = vault
		self.domain = domain
		self.authorization = authorization
		self.newPasswordForm = NewPasswordForm(entry: passwordManagerEntry)
		self.vaultManager = vaultManager
		self.accountAccess = VaultAccountAccess(vault: vault, signInStatusManager: signInStatusManager)
		super.init()
	}

	func changePassword() async throws {
		try newPasswordForm.validate()
		let newPassword = newPasswordForm.password
		let xpc: XPC<MaintenanceModeHelper> = try await fileProviderConnector.getXPC(serviceName: .maintenanceModeHelper,
		                                                                             domain: domain)
		defer {
			fileProviderConnector.invalidateXPC(xpc)
		}
		try await xpc.proxy.executeExclusiveOperation { @MainActor in
			try await self.lockVault()
			try await self.changePassphrase(newPassword: newPassword)
		}
	}

	override func getHeaderTitle(for section: Int) -> String? {
		switch ChangePasswordSection(rawValue: section) {
		case .newPassword:
			return LocalizedString.getValue("changePassword.header.newPassword.title")
		case .newPasswordConfirmation:
			return LocalizedString.getValue("changePassword.header.newPasswordConfirmation.title")
		case nil:
			return nil
		}
	}

	private func lockVault() async throws {
		let xpc: XPC<VaultLocking> = try await fileProviderConnector.getXPC(serviceName: .vaultLocking,
		                                                                    domain: domain)
		xpc.proxy.lockVault(domainIdentifier: domain.identifier)
		fileProviderConnector.invalidateXPC(xpc)
	}

	private func changePassphrase(newPassword: String) async throws {
		try await accountAccess.perform {
			switch authorization {
			case let .currentPassword(currentPassword):
				try await vaultManager.changePassphrase(oldPassphrase: currentPassword, newPassphrase: newPassword, forVaultUID: vault.vaultUID)
			case let .recoveryKey(masterkey):
				try await vaultManager.resetPassphrase(masterkey: masterkey, newPassphrase: newPassword, forVaultUID: vault.vaultUID)
			}
		}
	}
}
