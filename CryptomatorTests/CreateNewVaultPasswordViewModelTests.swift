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
		vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainReturnValue = "ad at assume"
		viewModel = CreateNewVaultPasswordViewModel(vaultPath: vaultPath, account: account, vaultUID: vaultUID, vaultManager: vaultManagerMock)
	}

	func testCreateNewVault() async throws {
		let password = "TestPassword"

		setPassword(password)
		setConfirmPassword(password)
		let recoveryKey = try await viewModel.createNewVault()
		XCTAssertEqual("ad at assume", recoveryKey)
		XCTAssertEqual(1, vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainCallsCount)
		let createdVault = try XCTUnwrap(vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainReceivedArguments)
		XCTAssertEqual(vaultUID, createdVault.vaultUID)
		XCTAssertEqual("1", createdVault.delegateAccountUID)
		XCTAssertEqual(vaultPath, createdVault.vaultPath)
		XCTAssertEqual(password, createdVault.password)
		XCTAssertFalse(createdVault.storePasswordInKeychain)
	}

	func testCreateNewVaultWithEmptyPassword() async {
		guard let passwordCellViewModel = viewModel.sections[0].elements.first as? TextFieldCellViewModel else {
			XCTFail("No passwordCellViewModel")
			return
		}
		XCTAssert(passwordCellViewModel.input.value.isEmpty)
		await XCTAssertThrowsAsyncError(try await viewModel.createNewVault()) { error in
			guard case CreateNewVaultPasswordViewModelError.emptyPassword = error else {
				XCTFail("Threw wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainCalled)
	}

	// MARK: - validatePassword

	func testValidatePassword() throws {
		let password = "TestPassword"

		setPassword(password)
		setConfirmPassword(password)
		try viewModel.validatePassword()
	}

	func testValidatePasswordWithEmptyConfirmingPassword() throws {
		let password = "TestPassword"

		setPassword(password)
		guard let confirmPasswordCellViewModel = viewModel.sections[1].elements.first as? TextFieldCellViewModel else {
			XCTFail("No confirmPasswordCellViewModel")
			return
		}
		XCTAssert(confirmPasswordCellViewModel.input.value.isEmpty)
		XCTAssertThrowsError(try viewModel.validatePassword()) { error in
			guard case CreateNewVaultPasswordViewModelError.nonMatchingPasswords = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssertFalse(self.vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainCalled)
		}
	}

	func testCreateNewVaultWithNonMatchingNonEmptyPasswords() throws {
		let password = "TestPassword"

		setPassword(password)
		setConfirmPassword("\(password)a")
		XCTAssertThrowsError(try viewModel.validatePassword()) { error in
			guard case CreateNewVaultPasswordViewModelError.nonMatchingPasswords = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssertFalse(self.vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainCalled)
		}
	}

	// MARK: Password Length

	func testCreateNewVaultWithTooShortPassword() throws {
		let password = "1234567"

		setPassword(password)
		setConfirmPassword(password)
		XCTAssertThrowsError(try viewModel.validatePassword()) { error in
			guard case CreateNewVaultPasswordViewModelError.tooShortPassword = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssertFalse(self.vaultManagerMock.createNewVaultWithVaultUIDDelegateAccountUIDVaultPathPasswordStorePasswordInKeychainCalled)
		}
	}

	private func setPassword(_ password: String) {
		guard let passwordCellViewModel = viewModel.sections[0].elements.first as? TextFieldCellViewModel else {
			XCTFail("No passwordCellViewModel")
			return
		}
		passwordCellViewModel.input.value = password
	}

	private func setConfirmPassword(_ password: String) {
		guard let confirmPasswordCellViewModel = viewModel.sections[1].elements.first as? TextFieldCellViewModel else {
			XCTFail("No confirmPasswordCellViewModel")
			return
		}
		confirmPasswordCellViewModel.input.value = password
	}
}
