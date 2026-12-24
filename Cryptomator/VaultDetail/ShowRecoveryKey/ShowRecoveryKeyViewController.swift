//
//  ShowRecoveryKeyViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

class ShowRecoveryKeyViewController: SinglePasswordViewController {
	weak var coordinator: ShowRecoveryKeyCoordinator?

	private let viewModel: ShowRecoveryKeyViewModel
	private var hasRequestedSavedPassword = false

	init(viewModel: ShowRecoveryKeyViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel, confirmButtonTitle: LocalizedString.getValue("recoveryKey.button.show"))
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard !hasRequestedSavedPassword else {
			return
		}
		hasRequestedSavedPassword = true
		Task {
			if let savedPassword = await viewModel.getSavedPassword() {
				await showRecoveryKey(password: savedPassword)
			}
		}
	}

	@objc func cancel() {
		coordinator?.close()
	}

	override func confirm() {
		Task {
			await showRecoveryKey(password: viewModel.password)
		}
	}

	private func showRecoveryKey(password: String) async {
		await checkPassword(accountAccess: viewModel.accountAccess, coordinator: coordinator, operation: {
			try await viewModel.loadRecoveryKey(password: password)
		}, onSuccess: { recoveryKey in
			coordinator?.showRecoveryKey(recoveryKey)
		})
	}
}
