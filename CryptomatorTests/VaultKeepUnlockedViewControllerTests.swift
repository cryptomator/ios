//
//  VaultKeepUnlockedViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultKeepUnlockedViewControllerTests: XCTestCase {
	func testUnlockedVaultIsOnlyLockedAfterConfirmation() async throws {
		let vaultAccount = VaultAccount(vaultUID: "1", delegateAccountUID: "1", vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		let vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox), vaultListPosition: VaultListPosition(position: 0, vaultUID: "1"))
		let viewModel = VaultKeepUnlockedViewModelStub(currentKeepUnlockedDuration: Bindable(.auto), vaultInfo: vaultInfo)
		let viewController = VaultKeepUnlockedViewController(viewModel: viewModel)
		let window = try showInWindow(viewController)
		defer { window.isHidden = true }
		func selectDuration() {
			viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
		}

		// UIKit refuses the alert while a sheet is open.
		let sheet = UIViewController()
		viewController.present(sheet, animated: false)
		try await waitForPresentedViewController(of: viewController)
		viewController.tableView.selectRow(at: IndexPath(row: 1, section: 0), animated: false, scrollPosition: .none)
		selectDuration()
		try await waitUntil { viewModel.setDurationCallsCount == 1 && viewController.tableView.indexPathForSelectedRow == nil }
		XCTAssertIdentical(sheet, viewController.presentedViewController)
		sheet.dismiss(animated: false)
		try await waitUntil { viewController.presentedViewController == nil }

		selectDuration()
		var alertController = try await dismissAlert(of: viewController)
		try XCTUnwrap(alertController.actions.first { $0.style == .cancel }).trigger()

		selectDuration()
		alertController = try await dismissAlert(of: viewController)
		XCTAssertEqual(0, viewModel.lockVaultCallsCount)
		try XCTUnwrap(alertController.preferredAction).trigger()

		try await waitUntil { viewModel.lockVaultCallsCount > 0 }
		XCTAssertEqual(1, viewModel.lockVaultCallsCount)
	}
}

private class VaultKeepUnlockedViewModelStub: VaultKeepUnlockedViewModel {
	private(set) var setDurationCallsCount = 0
	private(set) var lockVaultCallsCount = 0

	override func setKeepUnlockedDuration(to duration: KeepUnlockedDuration) async throws {
		setDurationCallsCount += 1
		if lockVaultCallsCount == 0 {
			throw VaultKeepUnlockedViewModelError.vaultIsUnlocked
		}
	}

	override func gracefulLockVault() async throws {
		lockVaultCallsCount += 1
	}
}
