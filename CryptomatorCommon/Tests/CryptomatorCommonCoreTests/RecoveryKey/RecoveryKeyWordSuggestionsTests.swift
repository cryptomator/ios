//
//  RecoveryKeyWordSuggestionsTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest
@testable import CryptomatorCommonCore

/// The cursor is written as `|`.
class RecoveryKeyWordSuggestionsTests: XCTestCase {
	func testSuggestsFirstMatchesForPartBeforeCursor() {
		XCTAssertEqual(["ad", "adapt", "add"], suggestions(for: "ad|"))
		XCTAssertEqual(["ad", "adapt", "add"], suggestions(for: "lift AD|zzz lift"))
		XCTAssertEqual(["abandon"], suggestions(for: "aband|"))
	}

	func testSuggestsNothingWithoutMatchingPrefix() {
		for text in ["|", "lift |", "lift |ad", "xyz|"] {
			XCTAssertEqual([], suggestions(for: text), text)
		}
		XCTAssertEqual([], RecoveryKeyWordSuggestions.words(for: "ad", selectedRange: NSRange(location: 0, length: 2)))
	}

	func testCompletionReplacesWholeWord() {
		XCTAssertEqual("abandon |", complete("aban|", with: "abandon"))
		XCTAssertEqual("abandon |", complete("aban|bon", with: "abandon"))
		XCTAssertEqual("lift abandon |cat", complete("lift aban| cat", with: "abandon"))
		XCTAssertEqual("lift\nabandon\n|cat", complete("lift\nab|xx\ncat", with: "abandon"))
	}

	func testUnknownWordIsReportedOnceCompleted() {
		XCTAssertNil(RecoveryKeyWordSuggestions.firstUnknownCompletedWord(in: "lift textur"))
		XCTAssertEqual("textur", RecoveryKeyWordSuggestions.firstUnknownCompletedWord(in: "lift textur "))
		XCTAssertEqual("textur", RecoveryKeyWordSuggestions.firstUnknownCompletedWord(in: "textur lift xyz "))
		XCTAssertNil(RecoveryKeyWordSuggestions.firstUnknownCompletedWord(in: "Lift texture\n"))
		XCTAssertNil(RecoveryKeyWordSuggestions.firstUnknownCompletedWord(in: ""))
	}

	private func suggestions(for markedText: String) -> [String] {
		let (text, selectedRange) = parse(markedText)
		return RecoveryKeyWordSuggestions.words(for: text, selectedRange: selectedRange)
	}

	private func complete(_ markedText: String, with word: String) -> String {
		let (text, selectedRange) = parse(markedText)
		let completion = RecoveryKeyWordSuggestions.complete(text, selectedRange: selectedRange, with: word)
		XCTAssertEqual(0, completion.selectedRange.length)
		return (completion.text as NSString).replacingCharacters(in: completion.selectedRange, with: "|")
	}

	private func parse(_ markedText: String) -> (text: String, selectedRange: NSRange) {
		let location = (markedText as NSString).range(of: "|").location
		return (markedText.replacingOccurrences(of: "|", with: ""), NSRange(location: location, length: 0))
	}
}
