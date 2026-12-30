//
//  SMBAuthenticating.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

protocol SMBAuthenticating: AnyObject {
	func showShareList(with viewModel: SMBShareListViewModel)
	func selectedShare()
	func authenticated(with credential: SMBCredential)
	func cancel()
}

extension SMBAuthenticating where Self: Coordinator {
	func showShareList(with viewModel: SMBShareListViewModel) {
		let viewController = SMBShareListViewController(viewModel: viewModel)
		viewController.coordinator = self
		navigationController.pushViewController(viewController, animated: true)
	}

	func selectedShare() {
		navigationController.popViewController(animated: true)
	}
}
