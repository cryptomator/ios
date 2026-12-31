//
//  ChangePasswordViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 28.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import CryptomatorFileProvider
import Dependencies
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class ChangePasswordViewModelTests: XCTestCase {
	private var vaultManagerMock: VaultManagerMock!
	private var fileProviderConnectorMock: CryptomatorCommonCore.FileProviderConnectorMock!
	private var viewModel: ChangePasswordViewModel!
	private var vault: VaultInfo!
	private var maintenanceHelperMock: MaintenanceModeHelperMock!

	override func setUp() async throws {
		try await super.setUp()
		setupMocks()
		vault = createDropboxVault(vaultUID: UUID().uuidString)
	}

	private func setupMocks() {
		vaultManagerMock = VaultManagerMock()
		fileProviderConnectorMock = CryptomatorCommonCore.FileProviderConnectorMock()
		maintenanceHelperMock = MaintenanceModeHelperMock()

		fileProviderConnectorMock.connections.setProxy(maintenanceHelperMock!, for: .maintenanceModeHelper)
	}

	func testChangePassword() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel()
			let newPassword = "Password"
			self.setNewPassword(newPassword)
			self.setNewPasswordConfirmation(newPassword)

			self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDClosure = { _, _, _ in
				XCTAssert(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			}

			try await self.viewModel.changePassword()

			XCTAssertEqual(1, self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDCallsCount)
			XCTAssertEqual("OldPassword", self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments?.oldPassphrase)
			XCTAssertEqual(newPassword, self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments?.newPassphrase)
			XCTAssertEqual(self.vault.vaultUID, self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments?.vaultUID)

			XCTAssertFalse(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			XCTAssertEqual([NSFileProviderDomainIdentifier(self.vault.vaultUID)], Set(self.fileProviderConnectorMock.connections.openedDomainIdentifiers(for: .maintenanceModeHelper)))
			XCTAssertEqual([false], self.maintenanceHelperMock.enableMaintenanceModeReceivedMovesVault)
			XCTAssertFalse(self.vaultManagerMock.resetPassphraseMasterkeyNewPassphraseForVaultUIDCalled)
		})
	}

	func testChangePasswordWithRecoveryKeyResetsPassphraseInMaintenanceMode() async throws {
		let masterkey = try Masterkey.createNew()
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel(authorization: .recoveryKey(masterkey))
			self.setNewPassword("Password")
			self.setNewPasswordConfirmation("Password")
			self.vaultManagerMock.resetPassphraseMasterkeyNewPassphraseForVaultUIDClosure = { _, _, _ in
				XCTAssert(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			}

			try await self.viewModel.changePassword()

			let receivedArguments = try XCTUnwrap(self.vaultManagerMock.resetPassphraseMasterkeyNewPassphraseForVaultUIDReceivedArguments)
			XCTAssertIdentical(masterkey, receivedArguments.masterkey)
			XCTAssertEqual("Password", receivedArguments.newPassphrase)
			XCTAssertEqual(self.vault.vaultUID, receivedArguments.vaultUID)
			XCTAssertFalse(self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDCalled)
		})
	}

	func testEnableMaintenanceModeFailed() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel()
			let newPassword = "Password"
			self.setNewPassword(newPassword)
			self.setNewPasswordConfirmation(newPassword)

			self.maintenanceHelperMock.enableMaintenanceModeClosure = { _, reply in reply(MaintenanceModeError.runningCloudTask as NSError) }

			await XCTAssertThrowsAsyncError(try await self.viewModel.changePassword()) { error in
				XCTAssertEqual(.runningCloudTask, error as? MaintenanceModeError)
			}
			XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)
			XCTAssertFalse(self.maintenanceHelperMock.disableMaintenanceModeCalled)
		})
	}

	func testDisableMaintenanceModeAfterChangePassphraseFailed() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel()
			self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDThrowableError = MasterkeyFileError.invalidPassphrase

			let newPassword = "Password"
			self.setNewPassword(newPassword)
			self.setNewPasswordConfirmation(newPassword)

			await XCTAssertThrowsAsyncError(try await self.viewModel.changePassword()) { error in
				guard case MasterkeyFileError.invalidPassphrase = error else {
					XCTFail("Threw the wrong error: \(error)")
					return
				}
			}

			XCTAssert(self.maintenanceHelperMock.enableMaintenanceModeCalled)
			XCTAssertFalse(self.maintenanceHelperMock.isMaintenanceModeEnabled)
		})
	}

	func testChangePasswordFailForEmptyNewPassword() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel()
			self.setNewPasswordConfirmation("Password")
			try await self.checkChangePasswordFail(with: NewPasswordError.emptyPassword)

			self.setNewPassword("")
			try await self.checkChangePasswordFail(with: NewPasswordError.emptyPassword)
		})
	}

	// MARK: Return Button Support

	func testReturnButtonSupport() {
		withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			self.viewModel = self.createViewModel()
			let newPasswordViewModel = self.viewModel.newPasswordForm.passwordCellViewModel
			let newPasswordConfirmationViewModel = self.viewModel.newPasswordForm.confirmationCellViewModel
			XCTAssert(newPasswordViewModel.isInitialFirstResponder)
			XCTAssertFalse(newPasswordConfirmationViewModel.isInitialFirstResponder)
			let lastReturnButtonPressedRecorder = self.viewModel.lastReturnButtonPressed.recordNext(1)

			let newPWConfirmationBecomeFirstResponderRecorder = newPasswordConfirmationViewModel.startListeningToBecomeFirstResponder().recordNext(1)

			newPasswordViewModel.returnButtonPressed()
			self.wait(for: newPWConfirmationBecomeFirstResponderRecorder)
			newPasswordConfirmationViewModel.returnButtonPressed()
			self.wait(for: lastReturnButtonPressedRecorder)
		}
	}

	private func createViewModel(authorization: ChangePasswordAuthorization = .currentPassword("OldPassword")) -> ChangePasswordViewModel {
		let domain = NSFileProviderDomain(vaultUID: vault.vaultUID, displayName: vault.vaultName)
		return ChangePasswordViewModel(vault: vault, domain: domain, authorization: authorization, passwordManagerEntry: .password(vaultName: vault.vaultName, vaultID: "3F2A"), vaultManager: vaultManagerMock)
	}

	private func checkChangePasswordFail(with expectedError: Error) async throws {
		await XCTAssertThrowsAsyncError(try await viewModel.changePassword()) { error in
			XCTAssertEqual(expectedError as NSError, error as NSError)

			XCTAssertFalse(maintenanceHelperMock.enableMaintenanceModeCalled)
			XCTAssertFalse(maintenanceHelperMock.disableMaintenanceModeCalled)

			XCTAssertFalse(self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDCalled)
		}
	}

	private func setNewPassword(_ password: String) {
		viewModel.newPasswordForm.passwordCellViewModel.input.value = password
	}

	private func setNewPasswordConfirmation(_ password: String) {
		viewModel.newPasswordForm.confirmationCellViewModel.input.value = password
	}
}
