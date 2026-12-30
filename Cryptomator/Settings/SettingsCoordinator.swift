//
//  SettingsCoordinator.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 04.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import StoreKit
import UIKit

class SettingsCoordinator: NSObject, SheetCoordinator, UIAdaptivePresentationControllerDelegate {
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController
	weak var parentCoordinator: MainCoordinator?

	init(navigationController: UINavigationController) {
		self.navigationController = navigationController
		super.init()
		navigationController.presentationController?.delegate = self
	}

	func start() {
		let settingsViewController = SettingsViewController(viewModel: SettingsViewModel())
		settingsViewController.coordinator = self
		navigationController.pushViewController(settingsViewController, animated: false)
	}

	func showAbout() {
		let child = AboutCoordinator(navigationController: navigationController)
		childCoordinators.append(child)
		child.start()
	}

	func sendLogFile(sourceView: UIView) throws {
		let logsDirectoryURL = URL(fileURLWithPath: DDFileLogger.sharedInstance.logFileManager.logsDirectory)
		let zippedLogsURL = try SettingsCoordinator.makeLogArchive(from: logsDirectoryURL)
		let activityController = UIActivityViewController(activityItems: [zippedLogsURL], applicationActivities: nil)
		activityController.completionWithItemsHandler = { _, _, _, _ -> Void in
			try? FileManager.default.removeItem(at: zippedLogsURL.deletingLastPathComponent())
		}
		activityController.popoverPresentationController?.sourceView = sourceView
		activityController.popoverPresentationController?.sourceRect = sourceView.bounds
		navigationController.present(activityController, animated: true)
	}

	static func makeLogArchive(from logsDirectoryURL: URL, scratchRoot: URL = FileManager.default.temporaryDirectory) throws -> URL {
		let tmpDirURL = try AppTemporaryDirectory.makeScratchFolder(in: scratchRoot)
		let zippedLogsURL = tmpDirURL.appendingPathComponent("Logs.zip", isDirectory: false)
		do {
			try logsDirectoryURL.zipFolder(toFileAt: zippedLogsURL)
		} catch {
			try? FileManager.default.removeItem(at: tmpDirURL)
			throw error
		}
		return zippedLogsURL
	}

	func showTrustedHubHosts() {
		let viewModel = TrustedHubHostsViewModel()
		let viewController = TrustedHubHostsViewController(viewModel: viewModel)
		navigationController.pushViewController(viewController, animated: true)
	}

	func showCloudServices() {
		let cloudServices = ChooseCloudViewModel.builtInClouds.filter {
			if case .localFileSystem = $0 {
				return false
			}
			return true
		}
		let viewModel = ChooseCloudViewModel(builtInClouds: cloudServices, questionHeader: nil)
		let chooseCloudVC = ChooseCloudViewController(viewModel: viewModel)
		chooseCloudVC.title = LocalizedString.getValue("settings.cloudServices")
		chooseCloudVC.coordinator = self
		chooseCloudVC.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
		navigationController.pushViewController(chooseCloudVC, animated: true)
	}

	func openContact() {
		if let contactURL = URL(string: "https://cryptomator.org/contact/") {
			UIApplication.shared.open(contactURL)
		}
	}

	func openRateApp() {
		if let rateAppURL = URL(string: "https://apps.apple.com/app/cryptomator-2/id1560822163?action=write-review") {
			UIApplication.shared.open(rateAppURL)
		}
	}

	func openShortcutsGuide() {
		if let shortcutsGuideURL = URL(string: "https://docs.cryptomator.org/ios/shortcuts-guide/") {
			UIApplication.shared.open(shortcutsGuideURL)
		}
	}

	func showUnlockFullVersion() {
		let child = SettingsPurchaseCoordinator(navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}

	func showRestoreResult(_ result: RestoreTransactionsResult) async {
		let eligibleForUpgrade = UpgradeChecker.shared.isEligibleForUpgrade()
		let presentingViewController = await navigationController.settledPresentingViewController()
		let wasAnswered = await PurchaseAlert.showForRestoreResult(result, eligibleForUpgrade: eligibleForUpgrade, onContactSupport: openContact, on: presentingViewController)
		if wasAnswered, result == .noRestorablePurchases, eligibleForUpgrade {
			showUnlockFullVersion()
		}
	}

	func showUpgradeToLifetime() {
		let child = SettingsLifetimeUpgradeCoordinator(navigationController: navigationController)
		childCoordinators.append(child)
		child.start()
	}

	func showManageSubscriptions() {
		if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
			Task {
				do {
					try await AppStore.showManageSubscriptions(in: scene)
				} catch {
					handleError(error, for: navigationController)
				}
			}
		} else {
			showExternalManageSubscriptions()
		}
	}

	private func showExternalManageSubscriptions() {
		if let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions") {
			UIApplication.shared.open(manageSubscriptionsURL)
		}
	}

	@objc func close() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}

	// MARK: - UIAdaptivePresentationControllerDelegate

	func presentationControllerDidDismiss(_: UIPresentationController) {
		parentCoordinator?.childDidFinish(self)
	}
}

extension SettingsCoordinator: CloudChoosing {
	func showAccountList(for cloudProviderType: CloudProviderType) {
		let viewModel = AccountListViewModel(with: cloudProviderType)
		let accountListVC = AccountListViewController(with: viewModel)
		accountListVC.coordinator = self
		navigationController.pushViewController(accountListVC, animated: true)
	}
}

extension SettingsCoordinator: AccountListing, DefaultAccountReauthenticationBehavior, DefaultServerKeyCheckBehavior, DefaultShowEditAccountBehavior {
	func showAddAccount(for cloudProviderType: CloudProviderType, from viewController: UIViewController) {
		let authenticator = CloudAuthenticator(accountManager: CloudProviderAccountDBManager.shared)
		Task {
			do {
				_ = try await authenticator.authenticate(cloudProviderType, from: viewController)
			} catch CocoaError.userCancelled {
				return
			} catch {
				handleError(error, for: navigationController)
			}
		}
	}

	func selectedAccount(_ account: AccountInfo) {}

	func selectedAccountRequiringSignIn(_ account: AccountInfo) {
		showReauthenticationAlert(for: account.cloudProviderAccount)
	}
}

private class SettingsPurchaseCoordinator: PurchaseCoordinator, PoppingCloseCoordinator {
	let oldTopViewController: UIViewController?
	weak var parentCoordinator: SettingsCoordinator?

	override init(navigationController: UINavigationController) {
		self.oldTopViewController = navigationController.topViewController
		super.init(navigationController: navigationController)
	}

	override func getUpgradeCoordinator() -> PurchaseCoordinator {
		return self
	}

	override func close() {
		popToOldTopViewController()
	}

	@objc override func doneButtonTapped() {
		parentCoordinator?.close()
	}
}

private class SettingsLifetimeUpgradeCoordinator: PurchaseCoordinator, PoppingCloseCoordinator {
	let oldTopViewController: UIViewController?

	override init(navigationController: UINavigationController) {
		self.oldTopViewController = navigationController.topViewController
		super.init(navigationController: navigationController)
	}

	override func start() {
		let viewController = IAPViewController(viewModel: LifetimeUpgradeViewModel())
		viewController.coordinator = self
		viewController.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneButtonTapped))
		navigationController.pushViewController(viewController, animated: true)
	}

	override func getUpgradeCoordinator() -> PurchaseCoordinator {
		return self
	}

	override func close() {
		popToOldTopViewController()
	}

	@objc override func doneButtonTapped() {
		close()
	}
}
