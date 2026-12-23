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
import Dependencies
import FileProvider
import Foundation

protocol ChangePasswordViewModelProtocol: TableViewModel<ChangePasswordSection>, ReturnButtonSupport {
	var newPasswordForm: NewPasswordForm { get }
	func changePassword() async throws
}

nonisolated enum ChangePasswordSection: Int {
	case newPassword = 0
	case newPasswordConfirmation
}

class ChangePasswordViewModel: TableViewModel<ChangePasswordSection>, ChangePasswordViewModelProtocol {
	override var title: String? {
		return vaultAccount.vaultName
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

	private let vaultAccount: VaultAccount
	private let domain: NSFileProviderDomain
	private let currentPassword: String
	private let vaultManager: VaultManager
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	private lazy var subscribers = Set<AnyCancellable>()

	init(vaultAccount: VaultAccount, domain: NSFileProviderDomain, currentPassword: String, passwordManagerEntry: PasswordManagerEntry, vaultManager: VaultManager = VaultDBManager.shared) {
		self.vaultAccount = vaultAccount
		self.domain = domain
		self.currentPassword = currentPassword
		self.newPasswordForm = NewPasswordForm(entry: passwordManagerEntry)
		self.vaultManager = vaultManager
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
		try await vaultManager.changePassphrase(oldPassphrase: currentPassword, newPassphrase: newPassword, forVaultUID: vaultAccount.vaultUID)
	}
}
