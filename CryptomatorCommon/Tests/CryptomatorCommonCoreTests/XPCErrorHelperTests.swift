//
//  XPCErrorHelperTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest

class XPCErrorHelperTests: XCTestCase {
	func testBridgedErrorKeepsLocalizedDescriptionAcrossSecureCoding() throws {
		for error in [MaintenanceModeError.runningCloudTask, .waitingChanges] {
			let decodedError = try secureCodingRoundTrip(XPCErrorHelper.bridgeError(error))
			XCTAssertEqual((error as NSError).code, decodedError.code)
			XCTAssertEqual(error.localizedDescription, decodedError.userInfo[NSLocalizedDescriptionKey] as? String)
		}
	}

	func testUnbridgedErrorLosesLocalizedDescriptionAcrossSecureCoding() throws {
		let decodedError = try secureCodingRoundTrip(MaintenanceModeError.runningCloudTask as NSError)
		XCTAssertNil(decodedError.userInfo[NSLocalizedDescriptionKey])
	}

	private func secureCodingRoundTrip(_ error: NSError) throws -> NSError {
		let data = try NSKeyedArchiver.archivedData(withRootObject: error, requiringSecureCoding: true)
		return try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(ofClass: NSError.self, from: data))
	}
}
