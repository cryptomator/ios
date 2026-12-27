//
//  DDLogMessageFormatErrorTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import FileProvider
import GRDB
import MSAL
import XCTest
@testable import CryptomatorCommonCore

class DDLogMessageFormatErrorTests: XCTestCase {
	func testFileErrorLeavesOutThePath() throws {
		let missingURL = FileManager.default.temporaryDirectory.appendingPathComponent("Secret.txt")
		do {
			_ = try FileManager.default.attributesOfItem(atPath: missingURL.path)
			XCTFail("The file exists")
		} catch {
			let nsError = error as NSError
			let cocoaError = try XCTUnwrap(error as? CocoaError)
			let optionalError: Error? = error
			let optionalNSError: NSError? = nsError
			let expectedMessage = "NSCocoaErrorDomain 260 (NSPOSIXErrorDomain 2)"
			XCTAssertEqual(expectedMessage, message(for: "\(error)"))
			XCTAssertEqual(expectedMessage, message(for: "\(nsError)"))
			XCTAssertEqual(expectedMessage, message(for: "\(cocoaError)"))
			XCTAssertEqual(expectedMessage, message(for: "\(optionalError)"))
			XCTAssertEqual(expectedMessage, message(for: "\(optionalNSError)"))
		}
	}

	func testMissingErrorIsLoggedAsNil() {
		let error: NSError? = nil
		XCTAssertEqual("nil", message(for: "\(error)"))
	}

	func testEnumErrorNamesItsCaseWithoutTheAssociatedValue() {
		let word: Error = RecoveryKeyError.unknownWord("Secret")
		XCTAssertEqual("CryptomatorCommonCore.RecoveryKeyError \((word as NSError).code) unknownWord", message(for: "\(word)"))
		let wrongVault: Error = RecoveryKeyError.wrongVault
		XCTAssertEqual("CryptomatorCommonCore.RecoveryKeyError \((wrongVault as NSError).code) wrongVault", message(for: "\(wrongVault)"))
	}

	func testWrappedErrorNamesItsCauseWithoutTheRestOfItsUserInfo() {
		let error = NSFileProviderError(.notAuthenticated, userInfo: [NSUnderlyingErrorKey: RecoveryKeyError.unknownWord("Secret"), "vaultName": "Secret"])
		let message = message(for: "\(error)")
		XCTAssert(message.hasPrefix("NSFileProviderErrorDomain -1000 (CryptomatorCommonCore.RecoveryKeyError"), message)
		XCTAssertFalse(message.contains("Secret"), message)
	}

	func testMicrosoftLoginErrorNamesItsInternalCodeWithoutItsDescription() {
		let error = NSError(domain: MSALErrorDomain, code: MSALError.internal.rawValue, userInfo: [MSALInternalErrorCodeKey: -42000, MSALErrorDescriptionKey: "Secret"])
		XCTAssertEqual("MSALErrorDomain -50000 internal -42000", message(for: "\(error)"))
	}

	func testDatabaseErrorKeepsTheStatementWithoutItsArguments() throws {
		let database = try DatabaseQueue()
		do {
			try database.write { db in
				try db.execute(sql: "INSERT INTO missing (name) VALUES (?)", arguments: ["Secret"])
			}
			XCTFail("The table exists")
		} catch {
			let message = message(for: "\(error)")
			XCTAssert(message.contains("no such table: missing"), message)
			XCTAssertFalse(message.contains("Secret"), message)
		}
	}

	func testForeignKeyViolationLeavesOutTheRow() {
		let error = DatabaseError(resultCode: .SQLITE_CONSTRAINT_FOREIGNKEY, message: "FOREIGN KEY constraint violation - from vaultAccounts, in [vaultName:\"Secret\"]")
		let message = message(for: "\(error)")
		XCTAssert(message.contains("FOREIGN KEY constraint violation"), message)
		XCTAssertFalse(message.contains("Secret"), message)
	}

	private func message(for format: DDLogMessageFormat) -> String {
		return DDLogMessage(format, level: .all, flag: .error).message
	}
}
