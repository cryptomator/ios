//
//  LegacyOAuthLoginKeychainTests.swift
//  CryptomatorCommonHostedTests
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore

/// The app kept these logins in its own keychain items before cloud-access-swift 5.0, in the formats of the Box and pCloud SDKs.
class LegacyOAuthLoginKeychainTests: XCTestCase {
	func testBoxLoginStoredByBoxSDKIsFound() throws {
		let userID = "legacy-box-test-\(UUID().uuidString)"
		XCTAssertFalse(try OAuthLogins.hasStoredLogin(for: .box, accountUID: userID))
		let boxSDKAccessToken = Data(#"{"access_token":"fake-box-access-token","expires_in":3600,"token_type":"bearer","refresh_token":"fake-box-refresh-token"}"#.utf8)
		try CryptomatorKeychain.box.set(userID, value: boxSDKAccessToken)
		addTeardownBlock {
			try CryptomatorKeychain.box.delete(userID)
		}

		XCTAssertTrue(try OAuthLogins.hasStoredLogin(for: .box, accountUID: userID))
	}

	func testPCloudLoginStoredByPCloudSDKIsFound() throws {
		let numericUserID = UInt32.random(in: 1_000_000_000 ... UInt32.max)
		let userID = String(numericUserID)
		XCTAssertFalse(try OAuthLogins.hasStoredLogin(for: .pCloud, accountUID: userID))
		let pCloudSDKUser = Data(#"{"id":\#(numericUserID),"token":"fake-pcloud-token","serverRegionId":2,"httpAPIHostName":"eapi.pcloud.com"}"#.utf8)
		try CryptomatorKeychain.pCloud.set(userID, value: pCloudSDKUser)
		addTeardownBlock {
			try CryptomatorKeychain.pCloud.delete(userID)
		}

		XCTAssertTrue(try OAuthLogins.hasStoredLogin(for: .pCloud, accountUID: userID))
	}
}
