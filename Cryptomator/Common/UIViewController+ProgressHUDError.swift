//
//  UIViewController+ProgressHUDError.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 05.11.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

extension UIViewController {
	func handleError(_ error: Error, coordinator: Coordinator?, progressHUD: ProgressHUD) async {
		await progressHUD.dismiss(animated: true)
		coordinator?.handleError(error, for: self)
	}

	func presentDeniedAlert(of accountAccess: VaultAccountAccess, progressHUD: ProgressHUD) async {
		await progressHUD.dismiss(animated: true)
		let alert = accountAccess.deniedAlert
		await presentAlert(title: alert.title, message: alert.message)
	}

	/// `showExpectedError` gets every error except a refused login and returns `false` for an error it doesn't show.
	func check<T>(accountAccess: VaultAccountAccess, coordinator: Coordinator?, operation: () async throws -> T, onSuccess: (T) -> Void, showExpectedError: (Error) -> Bool) async {
		// The return key and the button in the navigation bar still work until the HUD is shown.
		guard presentedViewController == nil else {
			return
		}
		let hud = ProgressHUD()
		hud.showLoadingIndicator(text: nil, presentingViewController: self)
		do {
			let result = try await operation()
			await hud.dismiss(animated: true)
			onSuccess(result)
		} catch where error.isUnauthorizedError {
			await presentDeniedAlert(of: accountAccess, progressHUD: hud)
		} catch {
			await hud.dismiss(animated: true)
			if !showExpectedError(error) {
				coordinator?.handleError(error, for: self)
			}
		}
	}
}
