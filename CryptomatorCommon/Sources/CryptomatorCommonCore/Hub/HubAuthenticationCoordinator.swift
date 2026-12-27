import AppAuthCore
import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Dependencies
import SwiftUI
import UIKit

public protocol HubAuthenticationCoordinatorDelegate: AnyObject {
	@MainActor
	func userDidCancelHubAuthentication()

	@MainActor
	func userDismissedHubAuthenticationErrorMessage()
}

public final class HubAuthenticationCoordinator: Coordinator {
	public var childCoordinators = [Coordinator]()
	public var navigationController: UINavigationController
	public weak var parent: Coordinator?

	private let vaultConfig: UnverifiedVaultConfig
	private var progressHUD: ProgressHUD?
	private let unlockHandler: HubVaultUnlockHandler
	@Dependency(\.hubAuthenticationService) var hubAuthenticator
	private weak var delegate: HubAuthenticationCoordinatorDelegate?

	public init(navigationController: UINavigationController,
	            vaultConfig: UnverifiedVaultConfig,
	            unlockHandler: HubVaultUnlockHandler,
	            parent: Coordinator?,
	            delegate: HubAuthenticationCoordinatorDelegate) {
		self.navigationController = navigationController
		self.vaultConfig = vaultConfig
		self.unlockHandler = unlockHandler
		self.parent = parent
		self.delegate = delegate
	}

	public func start() {
		guard let hubConfig = vaultConfig.allegedHubConfig else {
			handleError(HubAuthenticationViewModelError.missingHubConfig, for: navigationController, onOKTapped: { [weak self] in self?.finishAfterErrorMessage() })
			return
		}
		Task { @MainActor in
			do {
				try await checkHostTrust(hubConfig: hubConfig)
			} catch {
				// trust denied or validation failed — already handled in checkHostTrust()
				return
			}
			let authenticator = HubUserAuthenticator(hubAuthenticator: hubAuthenticator, viewController: navigationController)
			let authState: OIDAuthState
			do {
				authState = try await authenticator.authenticate(with: hubConfig)
			} catch let error as NSError where error.domain == OIDGeneralErrorDomain && error.code == OIDErrorCode.userCanceledAuthorizationFlow.rawValue {
				// do not show alert if user canceled it on purpose
				finishAfterCancel()
				return
			} catch {
				handleError(error, for: navigationController, onOKTapped: { [weak self] in self?.finishAfterErrorMessage() })
				return
			}
			let viewModel = HubAuthenticationViewModel(authState: authState,
			                                           vaultConfig: vaultConfig,
			                                           unlockHandler: unlockHandler,
			                                           delegate: self)
			await viewModel.continueToAccessCheck()
			guard !viewModel.isLoggedIn else {
				// Do not show the authentication view if the user already authenticated successfully
				return
			}
			navigationController.setNavigationBarHidden(false, animated: false)
			let viewController = HubAuthenticationViewController(viewModel: viewModel, onCancel: { [weak self] in self?.finishAfterCancel() })
			navigationController.pushViewController(viewController, animated: true)
		}
	}

	private func finishAfterCancel() {
		delegate?.userDidCancelHubAuthentication()
		parent?.childDidFinish(self)
	}

	private func finishAfterErrorMessage() {
		delegate?.userDismissedHubAuthenticationErrorMessage()
		parent?.childDidFinish(self)
	}

	@MainActor
	private func checkHostTrust(hubConfig: HubConfig) async throws {
		let settings = CryptomatorUserDefaults.shared
		let result: HubHostTrustResult
		do {
			result = try HubHostTrustValidator.validate(hubConfig: hubConfig, vaultBaseURL: getVaultBaseURL(), trustedAuthorities: settings.trustedHubAuthorities)
		} catch {
			DDLogError("Hub host trust validation failed: \(error)")
			try await rejectHostTrust(message: error.localizedDescription)
		}
		switch result {
		case .trusted:
			return
		case let .userConfirmationRequired(untrustedAuthorities):
			let approved = await showTrustHostAlert(untrustedAuthorities: untrustedAuthorities)
			if approved {
				var trusted = settings.trustedHubAuthorities
				trusted.formUnion(untrustedAuthorities)
				settings.trustedHubAuthorities = trusted
			} else {
				finishAfterCancel()
				throw CancellationError()
			}
		}
	}

	@MainActor
	private func rejectHostTrust(message: String) async throws -> Never {
		await navigationController.presentAlert(title: LocalizedString.getValue("hubAuthentication.untrustedHost.alert.title"), message: message)
		finishAfterErrorMessage()
		throw CancellationError()
	}

	private static let hubSchemePrefix = "hub+"

	private func getVaultBaseURL() throws -> URL {
		let keyId = vaultConfig.keyId ?? ""
		guard keyId.hasPrefix(Self.hubSchemePrefix), let vaultBaseURL = URL(string: keyId.deletingPrefix(Self.hubSchemePrefix)) else {
			throw HubHostTrustError.invalidURL(keyId)
		}
		return vaultBaseURL
	}

	@MainActor
	private func showTrustHostAlert(untrustedAuthorities: Set<String>) async -> Bool {
		let hostList = untrustedAuthorities.sorted().joined(separator: "\n")
		return await navigationController.presentAlert(title: LocalizedString.getValue("hubAuthentication.trustHost.alert.title"),
		                                               message: String(format: LocalizedString.getValue("hubAuthentication.trustHost.alert.message"), hostList),
		                                               buttons: [
		                                               	AlertButton(title: LocalizedString.getValue("common.button.cancel"), style: .cancel, value: false),
		                                               	AlertButton(title: LocalizedString.getValue("hubAuthentication.trustHost.alert.trustButton"), style: .default, value: true)
		                                               ]) ?? false
	}

	private func showProgressHUD() {
		assert(progressHUD == nil, "showProgressHUD called although one is already shown")
		progressHUD = ProgressHUD()
		progressHUD?.show(text: nil, presentingViewController: navigationController)
	}

	private func hideProgressHUD() async {
		guard let progressHUD else {
			return
		}
		await progressHUD.dismiss(animated: true)
		self.progressHUD = nil
	}
}

extension HubAuthenticationCoordinator: HubAuthenticationViewModelDelegate {
	public func hubAuthenticationViewModelWantsToShowLoadingIndicator() {
		showProgressHUD()
	}

	public func hubAuthenticationViewModelWantsToHideLoadingIndicator() async {
		await hideProgressHUD()
	}

	public func hubAuthenticationViewModelWantsToShowNeedsAccountInitAlert(profileURL: URL) {
		let alertController = UIAlertController(title: LocalizedString.getValue("hubAuthentication.requireAccountInit.alert.title"),
		                                        message: LocalizedString.getValue("hubAuthentication.requireAccountInit.alert.message"),
		                                        preferredStyle: .alert)

		alertController.addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel))
		let goToProfileAction = UIAlertAction(title: LocalizedString.getValue("hubAuthentication.requireAccountInit.alert.actionButton"),
		                                      style: .default,
		                                      handler: { _ in UIApplication.shared.open(profileURL) })
		alertController.addAction(goToProfileAction)

		navigationController.present(alertController, animated: true)
	}
}
