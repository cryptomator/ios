//
//  S3AuthenticationViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 28.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit

class S3AuthenticationViewController: UIViewController {
	weak var coordinator: (Coordinator & S3Authenticating)?
	let viewModel: S3AuthenticationViewModel
	private var subscriptions = Set<AnyCancellable>()
	private var hiddenSecretKey: String?

	init(viewModel: S3AuthenticationViewModel) {
		self.viewModel = viewModel
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		embedSwiftUIView(S3AuthenticationView(viewModel: viewModel))

		let doneButton = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(done))
		navigationItem.rightBarButtonItem = doneButton
		let cancelButton = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
		navigationItem.leftBarButtonItem = cancelButton
		title = viewModel.title

		viewModel.saveDisabled.sink { disabled in
			doneButton.isEnabled = !disabled
		}.store(in: &subscriptions)

		let hud = ProgressHUD()
		viewModel.askAboutChangedVaults = { [weak self] in
			await self?.askAboutChangedVaults($0, progressHUD: hud) ?? false
		}
		viewModel.$loginState.sink { [weak self] state in
			switch state {
			case let .error(error):
				Task {
					await self?.handleError(error, coordinator: self?.coordinator, progressHUD: hud)
				}
			case .verifyingCredentials:
				guard let self = self else { return }
				hud.show(text: LocalizedString.getValue("common.hud.authenticating"), presentingViewController: self)
			case let .loggedIn(credential):
				Task {
					await hud.dismiss(animated: true)
					self?.coordinator?.authenticated(with: credential)
				}
			case .notLoggedIn:
				break
			}
		}.store(in: &subscriptions)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if let hiddenSecretKey {
			viewModel.secretKey = hiddenSecretKey
			self.hiddenSecretKey = nil
		}
	}

	/// iOS offers to save whatever login the form holds when it goes away. A cancelled swipe brings the form back.
	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		hiddenSecretKey = viewModel.secretKey
		viewModel.secretKey = ""
	}

	@objc func done() {
		viewModel.saveS3Credential()
	}

	@objc func cancel() {
		coordinator?.cancel()
	}
}
