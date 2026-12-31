//
//  ReplacedVersionProtectionTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest
@testable import CryptomatorFileProvider

class ReplacedVersionProtectionTests: XCTestCase {
	private let deadline = Date(timeIntervalSinceReferenceDate: 1000)
	private let newDeadline = Date(timeIntervalSinceReferenceDate: 2000)

	// MARK: Accesses

	func testAccessByIdentifier() {
		assertProtection(.weak(saveDeadline: newDeadline), after: .byIdentifier, from: .full)
		assertProtection(.weak(saveDeadline: newDeadline), after: .byIdentifier, from: .weak(saveDeadline: deadline))
		assertProtection(.ended(saveDeadline: deadline), after: .byIdentifier, from: .ended(saveDeadline: deadline))
		assertProtection(.none, after: .byIdentifier, from: .none)
	}

	func testAccessByPath() {
		assertProtection(.ended(saveDeadline: newDeadline), after: .byPath, from: .full)
		assertProtection(.ended(saveDeadline: newDeadline), after: .byPath, from: .weak(saveDeadline: deadline))
		assertProtection(.none, after: .byPath, from: .ended(saveDeadline: deadline))
		assertProtection(.none, after: .byPath, from: .none)
	}

	func testUnrecordedAccess() {
		let cases: [(ReplacedVersionProtection, expected: ReplacedVersionProtection)] = [
			(.full, .full),
			(.weak(saveDeadline: deadline), .full),
			(.ended(saveDeadline: deadline), .ended(saveDeadline: deadline)),
			(.none, .none)
		]
		for (protection, expected) in cases {
			XCTAssertEqual(expected, protection.assumingUnrecordedAccess(), "\(protection)")
		}
	}

	// MARK: Saves

	func testSaveBeforeTheDeadline() {
		let savedAt = deadline.addingTimeInterval(-0.001)
		assertJudgment(.full, of: .full, savedAt: savedAt)
		assertJudgment(.full, of: .weak(saveDeadline: deadline), savedAt: savedAt)
		assertJudgment(.full, of: .ended(saveDeadline: deadline), savedAt: savedAt)
		assertJudgment(.none, of: .none, savedAt: savedAt)
	}

	func testSaveFromTheDeadlineOn() {
		for savedAt in [deadline, deadline.addingTimeInterval(0.001)] {
			assertJudgment(.full, of: .full, savedAt: savedAt)
			assertJudgment(.none, of: .weak(saveDeadline: deadline), savedAt: savedAt)
			assertJudgment(.none, of: .ended(saveDeadline: deadline), savedAt: savedAt)
			assertJudgment(.none, of: .none, savedAt: savedAt)
		}
	}

	func testSaveAtAnUnknownTime() {
		assertJudgment(.full, of: .full, savedAt: nil)
		assertJudgment(.full, of: .weak(saveDeadline: deadline), savedAt: nil)
		assertJudgment(.full, of: .ended(saveDeadline: deadline), savedAt: nil)
		assertJudgment(.none, of: .none, savedAt: nil)
	}

	private func assertProtection(_ expected: ReplacedVersionProtection, after kind: FileAccessKind, from protection: ReplacedVersionProtection, line: UInt = #line) {
		XCTAssertEqual(expected, protection.after(kind, saveDeadline: newDeadline), "\(protection)", line: line)
	}

	private func assertJudgment(_ expected: ReplacedVersionProtection, of protection: ReplacedVersionProtection, savedAt: Date?, line: UInt = #line) {
		XCTAssertEqual(expected, protection.judged(savedAt: savedAt), "\(protection), saved at \(String(describing: savedAt))", line: line)
	}
}
