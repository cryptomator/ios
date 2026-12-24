//
//  MainCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCryptoLib
import Dependencies
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class MainCoordinatorTests: XCTestCase {
	private var window: UIWindow!
	private var vault: VaultInfo!
	private var otherVault: VaultInfo!
	private var coordinator: MainCoordinator!

	override func setUp() async throws {
		try await super.setUp()
		vault = createDropboxVault()
		otherVault = createDropboxVault(vaultUID: "Vault2")
		coordinator = MainCoordinator()
		coordinator.start()
		coordinator.rootViewController.traitOverrides.horizontalSizeClass = .regular
		window = try showInWindow(coordinator.rootViewController)
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		vault = nil
		otherVault = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testShowingOtherVaultClosesScreensOfAllVaultsButKeepsTheirDetails() async throws {
		let details = try await showDetails(of: vault)
		_ = try await showDetails(of: otherVault)
		details.resetPassword()
		try details.verifiedRecoveryKey(Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64)))
		weak let recoveryKeyEntry = details.navigationController.viewControllers.dropFirst().first as? RecoveryKeyEntryViewController
		weak let newPassword = details.navigationController.viewControllers.last as? ChangePasswordViewController
		XCTAssertNotNil(recoveryKeyEntry)
		XCTAssertNotNil(newPassword)

		_ = try await showDetails(of: createDropboxVault(vaultUID: "Vault3"))

		try await waitUntil { recoveryKeyEntry == nil && newPassword == nil }
		// The split view can show the details again when it expands.
		XCTAssert(coordinator.childCoordinators.contains { $0 === details })
	}

	func testShowingOtherVaultEmptiesNewPassword() async throws {
		let details = try await showDetails(of: vault)
		details.changeVaultPassword()
		try await waitForTransition(of: details)
		details.verifiedCurrentPassword("PW")
		try await waitForTransition(of: details)
		let newPassword = try XCTUnwrap(details.navigationController.topViewController as? ChangePasswordViewController)
		let textField = try XCTUnwrap(newPassword.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? TextFieldCell).textField
		textField.insertText("NewPassword")
		// The form takes over the text in the next turn of the run loop.
		await withCheckedContinuation { continuation in
			RunLoop.main.perform { continuation.resume() }
		}

		_ = try await showDetails(of: otherVault)

		XCTAssertEqual("", textField.text)
	}

	func testRemovingVaultClosesItsScreens() async throws {
		for prepareRemoval in [{}, { self.coordinator.removedVault(self.otherVault) }, { self.collapse() }, moveVaultInList] {
			let details = try await showDetails(of: vault)
			details.resetPassword()
			try await waitForTransition(of: details)
			prepareRemoval()

			coordinator.removedVault(vault)

			XCTAssertEqual(1, details.navigationController.viewControllers.count)
			coordinator.rootViewController.traitOverrides.horizontalSizeClass = .regular
			window.layoutIfNeeded()
		}
	}

	func testRemovingShownVaultHidesItsDetails() async throws {
		for prepareRemoval in [{}, { self.coordinator.removedVault(self.otherVault) }, moveVaultInList] {
			let details = try await showDetails(of: vault)
			prepareRemoval()

			coordinator.removedVault(vault)

			XCTAssertNotIdentical(details.navigationController, coordinator.rootViewController.viewControllers.last)
		}
	}

	func testRemovingOtherVaultKeepsShownScreen() async throws {
		let details = try await showDetails(of: vault)
		details.resetPassword()
		try await waitForTransition(of: details)

		coordinator.removedVault(otherVault)

		XCTAssertIdentical(details.navigationController, coordinator.rootViewController.viewControllers.last)
		XCTAssert(details.navigationController.topViewController is RecoveryKeyEntryViewController)
	}

	private func moveVaultInList() {
		vault = createDropboxVault()
		vault.listPosition = 2
	}

	private func collapse() {
		coordinator.rootViewController.traitOverrides.horizontalSizeClass = .compact
		window.layoutIfNeeded()
		XCTAssert(coordinator.rootViewController.isCollapsed)
	}

	private func showDetails(of vault: VaultInfo) async throws -> VaultDetailCoordinator {
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = VaultLockingMock()
		withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			coordinator.showVaultDetail(for: vault)
		}
		let details = try XCTUnwrap(coordinator.childCoordinators.last as? VaultDetailCoordinator)
		try await waitForTransition(of: details)
		return details
	}

	private func waitForTransition(of details: VaultDetailCoordinator) async throws {
		try await waitUntil { details.navigationController.topViewController?.viewIfLoaded?.window != nil && details.navigationController.transitionCoordinator == nil }
	}
}
