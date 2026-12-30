//
//  SnapshotCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 13.12.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

#if SNAPSHOTS
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation
import LocalAuthentication
import UIKit

class SnapshotCoordinator: MainCoordinator {
	private static let vaultListViewModel = SnapshotVaultListViewModel()

	override func start() {
		swizzleViewController()
		resetOnboarding()
		unlockFullVersion()
		super.start()
		guard navigationController.topViewController is VaultListViewController else {
			fatalError("NavigationController has different topViewController: \(String(describing: navigationController.topViewController))")
		}
		let vaultListViewController = VaultListViewController(with: SnapshotCoordinator.vaultListViewModel)
		vaultListViewController.coordinator = self
		vaultListViewController.loadViewIfNeeded()
		vaultListViewController.navigationItem.rightBarButtonItem?.accessibilityIdentifier = "Snapshot_AddVaultButton"
		navigationController.viewControllers = [vaultListViewController]
	}

	override func showVaultDetail(for vaultInfo: VaultInfo) {
		let viewModel = VaultDetailViewModel(vaultInfo: vaultInfo, vaultManager: VaultDBManager.shared, passwordManager: SnapshotVaultPasswordManagerMock(), dbManager: DatabaseManager.shared, vaultKeepUnlockedSettings: SnapshotVaultKeepUnlockedSettings())
		let vaultDetailViewController = VaultDetailViewController(viewModel: viewModel)
		let detailNavigationController = BaseNavigationController(rootViewController: vaultDetailViewController)
		rootViewController.showDetailViewController(detailNavigationController, sender: nil)
	}

	static func startShowingMockVaults() {
		vaultListViewModel.showMockVaults = true
	}

	private func resetOnboarding() {
		CryptomatorUserDefaults.shared.showOnboardingAtStartup = true
	}

	private func unlockFullVersion() {
		CryptomatorUserDefaults.shared.fullVersionUnlocked = true
	}

	private func swizzleViewController() {
		BaseUITableViewController.setSnapshotAccessibilityIdentifier
		OnboardingViewController.skipPurchaseViewController
	}
}

private nonisolated enum FileProviderConnectorKey: DependencyKey {
	static let liveValue: FileProviderConnector = SnapshotFileProviderConnectorMock()
	#if DEBUG
	static let testValue: FileProviderConnector = SnapshotFileProviderConnectorMock()
	#endif
}

public nonisolated extension DependencyValues {
	var fileProviderConnector: FileProviderConnector {
		get { self[FileProviderConnectorKey.self] }
		set { self[FileProviderConnectorKey.self] = newValue }
	}
}

private final nonisolated class SnapshotFileProviderConnectorMock: FileProviderConnector {
	func getXPC<T>(serviceName _: NSFileProviderServiceName, domain _: NSFileProviderDomain?) async throws -> XPC<T> {
		return try getCastedProxy()
	}

	func getXPC<T>(serviceName _: NSFileProviderServiceName, domainIdentifier _: NSFileProviderDomainIdentifier) async throws -> XPC<T> {
		return try getCastedProxy()
	}

	private func getCastedProxy<T>() throws -> XPC<T> {
		guard let castedProxy = SnapshotVaultLockingMock() as? T else {
			throw FileProviderXPCConnectorError.typeMismatch
		}
		return XPC(proxy: castedProxy)
	}
}

private nonisolated class SnapshotVaultLockingMock: NSObject, VaultLocking {
	func gracefulLockVault(domainIdentifier _: NSFileProviderDomainIdentifier, reply: @escaping (Error?) -> Void) {
		reply(nil)
	}

	func lockVault(domainIdentifier _: NSFileProviderDomainIdentifier) {}

	func getIsUnlockedVault(domainIdentifier _: NSFileProviderDomainIdentifier, reply: @escaping (Bool) -> Void) {
		reply(true)
	}

	func cleanUpMoveLeftovers(domainIdentifier _: NSFileProviderDomainIdentifier, reply: @escaping (Int) -> Void) {
		reply(MoveLeftoverCheckStatus.noEntries.rawValue)
	}

	var serviceName: NSFileProviderServiceName = .init("org.cryptomator.ios.vault-locking")

	func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
		fatalError()
	}
}

class SnapshotVaultPasswordManagerMock: VaultPasswordManager {
	func setPassword(_: String, forVaultUID _: String) throws {}

	func getPassword(forVaultUID _: String, context _: LAContext) throws -> String {
		return ""
	}

	func removePassword(forVaultUID _: String) throws {}

	func hasPassword(forVaultUID _: String) throws -> Bool {
		return true
	}
}

private class SnapshotVaultKeepUnlockedSettings: VaultKeepUnlockedSettings {
	func getKeepUnlockedDuration(forVaultUID _: String) -> KeepUnlockedDuration {
		return .tenMinutes
	}

	func setKeepUnlockedDuration(_: KeepUnlockedDuration, forVaultUID _: String) throws {}

	func removeKeepUnlockedDuration(forVaultUID _: String) throws {}

	func getLastUsedDate(forVaultUID _: String) -> Date? {
		return nil
	}

	func setLastUsedDate(_: Date, forVaultUID _: String) throws {}
}

extension BaseUITableViewController {
	static let setSnapshotAccessibilityIdentifier: Void = {
		guard let originalMethod = class_getInstanceMethod(BaseUITableViewController.self, #selector(viewDidLoad)),
		      let swizzledMethod = class_getInstanceMethod(BaseUITableViewController.self, #selector(swizzled_viewDidLoad))
		else { return }
		method_exchangeImplementations(originalMethod, swizzledMethod)
	}()

	@objc func swizzled_viewDidLoad() {
		swizzled_viewDidLoad()
		tableView.accessibilityIdentifier = "Snapshot_\(String(describing: type(of: self)))"
	}
}

extension OnboardingViewController {
	static let skipPurchaseViewController: Void = {
		guard let originalMethod = class_getInstanceMethod(OnboardingViewController.self, #selector(tableView(_:didSelectRowAt:))),
		      let swizzledMethod = class_getInstanceMethod(OnboardingViewController.self, #selector(swizzled_tableView(_:didSelectRowAt:)))
		else { return }
		method_exchangeImplementations(originalMethod, swizzledMethod)
	}()

	@objc func swizzled_tableView(_: UITableView, didSelectRowAt _: IndexPath) {
		SnapshotCoordinator.startShowingMockVaults()
		dismiss(animated: false)
	}
}
#endif
