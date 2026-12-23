//
//  ChangePasswordViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 29.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import CryptomatorCryptoLib
import UIKit

class ChangePasswordViewController: NewPasswordViewController<ChangePasswordSection> {
	private let viewModel: ChangePasswordViewModelProtocol
	private lazy var subscriber = Set<AnyCancellable>()
	private lazy var changePasswordButton = UIBarButtonItem(title: LocalizedString.getValue("common.button.change"), style: .done, target: self, action: #selector(changePassword))
	weak var coordinator: (Coordinator & VaultPasswordChanging)?

	init(viewModel: ChangePasswordViewModelProtocol) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel, newPasswordForm: viewModel.newPasswordForm)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		navigationItem.rightBarButtonItem = changePasswordButton
		viewModel.lastReturnButtonPressed.sink { [weak self] in
			self?.changePassword()
		}.store(in: &subscriber)
	}

	@objc func changePassword() {
		do {
			try viewModel.newPasswordForm.validate()
		} catch {
			coordinator?.handleError(error, for: self)
			return
		}
		let alertController = UIAlertController(title: LocalizedString.getValue("addVault.createNewVault.password.confirmPassword.alert.title"), message: LocalizedString.getValue("addVault.createNewVault.password.confirmPassword.alert.message"), preferredStyle: .alert)
		let okAction = UIAlertAction(title: LocalizedString.getValue("common.button.confirm"), style: .default) { _ in
			Task {
				await self.userConfirmedPassword()
			}
		}
		alertController.addAction(okAction)
		alertController.addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel))
		present(alertController, animated: true, completion: nil)
	}

	private func userConfirmedPassword() async {
		let hud = ProgressHUD()
		hud.showLoadingIndicator(text: LocalizedString.getValue("changePassword.progress"), presentingViewController: self)

		do {
			try await usePassword(progressHUD: hud) {
				try await viewModel.changePassword()
			}
			coordinator?.changedPassword()
		} catch MasterkeyFileError.invalidPassphrase {
			// The current password may have been verified with an outdated cached masterkey file, or another device has changed it since.
			await hud.dismiss(animated: true)
			coordinator?.rejectedCurrentPassword()
		} catch where error.isUnauthorizedError {
			await presentDeniedAlert(of: viewModel.accountAccess, progressHUD: hud)
		} catch {
			await handleError(error, coordinator: coordinator, progressHUD: hud)
		}
	}
}
