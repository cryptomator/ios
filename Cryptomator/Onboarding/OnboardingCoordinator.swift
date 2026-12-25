//
//  OnboardingCoordinator.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 08.09.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Dependencies
import Foundation
import UIKit

class OnboardingCoordinator: SheetCoordinator {
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController
	weak var parentCoordinator: MainCoordinator?
	@Dependency(\.fullVersionChecker) private var fullVersionChecker

	init(navigationController: UINavigationController) {
		self.navigationController = navigationController
	}

	func start() {
		let onboardingViewController = OnboardingViewController(viewModel: OnboardingViewModel())
		onboardingViewController.coordinator = self
		navigationController.pushViewController(onboardingViewController, animated: false)
	}

	func showIAP() {
		guard !fullVersionChecker.isFullVersion else {
			close()
			return
		}
		let child = OnboardingPurchaseCoordinator(navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}

	func close() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}
}

private class OnboardingPurchaseCoordinator: PurchaseCoordinator {
	weak var parentCoordinator: OnboardingCoordinator?

	override func close() {
		parentCoordinator?.close()
	}
}
