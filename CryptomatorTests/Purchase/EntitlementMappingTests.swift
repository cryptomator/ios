//
//  EntitlementMappingTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest
@testable import Cryptomator

class EntitlementMappingTests: XCTestCase {
	private let originalPurchaseDate = Date(timeIntervalSince1970: 1_700_000_000)

	func testVerifiedKnownProductsMapToEntitlements() {
		for productIdentifier in ProductIdentifier.allCases {
			let mapping = Entitlement.map(productID: productIdentifier.rawValue, isVerified: true, revocationDate: nil, originalPurchaseDate: originalPurchaseDate)
			XCTAssertEqual(.entitlement(Entitlement(productIdentifier: productIdentifier, originalPurchaseDate: originalPurchaseDate)), mapping, "\(productIdentifier)")
		}
	}

	func testVerifiedUnknownProductIsIgnored() {
		let mapping = Entitlement.map(productID: "com.unknown.product", isVerified: true, revocationDate: nil, originalPurchaseDate: originalPurchaseDate)
		XCTAssertEqual(.ignored, mapping)
	}

	func testVerifiedRevokedProductIsIgnored() {
		let mapping = Entitlement.map(productID: ProductIdentifier.fullVersion.rawValue, isVerified: true, revocationDate: Date(), originalPurchaseDate: originalPurchaseDate)
		XCTAssertEqual(.ignored, mapping)
	}

	func testUnverifiedKnownProductIsUnverified() {
		let mapping = Entitlement.map(productID: ProductIdentifier.fullVersion.rawValue, isVerified: false, revocationDate: nil, originalPurchaseDate: originalPurchaseDate)
		XCTAssertEqual(.unverified, mapping)
	}

	func testUnverifiedRevokedKnownProductIsUnverified() {
		let mapping = Entitlement.map(productID: ProductIdentifier.fullVersion.rawValue, isVerified: false, revocationDate: Date(), originalPurchaseDate: originalPurchaseDate)
		XCTAssertEqual(.unverified, mapping)
	}

	func testUnverifiedUnknownProductIsUnverified() {
		let mapping = Entitlement.map(productID: "com.unknown.product", isVerified: false, revocationDate: nil, originalPurchaseDate: originalPurchaseDate)
		XCTAssertEqual(.unverified, mapping)
	}
}
