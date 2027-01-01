//
//  WebDAVAuthenticationViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore

@MainActor
class WebDAVAuthenticationViewControllerTests: XCTestCase {
	func testPasswordIsRemovedWhileFormIsHidden() {
		let viewModel = WebDAVAuthenticationViewModel()
		viewModel.password = "secret"
		let viewController = WebDAVAuthenticationViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()

		viewController.beginAppearanceTransition(true, animated: false)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.password)

		viewController.beginAppearanceTransition(false, animated: true)
		XCTAssert(viewModel.password.isEmpty)

		// A cancelled swipe brings the form back.
		viewController.beginAppearanceTransition(true, animated: true)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.password)
	}

	func testFormAsksAboutChangedVaults() async throws {
		let validationHelperMock = TLSCertificateValidationHelpingMock()
		validationHelperMock.validateUrlReturnValue = TLSCertificate(data: Data(), isTrusted: true, fingerprint: "")
		let credentialManagerMock = ServerCredentialManagerMock<WebDAVCredential>()
		let vaultManagerMock = VaultManagerMock()
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work"]
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "pass", allowedCertificate: nil)
		let viewModel = WebDAVAuthenticationViewModel(credential: credential, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: CloudProviderUpdatingMock(), vaultManager: vaultManagerMock)
		viewModel.verifyCredential = { _ in }

		try await assertAsksAboutChangedVaults(WebDAVAuthenticationViewController(viewModel: viewModel),
		                                       logIn: viewModel.saveAccount,
		                                       isLoggingIn: { viewModel.state == .authenticating },
		                                       savedLoginsCount: { credentialManagerMock.saveCredentialReceivedInvocations.count })
	}
}
