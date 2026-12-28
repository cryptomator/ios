//
//  URL+ContentHash.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptoKit
import Foundation

extension URL {
	/// The SHA-256 of the file's contents in upper-case hexadecimal.
	@concurrent
	nonisolated func contentHash() async throws -> String {
		return try computeContentHash()
	}

	/// Like `contentHash()`, for a caller that can't suspend, such as a database write.
	nonisolated func computeContentHash() throws -> String {
		let fileHandle = try FileHandle(forReadingFrom: self)
		defer {
			try? fileHandle.close()
		}
		var hasher = SHA256()
		// Without a pool per chunk, the whole file would stay in memory until the end.
		while try autoreleasepool(invoking: {
			guard let chunk = try fileHandle.read(upToCount: 1024 * 1024), !chunk.isEmpty else {
				return false
			}
			hasher.update(data: chunk)
			return true
		}) {}
		return hasher.finalize().map { String(format: "%02X", $0) }.joined()
	}
}
