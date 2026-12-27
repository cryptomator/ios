//
//  PurchaseAlert.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 03.12.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import StoreKit
import UIKit

/// Except for `showForSubscriptionWarning`, the functions return whether the user answered the alert. Without an answer, the caller must not go on, because another alert can be on screen, and closing the purchase screen would dismiss that alert instead.
enum PurchaseAlert {
	static func showForFullVersion(title: String, on presentingViewController: UIViewController) async -> Bool {
		return await presentingViewController.presentAlert(title: title, message: LocalizedString.getValue("purchase.unlockedFullVersion.message"))
	}

	static func showForTrialStarted(expirationDate: Date, on presentingViewController: UIViewController) async -> Bool {
		return await showForTrial(title: LocalizedString.getValue("purchase.beginFreeTrial.alert.title"),
		                          messageKey: "purchase.beginFreeTrial.alert.message",
		                          expirationDate: expirationDate,
		                          on: presentingViewController)
	}

	private static func showForTrial(title: String, messageKey: String, expirationDate: Date, on presentingViewController: UIViewController) async -> Bool {
		let formatter = DateFormatter()
		formatter.dateStyle = .short
		let message = String(format: LocalizedString.getValue(messageKey), formatter.string(from: expirationDate))
		return await presentingViewController.presentAlert(title: title, message: message)
	}

	static func showForRestoreResult(_ result: RestoreTransactionsResult, eligibleForUpgrade: Bool, onContactSupport: () -> Void, on presentingViewController: UIViewController) async -> Bool {
		switch result {
		case .restoredFullVersion:
			return await showForFullVersion(title: LocalizedString.getValue("purchase.restorePurchase.fullVersionFound.alert.title"), on: presentingViewController)
		case let .restoredFreeTrial(expiresOn):
			return await showForTrial(title: LocalizedString.getValue("purchase.restorePurchase.validTrialFound.alert.title"),
			                          messageKey: "purchase.restorePurchase.validTrialFound.alert.message",
			                          expirationDate: expiresOn,
			                          on: presentingViewController)
		case .noRestorablePurchases:
			return await showForNoRestorablePurchases(on: presentingViewController, eligibleForUpgrade: eligibleForUpgrade, onContactSupport: onContactSupport)
		}
	}

	private static func showForNoRestorablePurchases(on presentingViewController: UIViewController, eligibleForUpgrade: Bool, onContactSupport: () -> Void) async -> Bool {
		if eligibleForUpgrade {
			return await presentingViewController.presentAlert(title: LocalizedString.getValue("purchase.restorePurchase.eligibleForUpgrade.alert.title"),
			                                                   message: LocalizedString.getValue("purchase.restorePurchase.eligibleForUpgrade.alert.message"))
		} else {
			return await showForNoPurchaseFound(on: presentingViewController, onContactSupport: onContactSupport)
		}
	}

	private static func showForNoPurchaseFound(on presentingViewController: UIViewController, onContactSupport: () -> Void) async -> Bool {
		let contactsSupport = await presentingViewController.presentAlert(title: LocalizedString.getValue("purchase.restorePurchase.fullVersionNotFound.alert.title"),
		                                                                  message: LocalizedString.getValue("purchase.restorePurchase.noPurchaseFound.alert.message"),
		                                                                  buttons: [
		                                                                  	AlertButton(title: LocalizedString.getValue("upgrade.notEligible.alert.contactSupport"), style: .default, value: true),
		                                                                  	AlertButton(title: LocalizedString.getValue("common.button.ok"), style: .default, value: false, isPreferred: true)
		                                                                  ])
		if contactsSupport == true {
			onContactSupport()
		}
		return contactsSupport != nil
	}

	/// - Returns: Whether the user chose to continue, `false` without an answer.
	static func showForSubscriptionWarning(on presentingViewController: UIViewController) async -> Bool {
		return await presentingViewController.presentAlert(title: LocalizedString.getValue("purchase.lifetime.hasSubscription.alert.title"),
		                                                   message: LocalizedString.getValue("purchase.lifetime.hasSubscription.alert.message"),
		                                                   buttons: [
		                                                   	AlertButton(title: LocalizedString.getValue("common.button.cancel"), style: .cancel, value: false),
		                                                   	AlertButton(title: LocalizedString.getValue("common.button.confirm"), style: .default, value: true, isPreferred: true)
		                                                   ]) ?? false
	}

	static func showForSubscriptionCancelGuide(on presentingViewController: UIViewController) async -> Bool {
		let managesSubscriptions = await presentingViewController.presentAlert(title: LocalizedString.getValue("purchase.lifetime.subscriptionCancelGuide.alert.title"),
		                                                                       message: LocalizedString.getValue("purchase.lifetime.subscriptionCancelGuide.alert.message"),
		                                                                       buttons: [
		                                                                       	AlertButton(title: LocalizedString.getValue("common.button.cancel"), style: .cancel, value: false),
		                                                                       	AlertButton(title: LocalizedString.getValue("purchase.lifetime.subscriptionCancelGuide.alert.manageSubscriptions"), style: .default, value: true, isPreferred: true)
		                                                                       ])
		if managesSubscriptions == true {
			showManageSubscriptions()
		}
		return managesSubscriptions != nil
	}

	private static func showManageSubscriptions() {
		if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
			Task {
				do {
					try await AppStore.showManageSubscriptions(in: scene)
				} catch {
					if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
						await MainActor.run {
							UIApplication.shared.open(url)
						}
					}
				}
			}
		} else if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
			UIApplication.shared.open(url)
		}
	}
}
