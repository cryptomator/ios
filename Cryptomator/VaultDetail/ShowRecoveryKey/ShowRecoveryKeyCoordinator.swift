//
//  ShowRecoveryKeyCoordinator.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

class ShowRecoveryKeyCoordinator: NSObject, Coordinator, UIAdaptivePresentationControllerDelegate {
	var childCoordinators = [Coordinator]()
	weak var parentCoordinator: Coordinator?
	var navigationController: UINavigationController
	private let vault: VaultInfo

	init(navigationController: UINavigationController, vault: VaultInfo) {
		self.navigationController = navigationController
		self.vault = vault
		super.init()
		self.navigationController.presentationController?.delegate = self
	}

	func start() {
		let viewModel = ShowRecoveryKeyViewModel(vault: vault)
		let showRecoveryKeyViewController = ShowRecoveryKeyViewController(viewModel: viewModel)
		showRecoveryKeyViewController.coordinator = self
		navigationController.pushViewController(showRecoveryKeyViewController, animated: false)
	}

	func showRecoveryKey(_ recoveryKey: String) {
		let passwordManagerEntry = PasswordManagerEntry.recoveryKey(vaultName: vault.vaultName, vaultUID: vault.vaultUID)
		let viewModel = RecoveryKeyViewModel(vaultName: vault.vaultName, recoveryKey: recoveryKey, passwordManagerEntry: passwordManagerEntry, doneButtonTitle: LocalizedString.getValue("common.button.done"), remindsToSave: false, canResetPassword: vault.vaultConfigType == .masterkeyFile)
		let recoveryKeyViewController = RecoveryKeyViewController(viewModel: viewModel) { [weak self] in
			self?.close()
		}
		// Replaces the password screen, which would otherwise keep the entered password.
		navigationController.setViewControllers([recoveryKeyViewController], animated: true)
	}

	func close() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}

	// MARK: - UIAdaptivePresentationControllerDelegate

	func presentationControllerDidDismiss(_: UIPresentationController) {
		parentCoordinator?.childDidFinish(self)
	}
}
