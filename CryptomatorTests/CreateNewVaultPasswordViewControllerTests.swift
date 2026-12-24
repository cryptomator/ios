//
//  CreateNewVaultPasswordViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class CreateNewVaultPasswordViewControllerTests: XCTestCase {
	private var window: UIWindow!
	private var vaultManagerMock: CryptomatorCommonCore.VaultManagerMock!
	private var viewModel: CreateNewVaultPasswordViewModel!
	private var viewController: CreateNewVaultPasswordViewController!
	private var coordinator: VaultCreatingCoordinatorStub!
	private var passwordSaverMock: PasswordSaverMock!

	override func setUp() async throws {
		try await super.setUp()
		vaultManagerMock = CryptomatorCommonCore.VaultManagerMock()
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReturnValue = "ad at assume"
		viewModel = CreateNewVaultPasswordViewModel(vaultPath: CloudPath("/Vault"), account: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox), vaultUID: "12345", vaultManager: vaultManagerMock)
		viewModel.newPasswordForm.passwordCellViewModel.input.value = "TestPassword"
		viewModel.newPasswordForm.confirmationCellViewModel.input.value = "TestPassword"
		coordinator = VaultCreatingCoordinatorStub()
		passwordSaverMock = PasswordSaverMock()
		viewController = withDependencies {
			$0.passwordSaver = passwordSaverMock
		} operation: {
			CreateNewVaultPasswordViewController(viewModel: viewModel)
		}
		viewController.coordinator = coordinator
		window = try showInWindow(UINavigationController(rootViewController: viewController))
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		vaultManagerMock = nil
		viewModel = nil
		viewController = nil
		coordinator = nil
		passwordSaverMock = nil
		try await super.tearDown()
	}

	func testCreatingVaultShowsRecoveryKey() async {
		viewController.confirm()

		await fulfillment(of: [coordinator.didShowRecoveryKey], timeout: 120.0)
		XCTAssertEqual(["ad at assume"], coordinator.shownRecoveryKeys)
	}

	func testCreatedPasswordIsSavedUnderIDOfCreatedVaultBeforeRecoveryKeyIsShown() async throws {
		passwordSaverMock.saveClosure = { [unowned self] in
			XCTAssert(coordinator.shownRecoveryKeys.isEmpty)
			XCTAssertEqual("TestPassword", viewModel.newPasswordForm.password)
		}

		viewController.confirm()

		await fulfillment(of: [coordinator.didShowRecoveryKey], timeout: 120.0)
		let createdVault = try XCTUnwrap(vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReceivedArguments)
		XCTAssertEqual(["TestPassword"], passwordSaverMock.saveReceivedInvocations.map(\.password))
		XCTAssertEqual([.password(vaultName: "Vault", vaultID: createdVault.vaultConfig.id)], passwordSaverMock.saveReceivedInvocations.map(\.entry))
		XCTAssert(viewModel.newPasswordForm.password.isEmpty)
	}

	func testFailedSaveStillShowsRecoveryKey() async {
		passwordSaverMock.saveThrowableError = CocoaError(.featureUnsupported)

		viewController.confirm()

		await fulfillment(of: [coordinator.didShowRecoveryKey], timeout: 120.0)
	}

	func testScreenTakesNoInputUntilSaveReturns() async throws {
		let pendingSave = OneShotSignal<Void>()
		passwordSaverMock.saveClosure = { try await pendingSave.value }

		viewController.confirm()

		try await waitUntil { !passwordSaverMock.saveReceivedInvocations.isEmpty }
		let navigationController = try XCTUnwrap(viewController.navigationController)
		XCTAssertFalse(navigationController.view.isUserInteractionEnabled)
		XCTAssert(navigationController.isModalInPresentation)
		XCTAssert(coordinator.shownRecoveryKeys.isEmpty)

		pendingSave.fulfill(())
		await fulfillment(of: [coordinator.didShowRecoveryKey], timeout: 120.0)
		XCTAssert(navigationController.view.isUserInteractionEnabled)
		XCTAssertFalse(navigationController.isModalInPresentation)
	}

	func testGeneratedPasswordStaysInFormAfterCreation() async {
		viewModel.newPasswordForm.fillWithGeneratedPassword()

		viewController.confirm()
		await fulfillment(of: [coordinator.didShowRecoveryKey], timeout: 120.0)
		leaveScreen()

		XCTAssertEqual("generated", viewModel.newPasswordForm.password)
		XCTAssertEqual("generated", viewModel.newPasswordForm.confirmation)
	}

	func testCreateButtonNeedsPassword() {
		let createButton = viewController.navigationItem.rightBarButtonItem
		XCTAssertEqual(true, createButton?.isEnabled)

		viewModel.newPasswordForm.clear()

		XCTAssertEqual(false, createButton?.isEnabled)
	}

	func testFormHoldsUserNameForGeneratedPassword() {
		window.layoutIfNeeded()
		let userNameField = viewModel.newPasswordForm.userNameField
		XCTAssertIdentical(window, userNameField.window)
		XCTAssertFalse(userNameField.isHidden)
		XCTAssertFalse(userNameField.frame.isEmpty)
	}

	func testLeavingScreenEmptiesPasswords() {
		window.layoutIfNeeded()
		leaveScreen()

		XCTAssert(viewModel.newPasswordForm.password.isEmpty)
		XCTAssert(viewModel.newPasswordForm.confirmation.isEmpty)
	}

	func testFailedVaultCreationStaysOnPasswordScreen() async throws {
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordThrowableError = CloudProviderError.noInternetConnection

		viewController.confirm()

		try await waitUntil { viewController.presentedViewController is UIAlertController }
		XCTAssert(coordinator.shownRecoveryKeys.isEmpty)
		XCTAssert(passwordSaverMock.saveReceivedInvocations.isEmpty)
	}

	private func leaveScreen() {
		viewController.navigationController?.setViewControllers([UIViewController()], animated: false)
		window.layoutIfNeeded()
	}
}

@MainActor
private class VaultCreatingCoordinatorStub: Coordinator, VaultCreating {
	let didShowRecoveryKey = XCTestExpectation(description: "The recovery key was shown")
	var shownRecoveryKeys = [String]()
	var navigationController = UINavigationController()
	var childCoordinators = [Coordinator]()

	func start() {}

	func showRecoveryKey(_ recoveryKey: String, forVaultWithName name: String, vaultUID: String) {
		shownRecoveryKeys.append(recoveryKey)
		didShowRecoveryKey.fulfill()
	}
}
