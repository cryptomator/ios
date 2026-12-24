//
//  WebDAVCredentialCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 23.08.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import UIKit

class WebDAVCredentialCoordinator: NSObject, Coordinator, WebDAVAuthenticating, UIAdaptivePresentationControllerDelegate {
	var navigationController: UINavigationController
	lazy var childCoordinators = [Coordinator]()
	weak var parentCoordinator: Coordinator?
	private let viewModel: WebDAVAuthenticationViewModel

	convenience init(credential: WebDAVCredential, type: WebDAVType, navigationController: UINavigationController) {
		self.init(viewModel: WebDAVAuthenticationViewModel(credential: credential, type: type), navigationController: navigationController)
	}

	convenience init(repairingAccountWithUID accountUID: String, type: WebDAVType, navigationController: UINavigationController) {
		self.init(viewModel: WebDAVAuthenticationViewModel(repairingAccountWithUID: accountUID, type: type), navigationController: navigationController)
	}

	private init(viewModel: WebDAVAuthenticationViewModel, navigationController: UINavigationController) {
		self.viewModel = viewModel
		self.navigationController = navigationController
		super.init()
		navigationController.presentationController?.delegate = self
	}

	func start() {
		let viewController = WebDAVAuthenticationViewController(viewModel: viewModel)
		viewController.coordinator = self
		navigationController.pushViewController(viewController, animated: false)
	}

	func authenticated(with credential: WebDAVCredential) {
		close()
	}

	func cancel() {
		close()
	}

	private func close() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}

	// MARK: - UIAdaptivePresentationControllerDelegate

	func presentationControllerDidDismiss(_: UIPresentationController) {
		parentCoordinator?.childDidFinish(self)
	}
}
