//
//  FileProviderCoordinator.swift
//  FileProviderExtensionUI
//
//  Created by Philipp Schmid on 29.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommon
import CryptomatorCommonCore
import CryptomatorFileProvider
import Dependencies
import FileProviderUI
import UIKit

class FileProviderCoordinator: Coordinator {
	lazy var childCoordinators = [Coordinator]()
	lazy var navigationController: UINavigationController = {
		let appearance = UINavigationBarAppearance()
		appearance.configureWithOpaqueBackground()
		appearance.backgroundColor = .cryptomatorPrimary
		appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
		let navigationController = UINavigationController()
		navigationController.navigationBar.standardAppearance = appearance
		navigationController.navigationBar.scrollEdgeAppearance = appearance
		navigationController.navigationBar.tintColor = .white
		addViewControllerAsChildToHost(navigationController)
		return navigationController
	}()

	private let extensionContext: FPUIActionExtensionContext
	private weak var hostViewController: UIViewController?
	/// Set when an unlock starts or `VaultAccessErrorViewController` opens, and never cleared. Thus it is nil only for an error that precedes both.
	private var authenticatingDomain: NSFileProviderDomain?
	private let signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager()
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	init(extensionContext: FPUIActionExtensionContext, hostViewController: UIViewController) {
		self.extensionContext = extensionContext
		self.hostViewController = hostViewController
	}

	func endRequest(_ ending: UnlockRequestEnding) {
		// iOS keeps the process, and a cached SMB or SFTP provider would keep its connection to the server open with it.
		if let authenticatingDomain {
			VaultDBManager.shared.providerShouldUpdate(forVaultUID: authenticatingDomain.identifier.rawValue)
		}
		if ending.reloadsVault {
			extensionContext.completeRequest()
		} else {
			extensionContext.cancelRequest(withError: NSError(domain: FPUIErrorDomain, code: Int(FPUIExtensionErrorCode.userCancelled.rawValue), userInfo: nil))
		}
	}

	func start() {}

	func startWith(error: Error) {
		let error = error as NSError
		let userInfo = error.userInfo
		guard let internalError = userInfo[NSUnderlyingErrorKey] as? Error, let domainName = userInfo[VaultNameErrorKey] as? String, let pathRelativeToDocumentStorage = userInfo[PathRelativeToDocumentStorageErrorKey] as? String, let domainIdentifier = userInfo[DomainIdentifierErrorKey] as? NSFileProviderDomainIdentifier else {
			showOnboarding()
			return
		}
		let vaultName = VaultAccountDBManager.shared.currentVaultName(forVaultUID: domainIdentifier.rawValue, domainName: domainName)
		let domain = NSFileProviderDomain(identifier: domainIdentifier, displayName: vaultName, pathRelativeToDocumentStorage: pathRelativeToDocumentStorage)
		Task {
			switch await fileProviderConnector.maintenanceState(domainIdentifier: domainIdentifier) {
			case .enabled:
				showOperationRunningScreen(for: domain)
			case .unavailable where internalError.isOperationRunningError:
				showOperationRunningScreen(for: domain)
			case .disabled, .unavailable:
				handle(internalError, for: domain)
			}
		}
	}

	private func showOperationRunningScreen(for domain: NSFileProviderDomain) {
		authenticatingDomain = domain
		showVaultAccessErrorScreen(vaultName: domain.displayName, reason: .operationRunning)
	}

	private func handle(_ internalError: Error, for domain: NSFileProviderDomain) {
		let vaultUID = domain.identifier.rawValue
		// The unlock opens a database again that couldn't be opened.
		let state = VaultAccessScreen.State(needsUnlock: internalError is UnlockError || (internalError as NSError).domain == VaultDatabaseError.errorDomain,
		                                    credentialMissing: VaultDBManager.shared.credentialMissing(forVaultUID: vaultUID),
		                                    relinkNeed: VaultDBManager.shared.relinkNeed(forVaultUID: vaultUID),
		                                    serverKeyChanged: signInStatusManager.isServerKeyChanged(forVaultUID: vaultUID),
		                                    signInRequired: signInStatusManager.isSignInRequired(forVaultUID: vaultUID))
		switch VaultAccessScreen(error: internalError, state: state) {
		case let .accessError(reason):
			authenticatingDomain = domain
			showVaultAccessErrorScreen(vaultName: domain.displayName, reason: reason)
		case .unlock:
			startAuthentication(for: domain, unlockError: internalError as? UnlockError ?? .defaultLock)
		case .message:
			reportError(internalError)
		case .onboarding:
			showOnboarding()
		}
	}

	func handleError(_ error: Error, for viewController: UIViewController) {
		showError(error, for: viewController, onOKTapped: nil)
	}

	func completeUnlock() {
		#if !ALWAYS_PREMIUM
		guard SalePromo.shared.shouldShowDecember2026UnlockPromo() else {
			endRequest(.unlocked)
			return
		}
		CryptomatorUserDefaults.shared.december2026UnlockPromoShown = true
		showSalePromoAlert()
		#else
		endRequest(.unlocked)
		#endif
	}

	// MARK: - Onboarding

	func showOnboarding() {
		let onboardingVC = OnboardingViewController()
		onboardingVC.coordinator = self
		navigationController.pushViewController(onboardingVC, animated: false)
	}

	private func showVaultAccessErrorScreen(vaultName: String, reason: VaultAccessErrorReason) {
		let vaultAccessErrorVC = VaultAccessErrorViewController(vaultName: vaultName, reason: reason)
		vaultAccessErrorVC.coordinator = self
		// The Hub login hides it, and the screen's Cancel button is in it.
		navigationController.setNavigationBarHidden(false, animated: false)
		navigationController.pushViewController(vaultAccessErrorVC, animated: true)
	}

	func openCryptomatorApp() {
		open(URL(string: "cryptomator:")!, onFailure: { [weak self] in
			self?.endRequest(.canceled)
		})
	}

	func showSalePromoAlert() {
		guard let hostViewController = hostViewController else {
			endRequest(.unlocked)
			return
		}
		let title = "\(SalePromo.december2026Emoji) December Sale!"
		let message = "For a limited time, Lifetime License is \(SalePromo.december2026Discount)!"
		let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
		alertController.addAction(UIAlertAction(title: "Learn More", style: .default) { [weak self] _ in
			guard let self = self else { return }
			self.open(URL(string: "cryptomator://purchase")!, onFailure: { [weak self] in
				self?.endRequest(.unlocked)
			})
		})
		alertController.addAction(UIAlertAction(title: "Not Now", style: .cancel) { [weak self] _ in
			self?.endRequest(.unlocked)
		})
		hostViewController.present(alertController, animated: true)
	}

	// MARK: - Vault Unlock

	func startAuthentication(for domain: NSFileProviderDomain, unlockError: UnlockError) {
		authenticatingDomain = domain
		VaultDBManager.shared.providerShouldUpdate(forVaultUID: domain.identifier.rawValue)
		let viewModel = UnlockVaultViewModel(domain: domain, wrongBiometricalPassword: unlockError == .biometricalUnlockWrongPassword)
		if unlockError == .defaultLock, viewModel.canQuickUnlock {
			performQuickUnlock(viewModel: viewModel, domain: domain)
		} else {
			showManualLogin(for: domain, unlockError: unlockError)
		}
	}

	/**
	 Performs a quick unlock, i.e. biometric authentication gets triggered immediately.

	 The manual unlock screen is shown when the user picks "Enter password" after repeated biometric failures. It is also shown when biometric authentication is unavailable on the device. A vault that was converted to a Hub vault leads to the Hub sign-in instead.

	 A canceled or failed biometric authentication ends the request without a message. So does a wrong saved password, because Files explains it. Every other error, e.g. an expired cloud session, is shown first, because the quick unlock leaves the user with nothing else on screen.
	 */
	func performQuickUnlock(viewModel: UnlockVaultViewModel, domain: NSFileProviderDomain) {
		Task {
			do {
				try await viewModel.biometricalUnlock()
				completeUnlock()
			} catch {
				switch QuickUnlockFailure(error: error) {
				case .fallBackToPassword, .signInToHub:
					showManualLogin(for: domain, unlockError: .defaultLock)
				case .dismiss, .wrongSavedPassword:
					endRequest(.biometricUnlockDeclined)
				case .report:
					reportError(error)
				}
			}
		}
	}

	func showManualLogin(for domain: NSFileProviderDomain, unlockError: UnlockError) {
		let vaultUID = domain.identifier.rawValue
		let vaultCache = VaultDBCache()
		let vaultAccount: VaultAccount
		let provider: CloudProvider
		do {
			vaultAccount = try VaultAccountDBManager.shared.getAccount(with: vaultUID)
			provider = try LocalizedCloudProviderDecorator(delegate: CloudProviderDBManager.shared.getProvider(with: vaultAccount.delegateAccountUID))
		} catch {
			reportError(error)
			return
		}
		Task {
			do {
				try await vaultCache.refreshVaultCacheIfReachable(for: vaultAccount, with: provider)
				if let need = VaultDBManager.shared.relinkNeed(forVaultUID: vaultUID) {
					showVaultAccessErrorScreen(vaultName: domain.displayName, reason: .relinkNeeded(need))
					return
				}
				let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
				if let vaultConfigToken = cachedVault.vaultConfigToken {
					let unverifiedVaultConfig = try UnverifiedVaultConfig.parse(vaultConfigToken)
					switch VaultConfigHelper.getType(for: unverifiedVaultConfig) {
					case .hub:
						showHubLoginScreen(vaultConfig: unverifiedVaultConfig, domain: domain)
					case .masterkeyFile:
						let viewModel = UnlockVaultViewModel(domain: domain, wrongBiometricalPassword: unlockError == .biometricalUnlockWrongPassword)
						showManualPasswordScreen(viewModel: viewModel)
					case .unknown:
						throw VaultProviderFactoryError.unsupportedVaultConfig
					}
				} else {
					let viewModel = UnlockVaultViewModel(domain: domain, wrongBiometricalPassword: unlockError == .biometricalUnlockWrongPassword)
					showManualPasswordScreen(viewModel: viewModel)
				}
			} catch {
				reportError(error)
			}
		}
	}

	/// The Hub login hides the navigation bar and starts with an alert, which would otherwise appear above the password screen.
	func replacePasswordScreenWithHubSignIn() {
		guard let authenticatingDomain else {
			return
		}
		navigationController.setViewControllers([], animated: false)
		showManualLogin(for: authenticatingDomain, unlockError: .defaultLock)
	}

	func showHubLoginScreen(vaultConfig: UnverifiedVaultConfig, domain: NSFileProviderDomain) {
		let child = HubXPCLoginCoordinator(navigationController: navigationController,
		                                   domain: domain,
		                                   vaultConfig: vaultConfig,
		                                   onUnlocked: { [weak self] in self?.endRequest(.unlocked) },
		                                   onUnlockFailed: { [weak self] error in self?.reportError(error) },
		                                   onCanceled: { [weak self] in self?.endRequest(.canceled) })
		childCoordinators.append(child)
		child.start()
	}

	func showManualPasswordScreen(viewModel: UnlockVaultViewModel) {
		let unlockVaultVC = UnlockVaultViewController(viewModel: viewModel)
		unlockVaultVC.coordinator = self
		navigationController.pushViewController(unlockVaultVC, animated: false)
	}

	// MARK: - Internal

	private func addViewControllerAsChildToHost(_ viewController: UIViewController) {
		guard let hostViewController = hostViewController else {
			return
		}
		hostViewController.addChild(viewController)
		hostViewController.view.addSubview(viewController.view)
		viewController.didMove(toParent: hostViewController)
	}

	/**
	 Opens a URL, which sends the user out of the extension.

	 The user leaves the extension, thus a successful open cancels the request. A failed open keeps the user here, thus the caller decides how the request ends.
	 */
	private func open(_ url: URL, onFailure: @escaping () -> Void) {
		Task {
			if await extensionContext.open(url) {
				endRequest(.canceled)
			} else {
				DDLogError("Opening the app failed")
				onFailure()
			}
		}
	}

	/**
	 Shows an error that stops the unlock. The alert has to end the request, because there may be nothing else on screen, and the user cannot leave an empty sheet.
	 */
	private func reportError(_ error: Error) {
		guard let hostViewController = hostViewController else {
			DDLogError("Error: \(error)")
			endRequest(.canceled)
			return
		}
		showError(error, for: hostViewController, onOKTapped: { [weak self] in
			self?.endRequest(.canceled)
		})
	}

	/**
	 Without `authenticatingDomain`, `VaultAccessErrorViewController` has no vault name to show, thus the error falls back to the alert.

	 `onOKTapped` applies to the alert only. `VaultAccessErrorViewController` ends the request through its own actions, thus it ignores the callback.
	 */
	private func showError(_ error: Error, for viewController: UIViewController, onOKTapped: (() -> Void)?) {
		guard let authenticatingDomain else {
			handleError(error, for: viewController, onOKTapped: onOKTapped)
			return
		}
		let vaultName = authenticatingDomain.displayName
		if error.isUnauthorizedError {
			DDLogError("Error: \(error)")
			signInStatusManager.markSignInRequired(forVaultUID: authenticatingDomain.identifier.rawValue)
			showVaultAccessErrorScreen(vaultName: vaultName, reason: .unauthorized)
		} else if error.isServerKeyChangedError {
			DDLogError("Error: \(error)")
			signInStatusManager.markServerKeyChanged(forVaultUID: authenticatingDomain.identifier.rawValue)
			showVaultAccessErrorScreen(vaultName: vaultName, reason: .serverKeyChanged)
		} else if let relinkNeed = error.relinkNeed {
			DDLogError("Error: \(error)")
			showVaultAccessErrorScreen(vaultName: vaultName, reason: .relinkNeeded(relinkNeed))
		} else if error.isOperationRunningError {
			DDLogError("Error: \(error)")
			showVaultAccessErrorScreen(vaultName: vaultName, reason: .operationRunning)
		} else {
			handleError(error, for: viewController, onOKTapped: onOKTapped)
		}
	}
}
