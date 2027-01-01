//
//  S3AuthenticationViewControllerTests.swift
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
class S3AuthenticationViewControllerTests: XCTestCase {
	func testSecretKeyIsRemovedWhileFormIsHidden() {
		let viewModel = S3AuthenticationViewModel()
		viewModel.secretKey = "secret"
		let viewController = S3AuthenticationViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()

		viewController.beginAppearanceTransition(true, animated: false)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.secretKey)

		viewController.beginAppearanceTransition(false, animated: true)
		XCTAssert(viewModel.secretKey.isEmpty)

		// A cancelled swipe brings the form back.
		viewController.beginAppearanceTransition(true, animated: true)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.secretKey)
	}

	func testFormAsksAboutChangedVaults() async throws {
		let verifierMock = S3CredentialVerifierTypeMock()
		verifierMock.verifyCredentialClosure = { $0 }
		let credentialManagerMock = S3CredentialManagerTypeMock()
		let vaultManagerMock = VaultManagerMock()
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work"]
		let credential = try S3Credential(accessKey: "access", secretKey: "secret", url: XCTUnwrap(URL(string: "https://example.com")), bucket: "bucket", region: "region", identifier: "account-1")
		let viewModel = S3AuthenticationViewModel(displayName: "S3", credential: credential, verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: CloudProviderUpdatingMock(), vaultManager: vaultManagerMock)

		try await assertAsksAboutChangedVaults(S3AuthenticationViewController(viewModel: viewModel),
		                                       logIn: viewModel.saveS3Credential,
		                                       isLoggingIn: { if case .verifyingCredentials = viewModel.loginState { true } else { false } },
		                                       savedLoginsCount: { credentialManagerMock.saveCredentialDisplayNameCallsCount })
	}
}
