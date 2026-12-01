//
//  UIViewController+Alert.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

extension UIViewController {
	func presentAlert(title: String, message: String) async {
		let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
		let dismissed = OneShotSignal<Void>()
		let okAction = UIAlertAction(title: LocalizedString.getValue("common.button.ok"), style: .default) { _ in
			dismissed.fulfill(())
		}
		alertController.addAction(okAction)
		present(alertController, animated: true)
		try? await dismissed.value
	}

	func presentMoveSourceRemainingAlert(oldVaultPath: CloudPath) async {
		let message = String(format: LocalizedString.getValue("vaultDetail.moveVault.alert.sourceRemaining"), oldVaultPath.path)
		await presentAlert(title: LocalizedString.getValue("common.alert.attention.title"), message: message)
	}
}
