//
//  PurchaseCoordinator.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 08.09.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Foundation
import StoreKit
import UIKit

class PurchaseCoordinator: NSObject, Coordinator {
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController

	init(navigationController: UINavigationController) {
		self.navigationController = navigationController
		super.init()
	}

	func start() {
		let purchaseViewController = PurchaseViewController(viewModel: PurchaseViewModel())
		purchaseViewController.coordinator = self
		purchaseViewController.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneButtonTapped))
		navigationController.pushViewController(purchaseViewController, animated: true)
	}

	func showUpgrade(onAlertDismiss execute: (() -> Void)? = nil) {
		if UpgradeChecker.shared.isEligibleForUpgrade() {
			let upgradeViewController = IAPViewController(viewModel: UpgradeViewModel())
			upgradeViewController.coordinator = getUpgradeCoordinator()
			upgradeViewController.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneButtonTapped))
			navigationController.pushViewController(upgradeViewController, animated: true)
		} else if UIApplication.shared.canOpenURL(UpgradeChecker.upgradeURL) {
			UIApplication.shared.open(UpgradeChecker.upgradeURL)
		} else {
			showUpgradeFailedAlert(onAlertDismiss: execute)
		}
	}

	func freeTrialStarted(expirationDate: Date) {
		Task {
			if await PurchaseAlert.showForTrialStarted(expirationDate: expirationDate, on: navigationController) {
				unlockedPro()
			}
		}
	}

	func fullVersionPurchased(transaction: PurchaseTransaction = .unknown) {
		Task {
			guard await PurchaseAlert.showForFullVersion(title: LocalizedString.getValue("purchase.unlockedFullVersion.title"), on: navigationController) else {
				return
			}
			if transaction == .fullVersion, CryptomatorUserDefaults.shared.hasRunningSubscription {
				guard await PurchaseAlert.showForSubscriptionCancelGuide(on: navigationController) else {
					return
				}
			}
			if let windowScene = navigationController.view.window?.windowScene {
				AppStore.requestReview(in: windowScene)
			}
			unlockedPro()
		}
	}

	func handleRestoreResult(_ result: RestoreTransactionsResult) {
		Task {
			let wasAnswered = await PurchaseAlert.showForRestoreResult(result, eligibleForUpgrade: UpgradeChecker.shared.isEligibleForUpgrade(), onContactSupport: openContact, on: navigationController)
			if wasAnswered, result != .noRestorablePurchases {
				unlockedPro()
			}
		}
	}

	func unlockedPro() {
		close()
	}

	func close() {
		navigationController.dismiss(animated: true)
	}

	func getUpgradeCoordinator() -> PurchaseCoordinator {
		return self
	}

	private func showUpgradeFailedAlert(onAlertDismiss execute: (() -> Void)? = nil) {
		let alertController = UIAlertController(title: LocalizedString.getValue("upgrade.notEligible.alert.title"),
		                                        message: LocalizedString.getValue("upgrade.notEligible.alert.supportMessage"),
		                                        preferredStyle: .alert)
		let contactSupportAction = UIAlertAction(title: LocalizedString.getValue("upgrade.notEligible.alert.contactSupport"), style: .default) { _ in
			self.openContact()
			execute?()
		}
		alertController.addAction(contactSupportAction)
		let cancelAction = UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel) { _ in
			execute?()
		}
		alertController.addAction(cancelAction)
		alertController.preferredAction = contactSupportAction
		navigationController.present(alertController, animated: true)
	}

	private func openContact() {
		if let contactURL = URL(string: "https://cryptomator.org/contact/") {
			UIApplication.shared.open(contactURL)
		}
	}

	@objc func doneButtonTapped() {
		showContinueInReadOnlyModeAlert()
	}

	private func showContinueInReadOnlyModeAlert() {
		let alertController = UIAlertController(title: LocalizedString.getValue("purchase.readOnlyMode.alert.title"),
		                                        message: LocalizedString.getValue("purchase.readOnlyMode.alert.message"),
		                                        preferredStyle: .alert)
		let okAction = UIAlertAction(title: LocalizedString.getValue("common.button.ok"), style: .default) { _ in
			self.close()
		}
		alertController.addAction(okAction)
		alertController.addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel))
		alertController.preferredAction = okAction
		navigationController.present(alertController, animated: true)
	}
}

class PurchaseSheetCoordinator: PurchaseCoordinator, SheetCoordinator, UIAdaptivePresentationControllerDelegate {
	weak var parentCoordinator: MainCoordinator?

	override init(navigationController: UINavigationController) {
		super.init(navigationController: navigationController)
		navigationController.presentationController?.delegate = self
	}

	override func close() {
		super.close()
		parentCoordinator?.childDidFinish(self)
	}

	// MARK: - UIAdaptivePresentationControllerDelegate

	func presentationControllerDidDismiss(_: UIPresentationController) {
		parentCoordinator?.childDidFinish(self)
	}
}
