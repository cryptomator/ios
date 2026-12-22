//
//  CreateNewVaultPasswordViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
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

	override func setUp() async throws {
		try await super.setUp()
		vaultManagerMock = CryptomatorCommonCore.VaultManagerMock()
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainReturnValue = "ad at assume"
		viewModel = CreateNewVaultPasswordViewModel(vaultPath: CloudPath("/Vault"), account: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox), vaultUID: "12345", vaultManager: vaultManagerMock)
		for section in viewModel.sections {
			let passwordCellViewModel = try XCTUnwrap(section.elements.first as? TextFieldCellViewModel)
			passwordCellViewModel.input.value = "TestPassword"
		}
		coordinator = VaultCreatingCoordinatorStub()
		viewController = CreateNewVaultPasswordViewController(viewModel: viewModel)
		viewController.coordinator = coordinator
		// UIKit refuses to present the progress HUD and the alerts outside a window.
		window = try UIWindow(windowScene: XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
		window.rootViewController = UINavigationController(rootViewController: viewController)
		skipPresentationDelays(in: window)
		window.makeKeyAndVisible()
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		vaultManagerMock = nil
		viewModel = nil
		viewController = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testCreatingVaultShowsRecoveryKey() async {
		viewController.createNewVault()

		await fulfillment(of: [coordinator.didShowRecoveryKey], timeout: 120.0)
		XCTAssertEqual(["ad at assume"], coordinator.shownRecoveryKeys)
	}

	func testFailedVaultCreationStaysOnPasswordScreen() async throws {
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainThrowableError = CloudProviderError.noInternetConnection

		viewController.createNewVault()

		try await waitUntil { viewController.presentedViewController is UIAlertController }
		XCTAssert(coordinator.shownRecoveryKeys.isEmpty)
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
