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
	private var vaultLockingMock: VaultLockingMock!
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
		vaultLockingMock = VaultLockingMock()

		fileProviderConnectorMock.getXPCServiceNameDomainClosure = { serviceName, _ in
			switch serviceName {
			case .maintenanceModeHelper:
				return self.maintenanceHelperMock!
			case .vaultLocking:
				return self.vaultLockingMock!
			default:
				XCTFail("Get XPC called for unexpected serviceName: \(serviceName)")
				return MockError.notMocked
			}
		}
	}

	func testChangePassword() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel()
			let newPassword = "Password"
			self.setNewPassword(newPassword)
			self.setNewPasswordConfirmation(newPassword)

			let maintenanceModeEnabled = XCTestExpectation()
			let maintenanceModeDisabled = XCTestExpectation()
			self.maintenanceHelperMock.enableMaintenanceModeReplyClosure = {
				maintenanceModeEnabled.fulfill()
				$0(nil)
			}
			self.maintenanceHelperMock.disableMaintenanceModeReplyClosure = {
				maintenanceModeDisabled.fulfill()
				$0(nil)
			}

			try await self.viewModel.changePassword()

			await self.fulfillment(of: [maintenanceModeEnabled, maintenanceModeDisabled], timeout: 5.0, enforceOrder: true)

			XCTAssertEqual(1, self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDCallsCount)
			XCTAssertEqual("OldPassword", self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments?.oldPassphrase)
			XCTAssertEqual(newPassword, self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments?.newPassphrase)
			XCTAssertEqual(self.vault.vaultUID, self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments?.vaultUID)

			XCTAssertEqual(1, self.vaultLockingMock.lockedVaults.count)
			XCTAssertTrue(self.vaultLockingMock.lockedVaults.contains(NSFileProviderDomainIdentifier(self.vault.vaultUID)))
			XCTAssertFalse(self.vaultManagerMock.resetPassphraseMasterkeyNewPassphraseForVaultUIDCalled)
		})
	}

	func testChangePasswordWithRecoveryKeyResetsPassphraseOfLockedVault() async throws {
		let masterkey = try Masterkey.createNew()
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel(authorization: .recoveryKey(masterkey))
			self.setNewPassword("Password")
			self.setNewPasswordConfirmation("Password")
			self.maintenanceHelperMock.enableMaintenanceModeReplyClosure = { $0(nil) }
			self.maintenanceHelperMock.disableMaintenanceModeReplyClosure = { $0(nil) }
			self.vaultManagerMock.resetPassphraseMasterkeyNewPassphraseForVaultUIDClosure = { _, _, vaultUID in
				XCTAssertTrue(self.maintenanceHelperMock.enableMaintenanceModeReplyCalled)
				XCTAssertFalse(self.maintenanceHelperMock.disableMaintenanceModeReplyCalled)
				XCTAssertEqual([NSFileProviderDomainIdentifier(vaultUID)], self.vaultLockingMock.lockedVaults)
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

			self.maintenanceHelperMock.enableMaintenanceModeReplyClosure = { $0(MaintenanceModeError.runningCloudTask as NSError) }

			await XCTAssertThrowsAsyncError(try await self.viewModel.changePassword()) { error in
				XCTAssertEqual(.runningCloudTask, error as? MaintenanceModeError)
			}
			XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)
			XCTAssertFalse(self.maintenanceHelperMock.disableMaintenanceModeReplyCalled)
		})
	}

	func testDisableMaintenanceModeAfterChangePassphraseFailed() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			self.viewModel = self.createViewModel()
			let maintenanceModeEnabled = XCTestExpectation()
			let maintenanceModeDisabled = XCTestExpectation()
			self.maintenanceHelperMock.enableMaintenanceModeReplyClosure = {
				maintenanceModeEnabled.fulfill()
				$0(nil)
			}
			self.maintenanceHelperMock.disableMaintenanceModeReplyClosure = {
				maintenanceModeDisabled.fulfill()
				$0(nil)
			}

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

			XCTAssertEqual(1, self.vaultLockingMock.lockedVaults.count)
			XCTAssertTrue(self.vaultLockingMock.lockedVaults.contains(NSFileProviderDomainIdentifier(self.vault.vaultUID)))
			await self.fulfillment(of: [maintenanceModeEnabled, maintenanceModeDisabled], timeout: 5.0, enforceOrder: true)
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

			XCTAssertFalse(maintenanceHelperMock.enableMaintenanceModeReplyCalled)
			XCTAssertFalse(maintenanceHelperMock.disableMaintenanceModeReplyCalled)

			XCTAssertFalse(self.vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDCalled)

			XCTAssert(self.vaultLockingMock.lockedVaults.isEmpty)
		}
	}

	private func setNewPassword(_ password: String) {
		viewModel.newPasswordForm.passwordCellViewModel.input.value = password
	}

	private func setNewPasswordConfirmation(_ password: String) {
		viewModel.newPasswordForm.confirmationCellViewModel.input.value = password
	}
}
