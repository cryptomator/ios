//
//  RecoveryKeyDecoder.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCryptoLib
import Foundation

public enum RecoveryKeyError: LocalizedError, Equatable {
	case unknownWord(String)
	case invalid
	case wrongVault

	public var errorDescription: String? {
		switch self {
		case let .unknownWord(word):
			return String(format: LocalizedString.getValue("recoveryKey.error.unknownWord"), word)
		case .invalid:
			return LocalizedString.getValue("recoveryKey.error.invalid")
		case .wrongVault:
			return LocalizedString.getValue("recoveryKey.error.wrongVault")
		}
	}
}

extension RecoveryKeyError: CustomStringConvertible {
	/// Leaves the word out, because errors are logged with their description and a mistyped word reveals a part of the key.
	public var description: String {
		switch self {
		case .unknownWord:
			return "unknownWord"
		case .invalid:
			return "invalid"
		case .wrongVault:
			return "wrongVault"
		}
	}
}

public enum RecoveryKeyDecoder {
	private static let values = Dictionary(uniqueKeysWithValues: zip(RecoveryKeyEncoder.words, 0...))
	private static let wordCount = 44
	private static let rawKeyLength = 64

	/**
	 Ignores case and accepts any whitespace between the words.

	 - Throws: `RecoveryKeyError.unknownWord` for the first word that isn't in the word list.
	 - Throws: `RecoveryKeyError.invalid` if the number of words or the checksum is wrong.
	 */
	public static func decode(_ recoveryKey: String) throws -> Masterkey {
		let values = try recoveryKey.split(whereSeparator: \.isWhitespace).map { word in
			guard let value = value(of: word) else {
				throw RecoveryKeyError.unknownWord(String(word))
			}
			return value
		}
		guard values.count == wordCount else {
			throw RecoveryKeyError.invalid
		}
		let paddedKey = stride(from: 0, to: values.count, by: 2).flatMap { index in
			let bits = values[index] << 12 | values[index + 1]
			return [UInt8(truncatingIfNeeded: bits >> 16), UInt8(truncatingIfNeeded: bits >> 8), UInt8(truncatingIfNeeded: bits)]
		}
		let rawKey = Array(paddedKey.prefix(rawKeyLength))
		guard RecoveryKeyEncoder.checksum(of: rawKey) == Array(paddedKey.suffix(from: rawKeyLength)) else {
			throw RecoveryKeyError.invalid
		}
		return try Masterkey.createFromRaw(rawKey: rawKey)
	}

	static func value(of word: Substring) -> Int? {
		return values[Substring(word.lowercased())]
	}
}
