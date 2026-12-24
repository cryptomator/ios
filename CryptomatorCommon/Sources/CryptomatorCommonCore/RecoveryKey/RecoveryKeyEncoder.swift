//
//  RecoveryKeyEncoder.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import zlib

/// Encodes a masterkey the way Cryptomator's desktop and Android apps do. The desktop app has to be able to read it.
enum RecoveryKeyEncoder {
	/// The desktop app's word list. A word's position is its value, so neither the words nor their order may change.
	static let words: [Substring] = {
		guard let url = Bundle.module.url(forResource: "4096words_en", withExtension: "txt"), let content = try? String(contentsOf: url, encoding: .utf8) else {
			fatalError("Could not load the recovery key word list")
		}
		return content.split(separator: "\n")
	}()

	@concurrent
	static func encode(rawKey: [UInt8]) async -> String {
		let paddedKey = rawKey + checksum(of: rawKey)
		precondition(paddedKey.count.isMultiple(of: 3))
		return stride(from: 0, to: paddedKey.count, by: 3).flatMap { index in
			let bits = Int(paddedKey[index]) << 16 | Int(paddedKey[index + 1]) << 8 | Int(paddedKey[index + 2])
			return [words[bits >> 12], words[bits & 0xFFF]]
		}.joined(separator: " ")
	}

	static func checksum(of rawKey: [UInt8]) -> [UInt8] {
		let checksum = crc32(0, rawKey, uInt(rawKey.count))
		return [UInt8(truncatingIfNeeded: checksum), UInt8(truncatingIfNeeded: checksum >> 8)]
	}
}
