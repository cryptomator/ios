//
//  RecoveryKeyEncoderTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptoKit
import XCTest
@testable import CryptomatorCommonCore

class RecoveryKeyEncoderTests: XCTestCase {
	/// The test vector of the desktop and Android apps.
	func testEncodeMatchesOtherPlatforms() async {
		let rawKey: [UInt8] = [
			0xBB, 0x01, 0xE2, 0x56, 0xB7, 0x83, 0x6E, 0x6B, 0xF8, 0xEC, 0xAE, 0xE8, 0x67, 0x39, 0x70, 0x65,
			0xB1, 0xDC, 0x12, 0xA9, 0x76, 0x67, 0x6F, 0x5B, 0xAD, 0xB8, 0x05, 0xC4, 0xA0, 0x3B, 0x8B, 0x9E,
			0x29, 0x5D, 0x53, 0xE8, 0x1E, 0x8C, 0x4A, 0x2B, 0x9A, 0xF3, 0x65, 0x2D, 0xD5, 0x12, 0x13, 0xF1,
			0x1D, 0xE8, 0x10, 0x28, 0x2C, 0x1A, 0xE4, 0xC9, 0x38, 0x7A, 0x9E, 0xCE, 0xB1, 0x8B, 0xAD, 0x03
		]
		let expectedRecoveryKey = """
		pathway lift abuse plenty export texture gentleman landscape beyond ceiling around leaf cafe charity border breakdown victory surely \
		computer cat linger restrict infer crowd live computer true written amazed investor boot depth left theory snow whereby terminal weekly \
		reject happiness circuit partial cup ad
		"""
		let recoveryKey = await RecoveryKeyEncoder.encode(rawKey: rawKey)
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
	}

	func testEncodeZeroKey() async {
		let expectedRecoveryKey = Array(repeating: "ad", count: 42) + ["at", "assume"]
		let recoveryKey = await RecoveryKeyEncoder.encode(rawKey: [UInt8](repeating: 0x00, count: 64))
		XCTAssertEqual(expectedRecoveryKey.joined(separator: " "), recoveryKey)
	}

	/// A changed word would only show up once someone enters a key containing it in another app.
	func testWordListMatchesOtherPlatforms() {
		let digest = SHA256.hash(data: Data(RecoveryKeyEncoder.words.joined(separator: "\n").utf8))
		XCTAssertEqual("a66b733e516289fbe2a0f9382d450965edf4c9657a596035d34d1ae8a01ce175", digest.map { String(format: "%02x", $0) }.joined())
	}
}
