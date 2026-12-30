//
//  CryptomatorKeychainTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore

class CryptomatorKeychainTests: XCTestCase {
	private let keychain = CryptomatorKeychain(service: UUID().uuidString)
	private let malformedQuery = [kSecClass as String: "invalid"] as CFDictionary

	func testKeychainReadFailureIsLoggedWithStatus() {
		let expectedStatus = SecItemCopyMatching(malformedQuery, nil)
		XCTAssertNotEqual(noErr, expectedStatus)
		XCTAssertNotEqual(errSecItemNotFound, expectedStatus)

		let logger = CapturingLogger.capture {
			_ = keychain.getAsData(UUID().uuidString)
			_ = keychain.getAsDataMaskedError(query: malformedQuery)
		}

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

	func testCredentialDecodersReturnNilForMissingOrUndecodableItem() throws {
		let undecodableKey = UUID().uuidString
		try keychain.set(undecodableKey, value: Data("undecodable".utf8))
		defer {
			try? keychain.delete(undecodableKey)
		}

		XCTAssertNil(try keychain.getS3Credential(UUID().uuidString))
		XCTAssertNil(try ServerCredentialManager<WebDAVCredential>(keychain: keychain).getCredential(with: UUID().uuidString))
		XCTAssertNil(try keychain.getS3Credential(undecodableKey))
		XCTAssertNil(try ServerCredentialManager<WebDAVCredential>(keychain: keychain).getCredential(with: undecodableKey))
	}

	func testCredentialDecodersThrowWhenKeychainCantBeRead() {
		let keychainMock = CryptomatorKeychainMock()
		keychainMock.getAsDataThrowingThrowableError = CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)

		XCTAssertThrowsError(try keychainMock.getS3Credential("account"))
		XCTAssertThrowsError(try ServerCredentialManager<WebDAVCredential>(keychain: keychainMock).getCredential(with: "account"))
	}
}
