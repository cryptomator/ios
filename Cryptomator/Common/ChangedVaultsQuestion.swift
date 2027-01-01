//
//  ChangedVaultsQuestion.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 31.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import UIKit

/// Gets the names of the vaults that may have changed and returns whether to save the login nevertheless.
typealias ChangedVaultsQuestion = ([String]) async -> Bool

extension VaultManager {
	/// - Returns: `false` if the user declined.
	func confirmLoginHoldsAccountVaults(accountUID: String, provider: CloudProvider, ask: ChangedVaultsQuestion) async throws -> Bool {
		let changedVaultNames = try await checkLoginHoldsAccountVaults(accountUID: accountUID, provider: provider)
		guard !changedVaultNames.isEmpty else {
			return true
		}
		return await ask(changedVaultNames)
	}
}

extension UIViewController {
	/// Shows the progress HUD again only if the user agrees.
	func askAboutChangedVaults(_ vaultNames: [String], progressHUD: ProgressHUD) async -> Bool {
		await progressHUD.dismiss(animated: true)
		let quotedVaultNames = vaultNames.map { String(format: LocalizedString.getValue("serverAuthentication.changedVaults.alert.vaultName"), $0) }
		let isConfirmed = await presentAlert(title: LocalizedString.getValue("serverAuthentication.changedVaults.alert.title"),
		                                     message: String(format: LocalizedString.getValue("serverAuthentication.changedVaults.alert.message"), ListFormatter.localizedString(byJoining: quotedVaultNames)),
		                                     buttons: [
		                                     	AlertButton(title: LocalizedString.getValue("serverAuthentication.changedVaults.alert.save"), style: .default, value: true),
		                                     	AlertButton(title: LocalizedString.getValue("common.button.cancel"), style: .cancel, value: false)
		                                     ]) ?? false
		if isConfirmed {
			progressHUD.show(text: LocalizedString.getValue("common.hud.authenticating"), presentingViewController: self)
		}
		return isConfirmed
	}
}
