//
//  ShowRecoveryKeyViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import LocalAuthentication
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class ShowRecoveryKeyViewModelTests: XCTestCase {
	private var passwordManagerMock: CryptomatorCommonCore.VaultPasswordManagerMock!
	private var contextMock: LAContextMock!
	private var viewModel: ShowRecoveryKeyViewModel!

	override func setUp() async throws {
		try await super.setUp()
		passwordManagerMock = CryptomatorCommonCore.VaultPasswordManagerMock()
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = true
		passwordManagerMock.getPasswordForVaultUIDContextReturnValue = "PW"
		contextMock = LAContextMock()
		viewModel = createViewModel(cloudProviderType: .dropbox)
	}

	func testGetSavedPassword() async {
		let savedPassword = await viewModel.getSavedPassword()
		XCTAssertEqual("PW", savedPassword)
		XCTAssertEqual([.deviceOwnerAuthenticationWithBiometrics], contextMock.evaluatedPolicies)
		XCTAssertEqual("Vault1", passwordManagerMock.getPasswordForVaultUIDContextReceivedArguments?.vaultUID)
		XCTAssertIdentical(contextMock, passwordManagerMock.getPasswordForVaultUIDContextReceivedArguments?.context)
	}

	func testGetSavedPasswordWithoutSavedPasswordDoesNotPrompt() async {
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = false
		let savedPassword = await viewModel.getSavedPassword()
		XCTAssertNil(savedPassword)
		XCTAssert(contextMock.evaluatedPolicies.isEmpty)
	}

	func testGetSavedPasswordAfterCancelledPrompt() async {
		contextMock.evaluatePolicyError = LAError(.userCancel)
		let savedPassword = await viewModel.getSavedPassword()
		XCTAssertNil(savedPassword)
		XCTAssertFalse(passwordManagerMock.getPasswordForVaultUIDContextCalled)
	}

	func testGetSavedPasswordWithUnavailableBiometrics() async {
		contextMock.canEvaluatePolicyReturnValue = false
		let savedPassword = await viewModel.getSavedPassword()
		XCTAssertNil(savedPassword)
		XCTAssert(contextMock.evaluatedPolicies.isEmpty)
	}

	/// Signing in again mints a new account for S3 and WebDAV, so the alert must not ask for it.
	func testAccountAccessDeniedAlertNamesRecoveryPerProvider() {
		for (cloudProviderType, titleKey, messageKey) in [(CloudProviderType.dropbox, "cloudProvider.error.unauthorized.reauth.title", "cloudProvider.error.unauthorized.reauth.message"), (.s3(type: .custom), "vaultList.cell.accountAccessDenied", "vaultDetail.signIn.editAccount.footer"), (.webDAV(type: .custom), "vaultList.cell.accountAccessDenied", "vaultDetail.signIn.editAccount.footer")] {
			let alert = createViewModel(cloudProviderType: cloudProviderType).accountAccess.deniedAlert
			XCTAssertEqual(LocalizedString.getValue(titleKey), alert.title, "\(cloudProviderType)")
			XCTAssertEqual(String(format: LocalizedString.getValue(messageKey), cloudProviderType.localizedString()), alert.message, "\(cloudProviderType)")
		}
	}

	private func createViewModel(cloudProviderType: CloudProviderType) -> ShowRecoveryKeyViewModel {
		let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: "1", vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		let vault = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: cloudProviderType), vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: "Vault1"))
		return ShowRecoveryKeyViewModel(vault: vault, passwordManager: passwordManagerMock, context: contextMock)
	}
}

/// @unchecked Sendable: test double, never touched concurrently
final class LAContextMock: LAContext, @unchecked Sendable {
	var canEvaluatePolicyReturnValue = true
	var evaluatePolicyError: Error?
	var evaluatedPolicies = [LAPolicy]()

	override var biometryType: LABiometryType {
		return .faceID
	}

	override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
		return canEvaluatePolicyReturnValue
	}

	override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping @Sendable (Bool, Error?) -> Void) {
		evaluatedPolicies.append(policy)
		reply(evaluatePolicyError == nil, evaluatePolicyError)
	}
}
