//
//  UIViewController+Alert.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

extension UIViewController {
	/// UIKit refuses to present anything on a screen that already presents something or is still in a transition, so the user would never see it.
	/// Without a transition coordinator to wait on, polling gives up after about a second and returns the topmost view controller anyway.
	func settledPresentingViewController() async -> UIViewController {
		for _ in 0 ..< 20 {
			let presentingViewController = topmostPresentingViewController()
			let transitioningViewController = presentingViewController.presentedViewController ?? presentingViewController
			let transitionEnded = OneShotSignal<Void>()
			if let transitionCoordinator = transitioningViewController.transitionCoordinator, transitionCoordinator.animate(alongsideTransition: nil, completion: { _ in transitionEnded.fulfill(()) }) {
				try? await transitionEnded.value
			} else if presentingViewController.presentedViewController == nil {
				return presentingViewController
			} else {
				try? await Task.sleep(for: .milliseconds(50))
			}
		}
		let presentingViewController = topmostPresentingViewController()
		DDLogError("Presenting an alert on \(type(of: presentingViewController)) while a transition is still running")
		return presentingViewController
	}

	private func topmostPresentingViewController() -> UIViewController {
		var presentingViewController: UIViewController = self
		while let presentedViewController = presentingViewController.presentedViewController, !presentedViewController.isBeingDismissed {
			presentingViewController = presentedViewController
		}
		return presentingViewController
	}

	func presentMoveSourceRemainingAlert(oldVaultPath: CloudPath) async {
		let message = String(format: LocalizedString.getValue("vaultDetail.moveVault.alert.sourceRemaining"), oldVaultPath.path)
		await presentAlert(title: LocalizedString.getValue("common.alert.attention.title"), message: message)
	}
}
