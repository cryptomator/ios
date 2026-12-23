//
//  CreateNewVaultPasswordViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 18.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class CreateNewVaultPasswordViewModelTests: XCTestCase {
	private var vaultManagerMock: CryptomatorCommonCore.VaultManagerMock!
	private var viewModel: CreateNewVaultPasswordViewModel!
	private let vaultPath = CloudPath("/Vault")
	private let account = CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox)
	private let vaultUID = "12345"

	override func setUp() async throws {
		try await super.setUp()
		vaultManagerMock = CryptomatorCommonCore.VaultManagerMock()
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReturnValue = "ad at assume"
		viewModel = CreateNewVaultPasswordViewModel(vaultPath: vaultPath, account: account, vaultUID: vaultUID, vaultManager: vaultManagerMock)
	}

	func testCreateNewVault() async throws {
		let password = "TestPassword"

		setPassword(password)
		setConfirmPassword(password)
		let recoveryKey = try await viewModel.createNewVault()
		XCTAssertEqual("ad at assume", recoveryKey)
		XCTAssertEqual(1, vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordCallsCount)
		let createdVault = try XCTUnwrap(vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReceivedArguments)
		XCTAssertEqual(vaultUID, createdVault.vaultUID)
		XCTAssertEqual("1", createdVault.delegateAccountUID)
		XCTAssertEqual(vaultPath, createdVault.vaultPath)
		XCTAssertEqual(password, createdVault.password)
	}

	func testRetriedCreationKeepsVaultConfig() async throws {
		setPassword("TestPassword")
		setConfirmPassword("TestPassword")
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordClosure = { _, _, _, _, _ in throw CloudProviderError.noInternetConnection }
		await XCTAssertThrowsAsyncError(try await viewModel.createNewVault())
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordClosure = nil
		_ = try await viewModel.createNewVault()

		let vaultIDs = vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReceivedInvocations.map(\.vaultConfig.id)
		XCTAssertEqual(2, vaultIDs.count)
		XCTAssertEqual(1, Set(vaultIDs).count)
		XCTAssertEqual(viewModel.newPasswordForm.entry, .password(vaultName: "Vault", vaultID: vaultIDs[0]))
	}

	func testCreateNewVaultWithEmptyPassword() async {
		XCTAssert(viewModel.newPasswordForm.password.isEmpty)
		await XCTAssertThrowsAsyncError(try await viewModel.createNewVault()) { error in
			guard case NewPasswordError.emptyPassword = error else {
				XCTFail("Threw wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordCalled)
	}

	private func setPassword(_ password: String) {
		viewModel.newPasswordForm.passwordCellViewModel.input.value = password
	}

	private func setConfirmPassword(_ password: String) {
		viewModel.newPasswordForm.confirmationCellViewModel.input.value = password
	}
}
