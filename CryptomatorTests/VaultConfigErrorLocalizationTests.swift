//
//  VaultConfigErrorLocalizationTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest

class VaultConfigErrorLocalizationTests: XCTestCase {
	func testErrorsHaveReadableTexts() {
		let incompleteHubConfigKey = "hubAuthentication.error.incompleteHubConfig"
		let testCases: [(error: Error, key: String)] = [
			(VaultConfigFileError.unreadable, "vaultConfigFile.error.unreadable"),
			(VaultConfigFileError.keyMismatch, "vaultConfigFile.error.keyMismatch"),
			(HubAuthenticationViewModelError.missingHubConfig, incompleteHubConfigKey),
			(CryptomatorHubAuthenticatorError.invalidVaultConfig, incompleteHubConfigKey),
			(CryptomatorHubAuthenticatorError.invalidHubConfig, incompleteHubConfigKey),
			(CryptomatorHubAuthenticatorError.invalidBaseURL, incompleteHubConfigKey),
			(HubHostTrustError.invalidURL("https:///"), incompleteHubConfigKey)
		]
		for testCase in testCases {
			let text = LocalizedString.getValue(testCase.key)
			XCTAssertNotEqual(testCase.key, text)
			XCTAssertEqual(text, testCase.error.localizedDescription)
		}
	}
}
