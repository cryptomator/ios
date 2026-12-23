//
//  OpenExistingVaultPasswordViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 27.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import CryptomatorCryptoLib
import Dependencies
import UIKit

class OpenExistingVaultPasswordViewController: SinglePasswordViewController {
	weak var coordinator: (Coordinator & VaultInstalling)?

	private let viewModel: OpenExistingVaultPasswordViewModelProtocol
	@Dependency(\.passwordSaver) private var passwordSaver

	init(viewModel: OpenExistingVaultPasswordViewModelProtocol) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel, confirmButtonTitle: LocalizedString.getValue("common.button.verify"))
	}

	override func confirm() {
		let hud = ProgressHUD()
		hud.showLoadingIndicator(text: LocalizedString.getValue("addVault.openExistingVault.progress"), presentingViewController: self)
		Task {
			do {
				let password = viewModel.password
				try await viewModel.addVault()
				await hud.transformToSelfDismissingSuccess()
				await offerToSavePassword(password, as: viewModel.passwordManagerEntry, in: view.window, with: passwordSaver)
				coordinator?.showSuccessfullyAddedVault(withName: viewModel.vaultName, vaultUID: viewModel.vaultUID)
			} catch {
				await hud.dismiss(animated: true)
				handleError(error)
			}
		}
	}

	// MARK: - Internal

	private func handleError(_ error: Error) {
		if case MasterkeyFileError.invalidPassphrase = error {
			showIncorrectPasswordError()
		} else {
			coordinator?.handleError(error, for: self)
		}
	}
}

#if DEBUG
import SwiftUI

private class OpenExistingVaultMasterkeyProcessingViewModelMock: SinglePasswordViewModel, OpenExistingVaultPasswordViewModelProtocol {
	let vaultUID = ""
	let passwordManagerEntry = PasswordManagerEntry.password(vaultName: "Work", vaultID: "3F2A")

	override var passwordFooterHint: String {
		"Enter password for \"\(vaultName)\""
	}

	let vaultName = "Work"

	func addVault() async throws {}
}

struct OpenExistingVaultMasterkeyProcessingVC_Preview: PreviewProvider {
	static var previews: some View {
		OpenExistingVaultPasswordViewController(viewModel: OpenExistingVaultMasterkeyProcessingViewModelMock()).toPreview()
	}
}
#endif
