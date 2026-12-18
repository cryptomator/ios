//
//  CaseIterableNextTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest

class CaseIterableNextTests: XCTestCase {
	private enum Field: CaseIterable {
		case first
		case second
		case third
		case fourth
	}

	func testNextWhereSkipsExcludedCases() {
		XCTAssertEqual(.fourth, Field.first.next(where: { $0 == .fourth }))
		XCTAssertEqual(.second, Field.first.next(where: { _ in true }))
	}

	func testNextWhereReturnsNilWithoutIncludedLaterCase() {
		XCTAssertNil(Field.third.next(where: { $0 == .first }))
		XCTAssertNil(Field.fourth.next(where: { _ in true }))
	}
}
