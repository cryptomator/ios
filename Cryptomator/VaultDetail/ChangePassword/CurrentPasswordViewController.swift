//
//  CurrentPasswordViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import CryptomatorCryptoLib
import UIKit

class CurrentPasswordViewController: SinglePasswordViewController {
	weak var coordinator: (Coordinator & VaultPasswordChanging)?

	private let viewModel: CurrentPasswordViewModel

	init(viewModel: CurrentPasswordViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel, confirmButtonTitle: LocalizedString.getValue("common.button.next"))
	}

	override func confirm() {
		do {
			try viewModel.verifyPassword()
			hideIncorrectPasswordError()
			coordinator?.verifiedCurrentPassword(viewModel.password)
		} catch MasterkeyFileError.invalidPassphrase {
			showIncorrectPasswordError()
		} catch {
			coordinator?.handleError(error, for: self)
		}
	}
}
