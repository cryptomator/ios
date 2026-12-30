//
//  MainCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 04.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import StoreKit
import UIKit

protocol SheetCoordinator: Coordinator {
	var parentCoordinator: MainCoordinator? { get set }
}

class MainCoordinator: NSObject, Coordinator, UINavigationControllerDelegate {
	var navigationController: UINavigationController = BaseNavigationController()
	var childCoordinators = [Coordinator]()
	lazy var rootViewController: UISplitViewController = {
		let splitViewController = UISplitViewController()
		splitViewController.preferredDisplayMode = .oneBesideSecondary
		splitViewController.delegate = self
		return splitViewController
	}()

	/// The details of the vault that was opened last, unless the vault was removed.
	private var vaultDetailCoordinator: VaultDetailCoordinator? {
		return childCoordinators.lazy.compactMap { $0 as? VaultDetailCoordinator }.last
	}

	private var purchaseAlertChain: Task<Void, Never>?

	func start() {
		let vaultListViewController = VaultListViewController(with: VaultListViewModel())
		vaultListViewController.coordinator = self
		navigationController.viewControllers = [vaultListViewController]
		rootViewController.viewControllers = [
			navigationController,
			EmptyDetailViewController()
		]
	}

	func showOnboarding() {
		let modalNavigationController = OnboardingNavigationController()
		modalNavigationController.isModalInPresentation = true
		showSheet(OnboardingCoordinator(navigationController: modalNavigationController))
	}

	func showTrialExpired() {
		let modalNavigationController = TrialExpiredNavigationController()
		showSheet(TrialExpiredCoordinator(navigationController: modalNavigationController))
	}

	func addVault() {
		let modalNavigationController = BaseNavigationController()
		showSheet(AddVaultCoordinator(navigationController: modalNavigationController))
	}

	func showSettings() {
		let modalNavigationController = BaseNavigationController()
		showSheet(SettingsCoordinator(navigationController: modalNavigationController))
	}

	func showVaultDetail(for vaultInfo: VaultInfo) {
		let previousCoordinator = vaultDetailCoordinator
		let detailNavigationController = BaseNavigationController()
		let child = VaultDetailCoordinator(vaultInfo: vaultInfo, navigationController: detailNavigationController)
		childCoordinators.append(child)
		child.start()
		child.removedVaultDelegate = self
		rootViewController.showDetailViewController(detailNavigationController, sender: nil)
		if let previousCoordinator = previousCoordinator {
			releaseVaultDetail(of: previousCoordinator)
		}
	}

	/// Temporarily added for December 2026 Sale
	func showPurchase() {
		let modalNavigationController = BaseNavigationController()
		showSheet(PurchaseSheetCoordinator(navigationController: modalNavigationController))
	}

	// MARK: - UINavigationControllerDelegate

	func navigationController(_ navigationController: UINavigationController, didShow _: UIViewController, animated _: Bool) {
		// Read the view controller we’re moving from.
		guard let fromViewController = navigationController.transitionCoordinator?.viewController(forKey: .from) else {
			return
		}

		// Check whether our view controller array already contains that view controller. If it does it means we’re pushing a different view controller on top rather than popping it, so exit.
		if navigationController.viewControllers.contains(fromViewController) {
			return
		}
	}

	// MARK: - Internal

	private func showSheet(_ child: some SheetCoordinator) {
		child.parentCoordinator = self
		childCoordinators.append(child)
		navigationController.topViewController?.present(child.navigationController, animated: true)
		child.start()
	}

	private func hideVaultDetail() {
		rootViewController.showDetailViewController(EmptyDetailViewController(), sender: nil)
	}

	/**
	 Closes the screens and sheets that the vault's details led to. They can hold its password or recovery key, and the split view can keep the details until it expands.

	 If the details are being replaced, this has to run afterwards. Otherwise, the closed screens don't get `viewWillDisappear`, which empties the password form.
	 */
	private func releaseVaultDetail(of coordinator: VaultDetailCoordinator) {
		coordinator.navigationController.popToRootViewController(animated: false)
		coordinator.closeSheets()
		childDidFinish(coordinator)
	}
}

extension MainCoordinator: RemoveVaultDelegate {
	func removedVault(_ vault: VaultInfo) {
		guard let removedCoordinator = vaultDetailCoordinator, removedCoordinator.vaultInfo.vaultUID == vault.vaultUID else {
			return
		}
		if rootViewController.isCollapsed {
			navigationController.popToRootViewController(animated: true)
		} else {
			hideVaultDetail()
		}
		releaseVaultDetail(of: removedCoordinator)
	}
}

extension MainCoordinator: StoreObserverDelegate {
	func purchaseDidSucceed(transaction: PurchaseTransaction) {
		switch transaction {
		case .fullVersion:
			showFullVersionAlert()
		case let .freeTrial(expiresOn):
			showTrialAlert(expirationDate: expiresOn)
		case .yearlySubscription, .unknown:
			break
		}
	}

	private func showFullVersionAlert() {
		enqueuePurchaseAlert { presentingViewController in
			let wasAnswered = await PurchaseAlert.showForFullVersion(title: LocalizedString.getValue("purchase.unlockedFullVersion.title"), on: presentingViewController)
			if wasAnswered, let windowScene = presentingViewController.view.window?.windowScene {
				AppStore.requestReview(in: windowScene)
			}
		}
	}

	private func showTrialAlert(expirationDate: Date) {
		enqueuePurchaseAlert { presentingViewController in
			_ = await PurchaseAlert.showForTrialStarted(expirationDate: expirationDate, on: presentingViewController)
		}
	}

	private func enqueuePurchaseAlert(_ showAlert: @escaping @MainActor (UIViewController) async -> Void) {
		let previousAlert = purchaseAlertChain
		purchaseAlertChain = Task {
			await previousAlert?.value
			let presentingViewController = await navigationController.settledPresentingViewController()
			await showAlert(presentingViewController)
		}
	}
}

extension MainCoordinator: UISplitViewControllerDelegate {
	func splitViewController(_: UISplitViewController, collapseSecondary _: UIViewController, onto _: UIViewController) -> Bool {
		return true
	}

	/// Without this, UIKit brings back the details that it showed before it collapsed, even if their vault was removed.
	func splitViewController(_: UISplitViewController, separateSecondaryFrom _: UIViewController) -> UIViewController? {
		navigationController.popToRootViewController(animated: false)
		// The split view counts as collapsed until it has finished expanding.
		Task {
			(navigationController.viewControllers.first as? VaultListViewController)?.restoreSelection()
		}
		return vaultDetailCoordinator?.navigationController ?? EmptyDetailViewController()
	}
}

private class CryptoBotViewController: UIViewController {
	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .cryptomatorBackground
		let imageView = UIImageView(image: UIImage(cryptomatorAsset: "bot"))
		imageView.contentMode = .scaleAspectFit
		imageView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(imageView)

		NSLayoutConstraint.activate([
			imageView.centerXAnchor.constraint(equalTo: view.layoutMarginsGuide.centerXAnchor),
			imageView.centerYAnchor.constraint(equalTo: view.layoutMarginsGuide.centerYAnchor),
			imageView.topAnchor.constraint(greaterThanOrEqualTo: view.layoutMarginsGuide.topAnchor),
			imageView.bottomAnchor.constraint(lessThanOrEqualTo: view.layoutMarginsGuide.bottomAnchor),
			imageView.leadingAnchor.constraint(greaterThanOrEqualTo: view.readableContentGuide.leadingAnchor),
			imageView.trailingAnchor.constraint(lessThanOrEqualTo: view.readableContentGuide.trailingAnchor)
		])
	}
}

private class EmptyDetailViewController: BaseNavigationController {
	init() {
		super.init(rootViewController: CryptoBotViewController())
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}
}
