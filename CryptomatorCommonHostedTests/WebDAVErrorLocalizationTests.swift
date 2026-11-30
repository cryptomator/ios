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
}
