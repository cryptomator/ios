//
//  WebDAVAuthenticationViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 06.04.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

class WebDAVAuthenticationViewController: UIViewController {
	weak var coordinator: (Coordinator & WebDAVAuthenticating)?
	let viewModel: WebDAVAuthenticationViewModel
	private var cancellables = Set<AnyCancellable>()
	private var hud: ProgressHUD?
	private var hiddenPassword: String?

	init(viewModel: WebDAVAuthenticationViewModel) {
		self.viewModel = viewModel
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	@MainActor dynamic required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		embedSwiftUIView(WebDAVAuthentication(viewModel: viewModel))

		title = viewModel.title
		let cancelButton = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
		navigationItem.leftBarButtonItem = cancelButton
		let doneButton = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(done))
		navigationItem.rightBarButtonItem = doneButton
		viewModel.askAboutChangedVaults = { [weak self] in
			guard let self, let hud else {
				return false
			}
			return await askAboutChangedVaults($0, progressHUD: hud)
		}
		viewModel.$state.sink { [weak self] state in
			self?.handleState(state)
		}.store(in: &cancellables)
		viewModel.saveButtonIsEnabled.sink { saveButtonIsEnabled in
			doneButton.isEnabled = saveButtonIsEnabled
		}.store(in: &cancellables)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		if let hiddenPassword {
			viewModel.password = hiddenPassword
			self.hiddenPassword = nil
		}
	}

	/// iOS offers to save whatever login the form holds when it goes away. A cancelled swipe brings the form back.
	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		hiddenPassword = viewModel.password
		viewModel.password = ""
	}

	@objc func done() {
		viewModel.saveAccount()
	}

	func handleState(_ state: WebDAVAuthenticationViewModel.State) {
		switch state {
		case .authenticating:
			showHUD()
		case let .error(error):
			handleError(error)
		case let .authenticated(credential):
			Task {
				await hud?.transformToSelfDismissingSuccess()
				coordinator?.authenticated(with: credential)
			}
		case .insecureConnectionNotAllowed:
			showInsecureConnectionAlert()
		case let .wrongWebDAVPath(suggestedURL: suggestedURL, productName: productName):
			showWrongWebDAVPathAlert(suggestedURL: suggestedURL, productName: productName)
		case let .untrustedCertificate(certificate: certificate, url: url):
			showUntrustedCertificateAlert(certificate: certificate, url: url)
		case .initial:
			break
		}
	}

	func handleError(_ error: Error) {
		Task {
			await hud?.dismiss(animated: true)
			coordinator?.handleError(error, for: self)
		}
	}

	func showHUD() {
		hud = ProgressHUD()
		hud?.show(text: LocalizedString.getValue("common.hud.authenticating"), presentingViewController: self)
	}

	private func showUntrustedCertificateAlert(certificate: TLSCertificate, url: URL) {
		Task { [weak self] in
			await self?.hud?.dismiss(animated: true)
			let message = String(format: LocalizedString.getValue("untrustedTLSCertificate.message"), url.absoluteString, certificate.fingerprint)
			let alertController = UIAlertController(title: LocalizedString.getValue("untrustedTLSCertificate.title"),
			                                        message: message,
			                                        preferredStyle: .alert)
			let addAction = UIAlertAction(title: LocalizedString.getValue("untrustedTLSCertificate.add"),
			                              style: .default,
			                              handler: { _ in self?.viewModel.saveAccountWithCertificate() })
			alertController.addAction(addAction)
			alertController.addAction(UIAlertAction(title: LocalizedString.getValue("untrustedTLSCertificate.dismiss"), style: .cancel))
			self?.present(alertController, animated: true)
		}
	}

	private func showInsecureConnectionAlert() {
		Task { [weak self] in
			await self?.hud?.dismiss(animated: true)
			let alertController = UIAlertController(title: LocalizedString.getValue("webDAVAuthentication.httpConnection.alert.title"),
			                                        message: LocalizedString.getValue("webDAVAuthentication.httpConnection.alert.message"),
			                                        preferredStyle: .alert)
			let changeToHTTPSAction = UIAlertAction(title: LocalizedString.getValue("webDAVAuthentication.httpConnection.change"), style: .default, handler: { _ in
				self?.viewModel.saveAccountWithTransformedURL()
			})

			alertController.addAction(changeToHTTPSAction)
			alertController.preferredAction = changeToHTTPSAction
			alertController.addAction(UIAlertAction(title: LocalizedString.getValue("webDAVAuthentication.httpConnection.continue"), style: .destructive, handler: { _ in
				self?.viewModel.saveAccountWithInsecureConnection()
			}))
			self?.present(alertController, animated: true)
		}
	}

	private func showWrongWebDAVPathAlert(suggestedURL: URL, productName: String) {
		Task { [weak self] in
			await self?.hud?.dismiss(animated: true)
			let alertController = UIAlertController(title: LocalizedString.getValue("webDAVAuthentication.wrongPath.alert.title"),
			                                        message: String(format: LocalizedString.getValue("webDAVAuthentication.wrongPath.alert.message"), productName),
			                                        preferredStyle: .alert)
			let retryAction = UIAlertAction(title: String(format: LocalizedString.getValue("webDAVAuthentication.wrongPath.alert.retry"), suggestedURL.absoluteString), style: .default, handler: { _ in
				self?.viewModel.saveAccountWithSuggestedURL()
			})
			alertController.addAction(retryAction)
			alertController.preferredAction = retryAction
			alertController.addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel))
			self?.present(alertController, animated: true)
		}
	}

	@objc func cancel() {
		coordinator?.cancel()
	}
}

#if DEBUG
import CryptomatorCloudAccessCore
import SwiftUI

struct WebDAVAuthenticationVCPreview: PreviewProvider {
	static var previews: some View {
		WebDAVAuthenticationViewController(viewModel: .init()).toPreview()
	}
}
#endif
