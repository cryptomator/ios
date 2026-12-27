//
//  CurrentPasswordViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class CurrentPasswordViewControllerTests: XCTestCase {
	private var window: UIWindow!
	private var vault: VaultInfo!
	private var vaultManagerMock: VaultManagerMock!
	private var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!
	private var viewModel: CurrentPasswordViewModel!
	private var viewController: CurrentPasswordViewController!
	private var coordinator: VaultPasswordChangingCoordinatorStub!

	override func setUp() async throws {
		try await super.setUp()
		vault = createDropboxVault()
		vaultManagerMock = VaultManagerMock()
		vaultManagerMock.verifyPasswordForVaultUIDClosure = { password, _ in
			guard password == "PW" else {
				throw MasterkeyFileError.invalidPassphrase
			}
		}
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		viewModel = CurrentPasswordViewModel(vault: vault, vaultManager: vaultManagerMock, signInStatusManager: signInStatusManagerMock)
		coordinator = VaultPasswordChangingCoordinatorStub()
		viewController = CurrentPasswordViewController(viewModel: viewModel)
		viewController.coordinator = coordinator
		window = try showInWindow(UINavigationController(rootViewController: viewController))
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		vault = nil
		vaultManagerMock = nil
		signInStatusManagerMock = nil
		viewModel = nil
		viewController = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testCheckedPasswordContinues() async throws {
		let pendingCheck = OneShotSignal<Void>()
		vaultManagerMock.verifyPasswordForVaultUIDClosure = { _, _ in try await pendingCheck.value }
		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		try await waitUntil { vaultManagerMock.verifyPasswordForVaultUIDCalled }
		XCTAssertEqual("Vault1", vaultManagerMock.verifyPasswordForVaultUIDReceivedArguments?.vaultUID)

		viewModel.passwordCellViewModel.input.value = "changed meanwhile"
		pendingCheck.fulfill(())

		try await waitUntil { !coordinator.verifiedPasswords.isEmpty }
		XCTAssertEqual(["PW"], coordinator.verifiedPasswords)
		XCTAssertEqual(["PW"], vaultManagerMock.verifyPasswordForVaultUIDReceivedInvocations.map(\.password))
	}

	func testConfirmingTwiceChecksPasswordOnce() async throws {
		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		viewController.confirm()
		try await waitUntil { !coordinator.verifiedPasswords.isEmpty && viewController.presentedViewController == nil }
		XCTAssertEqual(1, vaultManagerMock.verifyPasswordForVaultUIDCallsCount)
	}

	func testWrongPasswordShowsFooterUntilCorrectPasswordIsEntered() async throws {
		viewModel.passwordCellViewModel.input.value = "wrong"
		viewController.confirm()
		try await waitUntil { viewModel.showsIncorrectPasswordError && viewController.presentedViewController == nil }
		XCTAssert(coordinator.verifiedPasswords.isEmpty)

		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		try await waitUntil { !coordinator.verifiedPasswords.isEmpty }
		XCTAssertFalse(viewModel.showsIncorrectPasswordError)
	}

	func testOtherErrorIsNoWrongPassword() async throws {
		vaultManagerMock.verifyPasswordForVaultUIDThrowableError = CocoaError(.fileReadCorruptFile)
		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		try await waitUntil { viewController.presentedViewController is UIAlertController }
		XCTAssertFalse(viewModel.showsIncorrectPasswordError)
		XCTAssert(coordinator.verifiedPasswords.isEmpty)
	}

	func testRefusedLoginAsksToSignInAgain() async throws {
		vaultManagerMock.verifyPasswordForVaultUIDThrowableError = CloudProviderError.unauthorized
		viewModel.passwordCellViewModel.input.value = "PW"
		try await assertSignInIsRequested(for: vault, by: viewController, signInStatusManagerMock: signInStatusManagerMock) {
			viewController.confirm()
		}
		XCTAssertFalse(viewModel.showsIncorrectPasswordError)
		XCTAssert(coordinator.verifiedPasswords.isEmpty)
	}

	func testRefusedLoginReleasesClosedScreen() async throws {
		let pendingCheck = OneShotSignal<Void>()
		vaultManagerMock.verifyPasswordForVaultUIDClosure = { _, _ in try await pendingCheck.value }
		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		try await waitUntil { vaultManagerMock.verifyPasswordForVaultUIDCalled }
		weak let closedViewController = viewController

		viewController.navigationController?.setViewControllers([UIViewController()], animated: false)
		viewController = nil
		XCTAssertNotNil(closedViewController)
		pendingCheck.reject(CloudProviderError.unauthorized)

		try await waitUntil { closedViewController == nil }
	}
}
