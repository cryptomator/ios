//
//  ServerLoginCoordinator.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import UIKit

/// Shows the login form of an S3, SFTP, SMB or WebDAV account in a sheet, to add the account as well as to edit it.
class ServerLoginCoordinator<Credential: Sendable>: NSObject, Coordinator, UIAdaptivePresentationControllerDelegate {
	let pendingLogin = OneShotSignal<Credential>()
	var navigationController: UINavigationController
	var childCoordinators = [Coordinator]()
	weak var parentCoordinator: Coordinator?
	private let makeViewController: (ServerLoginCoordinator) -> UIViewController

	init(navigationController: UINavigationController, makeViewController: @escaping (ServerLoginCoordinator) -> UIViewController) {
		self.navigationController = navigationController
		self.makeViewController = makeViewController
		super.init()
		navigationController.presentationController?.delegate = self
	}

	static func logIn(from viewController: UIViewController, makeViewController: @escaping (ServerLoginCoordinator) -> UIViewController) async throws -> Credential {
		let coordinator = ServerLoginCoordinator(navigationController: BaseNavigationController(), makeViewController: makeViewController)
		// Nothing else keeps it.
		defer { withExtendedLifetime(coordinator) {} }
		viewController.present(coordinator.navigationController, animated: true)
		coordinator.start()
		return try await coordinator.pendingLogin.value
	}

	func start() {
		navigationController.pushViewController(makeViewController(self), animated: false)
	}

	func authenticated(with credential: Credential) {
		pendingLogin.fulfill(credential)
		close()
	}

	func cancel() {
		pendingLogin.reject(CocoaError(.userCancelled))
		close()
	}

	private func close() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}

	// MARK: - UIAdaptivePresentationControllerDelegate

	func presentationControllerDidDismiss(_: UIPresentationController) {
		// User has canceled the login by closing the modal via swipe
		pendingLogin.reject(CocoaError(.userCancelled))
		parentCoordinator?.childDidFinish(self)
	}
}

extension ServerLoginCoordinator: S3Authenticating where Credential == S3Credential {
	/// - Parameter credential: `nil` if it is missing and has to be entered again.
	func makeEditForm(for credential: S3Credential?, ofAccountWithUID accountUID: String, displayName: String, type: S3Type) -> UIViewController {
		return makeForm(with: credential.map { S3AuthenticationViewModel(type: type, displayName: displayName, credential: $0) } ?? S3AuthenticationViewModel(repairingAccountWithUID: accountUID, type: type, displayName: displayName))
	}

	func makeForm(with viewModel: S3AuthenticationViewModel) -> UIViewController {
		let viewController = S3AuthenticationViewController(viewModel: viewModel)
		viewController.coordinator = self
		return viewController
	}
}

extension ServerLoginCoordinator: SFTPAuthenticating where Credential == SFTPCredential {
	/// - Parameter credential: `nil` if it is missing and has to be entered again.
	func makeEditForm(for credential: SFTPCredential?, ofAccountWithUID accountUID: String) -> UIViewController {
		return makeForm(with: credential.map { SFTPAuthenticationViewModel(credential: $0) } ?? SFTPAuthenticationViewModel(repairingAccountWithUID: accountUID))
	}

	func makeForm(with viewModel: SFTPAuthenticationViewModel) -> UIViewController {
		let viewController = SFTPAuthenticationViewController(viewModel: viewModel)
		viewController.coordinator = self
		return viewController
	}
}

extension ServerLoginCoordinator: SMBAuthenticating where Credential == SMBCredential {
	/// - Parameter credential: `nil` if it is missing and has to be entered again.
	func makeEditForm(for credential: SMBCredential?, ofAccountWithUID accountUID: String) -> UIViewController {
		return makeForm(with: credential.map { SMBAuthenticationViewModel(credential: $0) } ?? SMBAuthenticationViewModel(repairingAccountWithUID: accountUID))
	}

	func makeForm(with viewModel: SMBAuthenticationViewModel) -> UIViewController {
		let viewController = SMBAuthenticationViewController(viewModel: viewModel)
		viewController.coordinator = self
		return viewController
	}
}

extension ServerLoginCoordinator: WebDAVAuthenticating where Credential == WebDAVCredential {
	/// - Parameter credential: `nil` if it is missing and has to be entered again.
	func makeEditForm(for credential: WebDAVCredential?, ofAccountWithUID accountUID: String, type: WebDAVType) -> UIViewController {
		return makeForm(with: credential.map { WebDAVAuthenticationViewModel(credential: $0, type: type) } ?? WebDAVAuthenticationViewModel(repairingAccountWithUID: accountUID, type: type))
	}

	func makeForm(with viewModel: WebDAVAuthenticationViewModel) -> UIViewController {
		let viewController = WebDAVAuthenticationViewController(viewModel: viewModel)
		viewController.coordinator = self
		return viewController
	}
}
