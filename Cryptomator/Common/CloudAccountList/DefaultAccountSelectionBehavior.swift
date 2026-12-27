//
//  DefaultAccountSelectionBehavior.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 04.03.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import UIKit

protocol DefaultAccountSelectionBehavior: DefaultAccountReauthenticationBehavior {
	func proceedWithValidatedAccount(provider: CloudProvider, account: CloudProviderAccount)
}

extension Coordinator where Self: DefaultAccountSelectionBehavior & AccountListing {
	func selectedAccount(_ account: AccountInfo) {
		switch account.cloudProviderType.accountRecoveryMode {
		case .editExisting, .unsupported:
			do {
				let provider = try CloudProviderDBManager.shared.getProvider(with: account.accountUID)
				proceedWithValidatedAccount(provider: provider, account: account.cloudProviderAccount)
			} catch {
				handleError(error, for: navigationController)
			}
		case .reauthenticate:
			validateAndProceed(with: account)
		}
	}

	private func validateAndProceed(with account: AccountInfo) {
		let hud = ProgressHUD()
		hud.show(text: nil, presentingViewController: navigationController)

		Task {
			let provider: CloudProvider
			do {
				provider = try CloudProviderDBManager.shared.getProvider(with: account.accountUID)
			} catch {
				await hud.dismiss(animated: true)
				handleError(error, for: navigationController)
				return
			}

			do {
				_ = try await provider.fetchItemList(forFolderAt: CloudPath("/"), withPageToken: nil)
				await hud.dismiss(animated: true)
				proceedWithValidatedAccount(provider: provider, account: account.cloudProviderAccount)
			} catch {
				await hud.dismiss(animated: true)
				if error.isUnauthorizedError {
					showReauthenticationAlert(for: account.cloudProviderAccount) { reAuthAccount in
						do {
							let provider = try CloudProviderDBManager.shared.getProvider(with: reAuthAccount.accountUID)
							self.proceedWithValidatedAccount(provider: provider, account: reAuthAccount)
						} catch {
							self.handleError(error, for: self.navigationController)
						}
					}
				} else {
					handleError(error, for: navigationController)
				}
			}
		}
	}
}
