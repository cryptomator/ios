//
//  VaultDetailCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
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
		vaultInfo = createDropboxVault()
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

	func testResetPasswordReturnsToVaultDetails() throws {
		coordinator.resetPassword()
		XCTAssert(navigationController.topViewController is RecoveryKeyEntryViewController)

		let masterkey = try Masterkey.createNew()
		coordinator.verifiedRecoveryKey(masterkey)
		coordinator.verifiedRecoveryKey(masterkey)
		XCTAssertEqual(3, navigationController.viewControllers.count)
		XCTAssert(navigationController.topViewController is ChangePasswordViewController)

		coordinator.changedPassword()
		XCTAssertEqual(1, navigationController.viewControllers.count)
	}

	func testShownRecoveryKeyOnlyMentionsResetForVaultWithConfig() throws {
		XCTAssertEqual(LocalizedString.getValue("recoveryKey.footer.notResettable"), try shownRecoveryKeyFooter())
		try withCachedVault(vaultInfo.vaultAccount) { _ in
			XCTAssertEqual(LocalizedString.getValue("recoveryKey.footer"), try shownRecoveryKeyFooter())
		}
	}

	func testSwipingAwayUnlockSheetReleasesIt() async throws {
		let viewController = UIViewController()
		navigationController.setViewControllers([viewController], animated: false)
		let window = try showInWindow(navigationController)
		defer {
			window.isHidden = true
		}
		let unlock = Task { try await coordinator.unlockVault(vaultInfo, biometryTypeName: "Face ID") }
		try await waitForPresentedViewController(of: viewController)
		let unlockCoordinator = try XCTUnwrap(coordinator.childCoordinators.first as? VaultDetailUnlockCoordinator)

		try swipeAway(unlockCoordinator.navigationController)

		XCTAssert(coordinator.childCoordinators.isEmpty)
		await XCTAssertThrowsAsyncError(try await unlock.value) { error in
			XCTAssertEqual(.userCancelled, (error as? CocoaError)?.code)
		}
	}

	func testPasswordEntryHasIDOfVaultConfig() throws {
		try withCachedVault(vaultInfo.vaultAccount) { vaultConfig in
			showChangePasswordScreen()

			let changePasswordViewController = try XCTUnwrap(navigationController.topViewController as? ChangePasswordViewController)
			let userNames = changePasswordViewController.tableView.subviews.compactMap { ($0 as? UITextField)?.text }
			XCTAssertEqual([PasswordManagerEntry.password(vaultName: "Vault", vaultID: vaultConfig.id).userName], userNames)
		}
	}

	private func shownRecoveryKeyFooter() throws -> String {
		let navigationController = UINavigationController()
		ShowRecoveryKeyCoordinator(navigationController: navigationController, vault: vaultInfo).showRecoveryKey("ad at assume")
		return try XCTUnwrap(navigationController.viewControllers.first as? RecoveryKeyViewController).viewModel.footer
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
	override func pushViewController(_ viewController: UIViewController, animated _: Bool) {
		super.pushViewController(viewController, animated: false)
	}

	override func popToViewController(_ viewController: UIViewController, animated _: Bool) -> [UIViewController]? {
		return super.popToViewController(viewController, animated: false)
	}
}
