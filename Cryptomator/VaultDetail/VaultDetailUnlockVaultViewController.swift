//
//  VaultDetailUnlockVaultViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 04.08.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import CryptomatorCryptoLib
import UIKit

class VaultDetailUnlockVaultViewController: SinglePasswordViewController {
	weak var coordinator: (Coordinator & VaultPasswordVerifying)?

	private let viewModel: VaultDetailUnlockVaultViewModel

	init(viewModel: VaultDetailUnlockVaultViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel, confirmButtonTitle: LocalizedString.getValue("common.button.enable"))
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
	}

	@objc func cancel() {
		coordinator?.cancel()
	}

	override func confirm() {
		do {
			try viewModel.unlockVault()
			coordinator?.verifiedVaultPassword()
		} catch MasterkeyFileError.invalidPassphrase {
			showIncorrectPasswordError()
		} catch {
			coordinator?.handleError(error, for: self)
		}
	}
}
