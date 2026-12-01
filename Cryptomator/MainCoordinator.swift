//
//  MainCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 04.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import StoreKit
import UIKit

class MainCoordinator: NSObject, Coordinator, UINavigationControllerDelegate {
	var navigationController: UINavigationController = BaseNavigationController()
	var childCoordinators = [Coordinator]()
	lazy var rootViewController: UISplitViewController = {
		let splitViewController = UISplitViewController()
		splitViewController.preferredDisplayMode = .oneBesideSecondary
		splitViewController.delegate = self
		return splitViewController
	}()

	private weak var lastVaultInfo: VaultInfo?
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
		let child = OnboardingCoordinator(navigationController: modalNavigationController)
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
	}

	func showTrialExpired() {
		let modalNavigationController = TrialExpiredNavigationController()
		let child = TrialExpiredCoordinator(navigationController: modalNavigationController)
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
	}

	func addVault() {
		let modalNavigationController = BaseNavigationController()
		let child = AddVaultCoordinator(navigationController: modalNavigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
	}

	func showSettings() {
		let modalNavigationController = BaseNavigationController()
		let child = SettingsCoordinator(navigationController: modalNavigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
	}

	func showVaultDetail(for vaultInfo: VaultInfo) {
		lastVaultInfo = vaultInfo
		let detailNavigationController = BaseNavigationController()
		let child = VaultDetailCoordinator(vaultInfo: vaultInfo, navigationController: detailNavigationController)
		childCoordinators.append(child)
		child.start()
		child.removedVaultDelegate = self
		rootViewController.showDetailViewController(detailNavigationController, sender: nil)
	}

	/// Temporarily added for December 2026 Sale
	func showPurchase() {
		let modalNavigationController = BaseNavigationController()
		let child = PurchaseCoordinator(navigationController: modalNavigationController)
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
	}

	// MARK: - UINavigationControllerDelegate

	func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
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

	private func hideVaultDetail() {
		rootViewController.showDetailViewController(EmptyDetailViewController(), sender: nil)
	}
}

extension MainCoordinator: RemoveVaultDelegate {
	func removedVault(_ vault: VaultInfo) {
		if !rootViewController.isCollapsed, vault == lastVaultInfo {
			hideVaultDetail()
		} else if let navigationController = rootViewController.viewControllers.first as? UINavigationController {
			navigationController.popToRootViewController(animated: true)
		}
		lastVaultInfo = nil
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
			await PurchaseAlert.showForFullVersion(title: LocalizedString.getValue("purchase.unlockedFullVersion.title"), on: presentingViewController)
			if let windowScene = presentingViewController.view.window?.windowScene {
				AppStore.requestReview(in: windowScene)
			}
		}
	}

	private func showTrialAlert(expirationDate: Date) {
		enqueuePurchaseAlert { presentingViewController in
			await PurchaseAlert.showForTrialStarted(expirationDate: expirationDate, on: presentingViewController)
		}
	}

	private func enqueuePurchaseAlert(_ showAlert: @escaping @MainActor (UIViewController) async -> Void) {
		let previousAlert = purchaseAlertChain
		purchaseAlertChain = Task {
			await previousAlert?.value
			let presentingViewController = await settledPresentingViewController()
			await showAlert(presentingViewController)
		}
	}

	/// A presentation started while a transition is still running can be refused, which would leave the alert's Task waiting forever and block the chain.
	/// Without a transition coordinator to wait on, polling gives up after about a second and presents anyway.
	private func settledPresentingViewController() async -> UIViewController {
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
		DDLogError("MainCoordinator: presenting a purchase alert while a transition is still running")
		return topmostPresentingViewController()
	}

	private func topmostPresentingViewController() -> UIViewController {
		var presentingViewController: UIViewController = navigationController
		while let presentedViewController = presentingViewController.presentedViewController, !presentedViewController.isBeingDismissed {
			presentingViewController = presentedViewController
		}
		return presentingViewController
	}
}

extension MainCoordinator: UISplitViewControllerDelegate {
	func splitViewController(_ splitViewController: UISplitViewController, collapseSecondary secondaryViewController: UIViewController, onto primaryViewController: UIViewController) -> Bool {
		return true
	}
}

private class CryptoBotViewController: UIViewController {
	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .cryptomatorBackground
		let imageView = UIImageView(image: UIImage(named: "bot"))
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
	required init?(coder aDecoder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}
}
