//
//  CreateNewVaultPasswordViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 18.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit

class CreateNewVaultPasswordViewController: NewPasswordViewController<CreateNewVaultPasswordSection> {
	weak var coordinator: (Coordinator & VaultCreating)?
	private let viewModel: CreateNewVaultPasswordViewModelProtocol
	private var lastReturnButtonPressedSubscriber: AnyCancellable?

	init(viewModel: CreateNewVaultPasswordViewModelProtocol) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel, newPasswordForm: viewModel.newPasswordForm)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		let createButton = UIBarButtonItem(title: LocalizedString.getValue("common.button.create"), style: .done, target: self, action: #selector(createNewVault))
		navigationItem.rightBarButtonItem = createButton
		lastReturnButtonPressedSubscriber = viewModel.lastReturnButtonPressed.sink { [weak self] in
			self?.createNewVault()
		}
	}

	@objc func createNewVault() {
		do {
			try viewModel.newPasswordForm.validate()
		} catch {
			coordinator?.handleError(error, for: self)
			return
		}
		let hud = ProgressHUD()
		hud.showLoadingIndicator(text: LocalizedString.getValue("addVault.createNewVault.progress"), presentingViewController: self)
		Task {
			do {
				let recoveryKey = try await usePassword(progressHUD: hud) {
					try await viewModel.createNewVault()
				}
				coordinator?.showRecoveryKey(recoveryKey, forVaultWithName: viewModel.vaultName, vaultUID: viewModel.vaultUID)
			} catch {
				await handleError(error, coordinator: coordinator, progressHUD: hud)
			}
		}
	}
}

#if DEBUG
import CryptomatorCloudAccessCore
import SwiftUI

struct CreateNewVaultPasswordVC_Preview: PreviewProvider {
	static var previews: some View {
		CreateNewVaultPasswordViewController(viewModel: CreateNewVaultPasswordViewModel(vaultPath: CloudPath("/"), account: CloudProviderAccount(accountUID: "123", cloudProviderType: .webDAV(type: .custom)), vaultUID: "456")).toPreview()
	}
}
#endif
