//
//  SFTPAuthenticationViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit

class SFTPAuthenticationViewController: UIViewController {
	weak var coordinator: (Coordinator & SFTPAuthenticating)?
	let viewModel: SFTPAuthenticationViewModel
	private var subscriptions = Set<AnyCancellable>()
	private var hiddenSecrets: SFTPAuthenticationViewModel.Secrets?

	init(viewModel: SFTPAuthenticationViewModel) {
		self.viewModel = viewModel
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		embedSwiftUIView(SFTPAuthenticationView(viewModel: viewModel))

		let doneButton = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(done))
		navigationItem.rightBarButtonItem = doneButton
		let cancelButton = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
		navigationItem.leftBarButtonItem = cancelButton
		title = CloudProviderType.sftp.localizedString()

		viewModel.saveDisabled.sink { disabled in
			doneButton.isEnabled = !disabled
		}.store(in: &subscriptions)

		let hud = ProgressHUD()
		viewModel.askAboutChangedVaults = { [weak self] in
			await self?.askAboutChangedVaults($0, progressHUD: hud) ?? false
		}
		viewModel.$loginState.sink { [weak self] state in
			self?.handleState(state, hud: hud)
		}.store(in: &subscriptions)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if let hiddenSecrets {
			viewModel.restoreSecrets(hiddenSecrets)
			self.hiddenSecrets = nil
		}
	}

	/// iOS offers to save whatever login the form holds when it goes away. A cancelled swipe brings the form back.
	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		hiddenSecrets = viewModel.takeSecrets()
	}

	private func handleState(_ state: SFTPLoginState, hud: ProgressHUD) {
		switch state {
		case let .error(error):
			Task {
				await handleError(error, coordinator: coordinator, progressHUD: hud)
			}
		case .authenticating:
			hud.show(text: LocalizedString.getValue("common.hud.authenticating"), presentingViewController: self)
		case let .askingForTrust(question, answer):
			Task {
				await hud.dismiss(animated: true)
				present(UIAlertController(question, answer: answer), animated: true)
			}
		case let .loggedIn(credential):
			Task {
				await hud.dismiss(animated: true)
				coordinator?.authenticated(with: credential)
			}
		case .notLoggedIn:
			break
		}
	}

	@objc func done() {
		viewModel.logIn()
	}

	@objc func cancel() {
		coordinator?.cancel()
	}
}
