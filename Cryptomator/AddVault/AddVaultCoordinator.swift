//
//  AddVaultCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 12.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Dependencies
import Foundation
import UIKit

class AddVaultCoordinator: NSObject, SheetCoordinator, UIAdaptivePresentationControllerDelegate {
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController
	@Dependency(\.fullVersionChecker) private var fullVersionChecker
	weak var parentCoordinator: MainCoordinator?

	init(navigationController: UINavigationController) {
		self.navigationController = navigationController
		super.init()
		navigationController.presentationController?.delegate = self
	}

	func start() {
		let addVaultViewController = AddVaultViewController()
		addVaultViewController.coordinator = self
		navigationController.pushViewController(addVaultViewController, animated: false)
	}

	func createNewVault() {
		if isAllowedToCreateNewVault() {
			startCreateNewVaultFlow()
		} else {
			showUnlockFullVersion()
		}
	}

	func openExistingVault() {
		let child = OpenExistingVaultCoordinator(navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}

	func close() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}

	func unlockedFullVersionFromCreateNewVault(navigationStack: [UIViewController]) {
		startCreateNewVaultFlow(navigationStack: navigationStack)
	}

	private func startCreateNewVaultFlow() {
		let setVaultNameVC = createSetVaultNameViewController()
		navigationController.pushViewController(setVaultNameVC, animated: true)
	}

	private func startCreateNewVaultFlow(navigationStack: [UIViewController]) {
		let setVaultNameVC = createSetVaultNameViewController()
		var updatedNavigationStack = navigationStack
		updatedNavigationStack.append(setVaultNameVC)
		navigationController.setViewControllers(updatedNavigationStack, animated: true)
	}

	private func createSetVaultNameViewController() -> SetVaultNameViewController {
		let viewModel = SetVaultNameViewModel()
		let setVaultNameVC = SetVaultNameViewController(viewModel: viewModel)
		setVaultNameVC.coordinator = self
		return setVaultNameVC
	}

	private func showUnlockFullVersion() {
		let child = AddVaultPurchaseCoordinator(navigationController: navigationController)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	private func isAllowedToCreateNewVault() -> Bool {
		fullVersionChecker.isFullVersion
	}

	// MARK: - UIAdaptivePresentationControllerDelegate

	func presentationControllerDidDismiss(_: UIPresentationController) {
		parentCoordinator?.childDidFinish(self)
	}
}

extension AddVaultCoordinator: VaultNaming {
	func setVaultName(_ name: String) {
		let createNewVaultCoordinator = CreateNewVaultCoordinator(navigationController: navigationController, vaultName: name)
		createNewVaultCoordinator.parentCoordinator = self
		childCoordinators.append(createNewVaultCoordinator)
		createNewVaultCoordinator.start()
	}
}

private class AddVaultPurchaseCoordinator: PurchaseCoordinator, PoppingCloseCoordinator {
	let oldTopViewController: UIViewController?
	weak var parentCoordinator: AddVaultCoordinator?
	private let oldNavigationControllerStack: [UIViewController]

	override init(navigationController: UINavigationController) {
		self.oldTopViewController = navigationController.topViewController
		self.oldNavigationControllerStack = navigationController.viewControllers
		super.init(navigationController: navigationController)
	}

	override func start() {
		let purchaseViewController = PurchaseViewController(viewModel: CreateNewVaultPurchaseViewModel())
		purchaseViewController.coordinator = self
		navigationController.pushViewController(purchaseViewController, animated: true)
	}

	override func unlockedPro() {
		parentCoordinator?.unlockedFullVersionFromCreateNewVault(navigationStack: oldNavigationControllerStack)
		parentCoordinator?.childDidFinish(self)
	}

	override func close() {
		popToOldTopViewController()
	}

	override func getUpgradeCoordinator() -> PurchaseCoordinator {
		return self
	}
}

private class CreateNewVaultPurchaseViewModel: PurchaseViewModel {
	override var infoText: NSAttributedString? {
		.textWithLeadingSystemImage("info.circle.fill",
		                            text: LocalizedString.getValue("addVault.createNewVault.purchase"),
		                            font: .preferredFont(forTextStyle: .body),
		                            color: .secondaryLabel)
	}
}
