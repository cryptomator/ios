//
//  ShowRecoveryKeyViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import CryptomatorCryptoLib
import UIKit

class ShowRecoveryKeyViewController: SingleSectionStaticUITableViewController {
	weak var coordinator: ShowRecoveryKeyCoordinator?
	lazy var showButton: UIBarButtonItem = {
		let button = UIBarButtonItem(title: LocalizedString.getValue("recoveryKey.button.show"), style: .done, target: self, action: #selector(showRecoveryKeyWithEnteredPassword))
		button.isEnabled = false
		return button
	}()

	private let viewModel: ShowRecoveryKeyViewModel
	private var hasRequestedSavedPassword = false
	private lazy var subscribers = Set<AnyCancellable>()

	init(viewModel: ShowRecoveryKeyViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
		navigationItem.rightBarButtonItem = showButton
		viewModel.enableShowButton.sink { [weak self] isEnabled in
			self?.showButton.isEnabled = isEnabled
		}.store(in: &subscribers)
		viewModel.lastReturnButtonPressed.sink { [weak self] in
			self?.showRecoveryKeyWithEnteredPassword()
		}.store(in: &subscribers)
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

	@objc func showRecoveryKeyWithEnteredPassword() {
		Task {
			await showRecoveryKey(password: viewModel.password)
		}
	}

	private func showRecoveryKey(password: String) async {
		viewModel.showsIncorrectPasswordError = false
		tableView.hideIncorrectPasswordFooter()
		let hud = ProgressHUD()
		hud.showLoadingIndicator(text: nil, presentingViewController: self)
		do {
			let recoveryKey = try await viewModel.loadRecoveryKey(password: password)
			await hud.dismiss(animated: true)
			coordinator?.showRecoveryKey(recoveryKey)
		} catch MasterkeyFileError.invalidPassphrase {
			await hud.dismiss(animated: true)
			viewModel.showsIncorrectPasswordError = true
			tableView.showIncorrectPasswordFooter()
			viewModel.focusPassword()
		} catch where error.isUnauthorizedError {
			await hud.dismiss(animated: true)
			let alert = viewModel.accountAccessDeniedAlert
			await presentAlert(title: alert.title, message: alert.message)
		} catch {
			await handleError(error, coordinator: coordinator, progressHUD: hud)
		}
	}

	override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
		return tableView.dequeuePasswordFooterView(hint: viewModel.passwordFooterHint, showsIncorrectPasswordError: viewModel.showsIncorrectPasswordError)
	}
}
