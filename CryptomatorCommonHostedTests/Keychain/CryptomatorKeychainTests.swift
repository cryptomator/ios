//
//  CryptomatorKeychainTests.swift
//  CryptomatorCommonHostedTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import os
import XCTest
@testable import CryptomatorCommonCore

class CryptomatorKeychainTests: XCTestCase {
	private let keychain = CryptomatorKeychain(service: UUID().uuidString)
	private let malformedQuery = [kSecClass as String: "invalid"] as CFDictionary

	func testKeychainReadFailureIsLoggedWithStatus() {
		let logger = CapturingLogger()
		DDLog.add(logger)
		defer {
			DDLog.remove(logger)
		}
		let expectedStatus = SecItemCopyMatching(malformedQuery, nil)
		XCTAssertNotEqual(noErr, expectedStatus)
		XCTAssertNotEqual(errSecItemNotFound, expectedStatus)

		_ = keychain.getAsData(UUID().uuidString)
		_ = keychain.getAsDataMaskedError(query: malformedQuery)
		DDLog.flushLog()

		let messages = logger.messages.filter { $0.contains(keychain.prefixedService) }
		XCTAssertEqual(1, messages.count)
		XCTAssert(messages.first?.contains("status \(expectedStatus)") ?? false, "\(messages)")
	}

	func testGetAsDataThrowingRethrowsReadFailure() {
		let expectedStatus = SecItemCopyMatching(malformedQuery, nil)
		XCTAssertNotEqual(errSecItemNotFound, expectedStatus)

		XCTAssertThrowsError(try keychain.getAsDataThrowing(query: malformedQuery)) { error in
			guard case let CryptomatorKeychainError.unhandledError(status) = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssertEqual(expectedStatus, status)
		}
	}

	func testGetAsDataThrowingReturnsNilForMissingKey() throws {
		XCTAssertNil(try keychain.getAsDataThrowing(UUID().uuidString))
	}
}

/// @unchecked Sendable: the lock guards the captured messages
private final class CapturingLogger: DDAbstractLogger, @unchecked Sendable {
	private let capturedMessages = OSAllocatedUnfairLock(initialState: [String]())

	var messages: [String] {
		capturedMessages.withLock { $0 }
	}

	override func log(message logMessage: DDLogMessage) {
		capturedMessages.withLock { $0.append(logMessage.message) }
	}
}
