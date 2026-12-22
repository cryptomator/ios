//
//  ShowRecoveryKeyViewControllerTests.swift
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
class ShowRecoveryKeyViewControllerTests: XCTestCase {
	private var window: UIWindow!
	private var navigationController: UINavigationController!
	private var passwordManagerMock: CryptomatorCommonCore.VaultPasswordManagerMock!
	private var providerMock: CryptomatorCommonCore.CloudProviderMock!
	private var signInStatusManagerMock: CryptomatorCommonCore.CloudAccountSignInStatusManagerMock!
	private var viewModel: ShowRecoveryKeyViewModel!
	private var coordinator: ShowRecoveryKeyCoordinator!

	override func setUp() async throws {
		try await super.setUp()
		let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
		let masterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 999, passphrase: "PW", pepper: [UInt8](), scryptCostParam: 2)
		let vaultCacheMock = VaultCacheMock()
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: "Vault1", masterkeyFileData: masterkeyFileData, vaultConfigToken: nil, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		passwordManagerMock = CryptomatorCommonCore.VaultPasswordManagerMock()
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = false
		passwordManagerMock.getPasswordForVaultUIDContextReturnValue = "PW"
		providerMock = CryptomatorCommonCore.CloudProviderMock()
		signInStatusManagerMock = CryptomatorCommonCore.CloudAccountSignInStatusManagerMock()

		let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: "1", vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		let vault = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox), vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: "Vault1"))
		let recoveryKeyLoader = RecoveryKeyLoader(vaultCache: vaultCacheMock, vaultAccountManager: VaultAccountManagerStub(vaultAccount: vaultAccount), providerManager: CloudProviderManagerStub(provider: providerMock))
		viewModel = ShowRecoveryKeyViewModel(vault: vault, passwordManager: passwordManagerMock, recoveryKeyLoader: recoveryKeyLoader, signInStatusManager: signInStatusManagerMock, context: LAContextMock())

		navigationController = UINavigationController()
		coordinator = ShowRecoveryKeyCoordinator(navigationController: navigationController, vault: vault)
		// UIKit refuses to present the progress HUD outside a window.
		window = try UIWindow(windowScene: XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
		window.rootViewController = navigationController
		skipPresentationDelays(in: window)
		window.makeKeyAndVisible()
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		navigationController = nil
		passwordManagerMock = nil
		providerMock = nil
		signInStatusManagerMock = nil
		viewModel = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testCorrectPasswordReplacesPasswordScreenWithRecoveryKey() async throws {
		let viewController = showPasswordScreen()
		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.showRecoveryKeyWithEnteredPassword()
		// Both screens are on the stack until the transition ends.
		try await waitUntil { navigationController.viewControllers.count == 1 && navigationController.topViewController is RecoveryKeyViewController }
	}

	func testWrongPasswordKeepsPasswordScreenWithoutAlert() async throws {
		let viewController = showPasswordScreen()
		viewModel.passwordCellViewModel.input.value = "wrong"
		viewController.showRecoveryKeyWithEnteredPassword()
		try await waitUntil { viewModel.showsIncorrectPasswordError }
		XCTAssertEqual([viewController], navigationController.viewControllers)
		XCTAssertNil(navigationController.presentedViewController)
	}

	func testSavedPasswordShowsRecoveryKeyWithoutTyping() async throws {
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = true
		_ = showPasswordScreen()
		try await waitUntil { navigationController.topViewController is RecoveryKeyViewController }
	}

	func testExpiredLoginAfterWrongPasswordOnlyAsksToSignInAgain() async throws {
		let viewController = showPasswordScreen()
		viewModel.passwordCellViewModel.input.value = "new"
		viewController.showRecoveryKeyWithEnteredPassword()
		try await waitUntil { viewModel.showsIncorrectPasswordError && navigationController.presentedViewController == nil }
		XCTAssertEqual(LocalizedString.getValue("unlockVault.error.incorrectPassword"), footerText(of: viewController))

		var deniedAccountUIDs = [String?]()
		let subscriber = NotificationCenter.default.publisher(for: .accountAccessWasDenied).sink { deniedAccountUIDs.append($0.object as? String) }
		defer {
			subscriber.cancel()
		}
		providerMock.downloadFileFromToThrowableError = CloudProviderError.unauthorized
		viewController.showRecoveryKeyWithEnteredPassword()
		try await waitUntil { navigationController.presentedViewController is UIAlertController }
		let alertController = try XCTUnwrap(navigationController.presentedViewController as? UIAlertController)
		XCTAssertEqual(viewModel.accountAccessDeniedAlert.title, alertController.title)
		XCTAssertEqual(viewModel.accountAccessDeniedAlert.message, alertController.message)
		XCTAssertFalse(viewModel.showsIncorrectPasswordError)
		XCTAssertEqual(viewModel.passwordFooterHint, footerText(of: viewController))
		XCTAssertEqual(["Vault1"], signInStatusManagerMock.markSignInRequiredForVaultUIDReceivedInvocations)
		XCTAssertEqual(["1"], deniedAccountUIDs)
	}

	private func footerText(of viewController: ShowRecoveryKeyViewController) -> String? {
		return viewController.tableView.footerView(forSection: 0)?.accessibilityLabel
	}

	private func showPasswordScreen() -> ShowRecoveryKeyViewController {
		let viewController = ShowRecoveryKeyViewController(viewModel: viewModel)
		viewController.coordinator = coordinator
		navigationController.setViewControllers([viewController], animated: false)
		return viewController
	}
}
