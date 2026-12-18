//
//  WebDAVErrorLocalizationTests.swift
//  CryptomatorCommonHostedTests
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore

class WebDAVErrorLocalizationTests: XCTestCase {
	func testForbiddenReadsInsufficientRights() {
		XCTAssertEqual("Insufficient rights to requested resource.", WebDAVError.httpError(statusCode: 403).localizedDescription)
	}

	func testUnexpectedResponseHasItsOwnText() {
		XCTAssertEqual("There was an unexpected network response.", WebDAVError.unexpectedResponse.localizedDescription)
	}

	func testCloudProviderAccountErrorTexts() {
		XCTAssertEqual("This account could not be found.", CloudProviderAccountError.accountNotFoundError.localizedDescription)
		XCTAssertEqual("The credentials for this account are missing on this device. Edit the account to enter them again.", CloudProviderAccountError.credentialMissing.localizedDescription)
		XCTAssertEqual("This login doesn't hold this account's vaults. Check the server and login details.", CloudProviderAccountError.loginHoldsOtherVaults.localizedDescription)
	}
}
