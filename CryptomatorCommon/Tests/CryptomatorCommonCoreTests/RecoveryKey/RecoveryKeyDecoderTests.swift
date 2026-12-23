//
//  RecoveryKeyDecoderTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest
@testable import CryptomatorCommonCore

class RecoveryKeyDecoderTests: XCTestCase {
	/// The test vector of the desktop and Android apps.
	private let rawKey: [UInt8] = [
		0xBB, 0x01, 0xE2, 0x56, 0xB7, 0x83, 0x6E, 0x6B, 0xF8, 0xEC, 0xAE, 0xE8, 0x67, 0x39, 0x70, 0x65,
		0xB1, 0xDC, 0x12, 0xA9, 0x76, 0x67, 0x6F, 0x5B, 0xAD, 0xB8, 0x05, 0xC4, 0xA0, 0x3B, 0x8B, 0x9E,
		0x29, 0x5D, 0x53, 0xE8, 0x1E, 0x8C, 0x4A, 0x2B, 0x9A, 0xF3, 0x65, 0x2D, 0xD5, 0x12, 0x13, 0xF1,
		0x1D, 0xE8, 0x10, 0x28, 0x2C, 0x1A, 0xE4, 0xC9, 0x38, 0x7A, 0x9E, 0xCE, 0xB1, 0x8B, 0xAD, 0x03
	]
	private let words = """
	pathway lift abuse plenty export texture gentleman landscape beyond ceiling around leaf cafe charity border breakdown victory surely \
	computer cat linger restrict infer crowd live computer true written amazed investor boot depth left theory snow whereby terminal weekly \
	reject happiness circuit partial cup ad
	""".components(separatedBy: " ")

	func testDecodeMatchesOtherPlatforms() throws {
		let zeroKeyWords = Array(repeating: "ad", count: 42) + ["at", "assume"]
		for (words, rawKey) in [(words, rawKey), (zeroKeyWords, [UInt8](repeating: 0x00, count: 64))] {
			for recoveryKey in [words.joined(separator: " "), words.joined(separator: " ").uppercased(), "\n" + words.joined(separator: "\r\n") + " \n"] {
				XCTAssertEqual(rawKey, try RecoveryKeyDecoder.decode(recoveryKey).rawKey)
			}
		}
	}

	func testDecodeNamesUnknownWord() {
		var words = words
		words[5] = "Textur"
		assertDecodingFails(words, with: .unknownWord("Textur"))
	}

	func testDecodeRefusesWrongNumberOfWords() {
		assertDecodingFails([], with: .invalid)
		assertDecodingFails(words.dropLast(), with: .invalid)
		assertDecodingFails(words + ["ad"], with: .invalid)
	}

	func testDecodeRefusesWrongChecksum() {
		var swappedWords = words
		swappedWords.swapAt(0, 1)
		assertDecodingFails(swappedWords, with: .invalid)
		assertDecodingFails(["lift"] + words.dropFirst(), with: .invalid)
	}

	func testLoggedErrorLeavesOutWord() {
		XCTAssertFalse("\(RecoveryKeyError.unknownWord("textur"))".contains("textur"))
	}

	private func assertDecodingFails(_ words: [String], with expectedError: RecoveryKeyError, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertThrowsError(try RecoveryKeyDecoder.decode(words.joined(separator: " ")), file: file, line: line) { error in
			XCTAssertEqual(expectedError, error as? RecoveryKeyError, file: file, line: line)
		}
	}
}
