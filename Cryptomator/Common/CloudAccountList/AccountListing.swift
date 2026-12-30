//
//  AccountListing.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 20.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

protocol AccountListing: AnyObject {
	func showAddAccount(for cloudProviderType: CloudProviderType, from viewController: UIViewController)
	func selectedAccount(_ account: AccountInfo)
	/// Called instead of `selectedAccount(_:)` for a row with a warning whose account is restored by signing in again.
	func selectedAccountRequiringSignIn(_ account: AccountInfo)
	func showEdit(for account: AccountInfo)
	/// Called instead of `selectedAccount(_:)` for a row whose server presented another key.
	func checkServerKey(for account: AccountInfo)
}

extension AccountListing {
	func selectedAccountRequiringSignIn(_ account: AccountInfo) {
		selectedAccount(account)
	}
}

extension AccountListing where Self: Coordinator & DefaultServerKeyCheckBehavior {
	func checkServerKey(for account: AccountInfo) {
		checkServerKey(ofAccountWithUID: account.accountUID)
	}
}
