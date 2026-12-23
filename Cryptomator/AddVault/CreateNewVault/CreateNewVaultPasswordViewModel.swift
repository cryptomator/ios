//
//  CreateNewVaultPasswordViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 18.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

protocol CreateNewVaultPasswordViewModelProtocol: TableViewModel<CreateNewVaultPasswordSection>, ReturnButtonSupport {
	var vaultUID: String { get }
	var vaultName: String { get }
	var newPasswordForm: NewPasswordForm { get }
	func createNewVault() async throws -> String
}

nonisolated enum CreateNewVaultPasswordSection: Int {
	case password = 0
	case confirmPassword
}

class CreateNewVaultPasswordViewModel: TableViewModel<CreateNewVaultPasswordSection>, CreateNewVaultPasswordViewModelProtocol {
	var lastReturnButtonPressed: AnyPublisher<Void, Never> {
		return setupReturnButtonSupport(for: [newPasswordForm.passwordCellViewModel, newPasswordForm.confirmationCellViewModel], subscribers: &subscribers)
	}

	var vaultName: String {
		return vaultPath.lastPathComponent
	}

	override var title: String? {
		return LocalizedString.getValue("addVault.createNewVault.title")
	}

	override var sections: [Section<CreateNewVaultPasswordSection>] {
		return [
			Section(id: .password, elements: [newPasswordForm.passwordCellViewModel]),
			Section(id: .confirmPassword, elements: [newPasswordForm.confirmationCellViewModel])
		]
	}

	let vaultUID: String
	let newPasswordForm: NewPasswordForm

	private let vaultPath: CloudPath
	private let account: CloudProviderAccount
	private let vaultManager: VaultManager
	private let vaultConfig = VaultConfig.createForNewVault()
	private lazy var subscribers = Set<AnyCancellable>()

	init(vaultPath: CloudPath, account: CloudProviderAccount, vaultUID: String, vaultManager: VaultManager = VaultDBManager.shared) {
		self.vaultPath = vaultPath
		self.account = account
		self.vaultUID = vaultUID
		self.vaultManager = vaultManager
		self.newPasswordForm = NewPasswordForm(entry: .password(vaultName: vaultPath.lastPathComponent, vaultID: vaultConfig.id))
	}

	func createNewVault() async throws -> String {
		try newPasswordForm.validate()
		return try await vaultManager.createNewVault(withVaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: vaultPath, vaultConfig: vaultConfig, password: newPasswordForm.password)
	}

	override func getHeaderTitle(for section: Int) -> String? {
		switch CreateNewVaultPasswordSection(rawValue: section) {
		case .password:
			return LocalizedString.getValue("addVault.createNewVault.password.enterPassword.header")
		case .confirmPassword:
			return LocalizedString.getValue("addVault.createNewVault.password.confirmPassword.header")
		case .none:
			return nil
		}
	}
}
