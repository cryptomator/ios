//
//  PurchaseErrorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import StoreKit
import XCTest
@testable import Cryptomator

@MainActor
class PurchaseErrorTests: XCTestCase {
	func testMapsSKErrors() {
		assertMapping(SKError(.paymentCancelled), to: .paymentCancelled)
		assertMapping(SKError(.paymentNotAllowed), to: .paymentNotAllowed)
		assertMapping(SKError(.unknown), to: .unknown)
	}

	func testMapsCancelledAppStoreSyncToPaymentCancelled() {
		assertMapping(StoreKitError.userCancelled, to: .paymentCancelled)
	}

	func testMapsOtherStoreKitErrorsToUnknown() {
		assertMapping(StoreKitError.networkError(URLError(.notConnectedToInternet)), to: .unknown)
	}

	func testMapsUnverifiedEntitlementsToUnknown() {
		assertMapping(PremiumManagerError.unverifiedEntitlements, to: .unknown)
	}

	func testPassesOtherErrorsThrough() {
		XCTAssertTrue(PurchaseError.map(MockError.notMocked) is MockError)
	}

	private func assertMapping(_ error: Error, to expectedError: PurchaseError, file: StaticString = #filePath, line: UInt = #line) {
		let mappedError = PurchaseError.map(error) as? PurchaseError
		XCTAssertEqual(expectedError, mappedError, file: file, line: line)
	}
}
