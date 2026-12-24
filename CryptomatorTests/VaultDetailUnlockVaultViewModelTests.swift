//
//  VaultDetailUnlockVaultViewModelTests.swift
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
class VaultDetailUnlockVaultViewModelTests: XCTestCase {
	private var vault: VaultInfo!
	private var vaultManagerMock: VaultManagerMock!
	private var passwordManagerMock: CryptomatorCommonCore.VaultPasswordManagerMock!
	private var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!
	private var viewModel: VaultDetailUnlockVaultViewModel!

	override func setUp() async throws {
		try await super.setUp()
		vault = createDropboxVault()
		vaultManagerMock = VaultManagerMock()
		passwordManagerMock = CryptomatorCommonCore.VaultPasswordManagerMock()
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		viewModel = VaultDetailUnlockVaultViewModel(vault: vault, biometryTypeName: "Face ID", passwordManager: passwordManagerMock, vaultManager: vaultManagerMock, signInStatusManager: signInStatusManagerMock)
		viewModel.passwordCellViewModel.input.value = "PW"
	}

	func testCheckedPasswordIsSavedForFaceID() async throws {
		vaultManagerMock.verifyPasswordForVaultUIDClosure = { [unowned self] _, _ in
			XCTAssertFalse(passwordManagerMock.setPasswordForVaultUIDCalled)
			await MainActor.run {
				viewModel.passwordCellViewModel.input.value = "changed meanwhile"
			}
		}

		try await viewModel.unlockVault()

		XCTAssertEqual("PW", vaultManagerMock.verifyPasswordForVaultUIDReceivedArguments?.password)
		XCTAssertEqual("Vault1", vaultManagerMock.verifyPasswordForVaultUIDReceivedArguments?.vaultUID)
		XCTAssertEqual("PW", passwordManagerMock.setPasswordForVaultUIDReceivedArguments?.password)
		XCTAssertEqual("Vault1", passwordManagerMock.setPasswordForVaultUIDReceivedArguments?.vaultUID)
	}

	func testRejectedPasswordIsNotSavedForFaceID() async {
		vaultManagerMock.verifyPasswordForVaultUIDThrowableError = MasterkeyFileError.invalidPassphrase
		await XCTAssertThrowsAsyncError(try await viewModel.unlockVault()) { error in
			XCTAssertEqual(.invalidPassphrase, error as? MasterkeyFileError)
		}
		XCTAssertFalse(passwordManagerMock.setPasswordForVaultUIDCalled)
	}

	func testCheckedPasswordContinues() async throws {
		let viewController = VaultDetailUnlockVaultViewController(viewModel: viewModel)
		let coordinator = VaultPasswordVerifyingCoordinatorStub()
		viewController.coordinator = coordinator
		let window = try showInWindow(UINavigationController(rootViewController: viewController))
		defer {
			window.isHidden = true
		}
		viewController.confirm()
		try await waitUntil { coordinator.verifiedVaultPasswordCallsCount == 1 }
		XCTAssert(passwordManagerMock.setPasswordForVaultUIDCalled)
	}

	func testRefusedLoginAsksToSignInAgain() async throws {
		vaultManagerMock.verifyPasswordForVaultUIDThrowableError = CloudProviderError.unauthorized
		let viewController = VaultDetailUnlockVaultViewController(viewModel: viewModel)
		let window = try showInWindow(UINavigationController(rootViewController: viewController))
		defer {
			window.isHidden = true
		}
		try await assertSignInIsRequested(for: vault, by: viewController, signInStatusManagerMock: signInStatusManagerMock) {
			viewController.confirm()
		}
		XCTAssertFalse(passwordManagerMock.setPasswordForVaultUIDCalled)
	}
}

private class VaultPasswordVerifyingCoordinatorStub: Coordinator, VaultPasswordVerifying {
	var navigationController = UINavigationController()
	var childCoordinators = [Coordinator]()
	private(set) var verifiedVaultPasswordCallsCount = 0

	func start() {}

	func verifiedVaultPassword() {
		verifiedVaultPasswordCallsCount += 1
	}

	func cancel() {}
}
