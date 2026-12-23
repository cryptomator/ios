//
//  RecoveryKeyWordSuggestions.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

public enum RecoveryKeyWordSuggestions {
	public static let maximumCount = 3
	private static let sortedWords = RecoveryKeyEncoder.words.sorted()

	/// The first `maximumCount` words that start with the part of the word before the cursor. Without such a part or with a selection, there are none.
	public static func words(for text: String, selectedRange: NSRange) -> [String] {
		guard let cursor = cursor(in: text, selectedRange: selectedRange) else {
			return []
		}
		let prefix = text[wordRange(around: cursor, in: text).lowerBound ..< cursor].lowercased()
		guard !prefix.isEmpty else {
			return []
		}
		return sortedWords.lazy.filter { $0.hasPrefix(prefix) }.prefix(maximumCount).map(String.init)
	}

	/// Replaces the whole word around the cursor and puts the cursor behind the whitespace that follows it, which is added at the end of the text. A selection changes nothing.
	public static func complete(_ text: String, selectedRange: NSRange, with word: String) -> (text: String, selectedRange: NSRange) {
		guard let cursor = cursor(in: text, selectedRange: selectedRange) else {
			return (text, selectedRange)
		}
		let wordRange = wordRange(around: cursor, in: text)
		let remainder = text[wordRange.upperBound...]
		let whitespace = remainder.isEmpty ? " " : String(remainder.prefix(1))
		let textBeforeCursor = text[..<wordRange.lowerBound] + word + whitespace
		return (String(textBeforeCursor + remainder.dropFirst()), NSRange(location: textBeforeCursor.utf16.count, length: 0))
	}

	/// A word is completed by the whitespace behind it.
	public static func firstUnknownCompletedWord(in text: String) -> String? {
		let words = text.split(whereSeparator: \.isWhitespace)
		let completedWords = text.last?.isWhitespace == true ? words[...] : words.dropLast()
		return completedWords.first { RecoveryKeyDecoder.value(of: $0) == nil }.map(String.init)
	}

	private static func cursor(in text: String, selectedRange: NSRange) -> String.Index? {
		guard selectedRange.length == 0 else {
			return nil
		}
		return Range(selectedRange, in: text)?.lowerBound
	}

	private static func wordRange(around cursor: String.Index, in text: String) -> Range<String.Index> {
		let start = text[..<cursor].lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex
		let end = text[cursor...].firstIndex(where: \.isWhitespace) ?? text.endIndex
		return start ..< end
	}
}
