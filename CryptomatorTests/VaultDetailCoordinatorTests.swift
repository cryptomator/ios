//
//  VaultDetailCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultDetailCoordinatorTests: XCTestCase {
	private var navigationController: UINavigationController!
	private var vaultInfo: VaultInfo!
	private var coordinator: VaultDetailCoordinator!

	override func setUp() async throws {
		try await super.setUp()
		let cloudProviderAccount = CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox)
		let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: "1", vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: "Vault1"))
		navigationController = UnanimatedNavigationController()
		coordinator = VaultDetailCoordinator(vaultInfo: vaultInfo, navigationController: navigationController)
		coordinator.start()
	}

	override func tearDown() async throws {
		navigationController = nil
		vaultInfo = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testChangedPasswordReturnsToVaultDetails() {
		showChangePasswordScreen()

		coordinator.changedPassword()

		XCTAssertEqual(1, navigationController.viewControllers.count)
		XCTAssert(navigationController.topViewController is VaultDetailViewController)
	}

	func testPasswordVerifiedTwiceShowsChangeScreenOnce() {
		showChangePasswordScreen()

		coordinator.verifiedCurrentPassword("PW")

		XCTAssertEqual(3, navigationController.viewControllers.count)
	}

	func testRejectedCurrentPasswordReturnsToItsScreen() throws {
		showChangePasswordScreen()

		coordinator.rejectedCurrentPassword()

		XCTAssertEqual(2, navigationController.viewControllers.count)
		let currentPasswordViewController = try XCTUnwrap(navigationController.topViewController as? CurrentPasswordViewController)
		let footerView = currentPasswordViewController.tableView(currentPasswordViewController.tableView, viewForFooterInSection: 0)
		XCTAssertEqual(LocalizedString.getValue("unlockVault.error.incorrectPassword"), footerView?.accessibilityLabel)
	}

	func testPasswordEntryHasIDOfVaultConfig() throws {
		try withCachedVault(vaultInfo.vaultAccount) { vaultConfig in
			showChangePasswordScreen()

			let changePasswordViewController = try XCTUnwrap(navigationController.topViewController as? ChangePasswordViewController)
			let userNames = changePasswordViewController.tableView.subviews.compactMap { ($0 as? UITextField)?.text }
			XCTAssertEqual([PasswordManagerEntry.password(vaultName: "Vault", vaultID: vaultConfig.id).userName], userNames)
		}
	}

	private func showChangePasswordScreen() {
		coordinator.changeVaultPassword()
		XCTAssert(navigationController.topViewController is CurrentPasswordViewController)
		coordinator.verifiedCurrentPassword("PW")
		XCTAssert(navigationController.topViewController is ChangePasswordViewController)
	}
}

/// An animated pop only takes effect in a window.
private class UnanimatedNavigationController: UINavigationController {
	override func pushViewController(_ viewController: UIViewController, animated: Bool) {
		super.pushViewController(viewController, animated: false)
	}

	override func popToViewController(_ viewController: UIViewController, animated: Bool) -> [UIViewController]? {
		return super.popToViewController(viewController, animated: false)
	}
}
