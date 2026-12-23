//
//  CurrentPasswordViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

class CurrentPasswordViewController: SinglePasswordViewController {
	weak var coordinator: (Coordinator & VaultPasswordChanging)?

	private let viewModel: CurrentPasswordViewModel

	init(viewModel: CurrentPasswordViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel, confirmButtonTitle: LocalizedString.getValue("common.button.next"))
	}

	override func confirm() {
		let password = viewModel.password
		Task {
			await checkPassword(accountAccess: viewModel.accountAccess, coordinator: coordinator, operation: {
				try await viewModel.verifyPassword(password)
			}, onSuccess: {
				coordinator?.verifiedCurrentPassword(password)
			})
		}
	}
}
