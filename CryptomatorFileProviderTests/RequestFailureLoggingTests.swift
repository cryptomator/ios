//
//  RequestFailureLoggingTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import FileProvider
import GRDB
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class RequestFailureLoggingTests: XCTestCase {
	private let domain = NSFileProviderDomain(vaultUID: "VaultUID", displayName: "Secret")

	func testRoutineFailuresAreLoggedAsInfo() {
		for error in [
			NSFileProviderError(.filenameCollision),
			CocoaError(.userCancelled),
			CancellationError(),
			UnlockMonitorError.defaultLock,
			ErrorWrapper.wrapError(UnlockMonitorError.defaultLock, domain: domain),
			ErrorWrapper.wrapError(UnlockMonitorError.biometricalUnlockCanceled(biometryName: "Face ID"), domain: domain) as NSError
		] as [Error] {
			assertLogged(error, with: .info)
		}
	}

	func testOtherFailuresAreLoggedAsErrors() {
		for error in [
			NSFileProviderError(.notAuthenticated),
			NSFileProviderError(.serverUnreachable),
			NSFileProviderError(.noSuchItem),
			CocoaError(.fileReadNoPermission),
			ErrorWrapper.wrapError(CloudProviderError.unauthorized, domain: domain),
			ErrorWrapper.wrapError(VaultDatabaseError(underlyingError: DatabaseError(resultCode: .SQLITE_CANTOPEN)), domain: domain)
		] as [Error] {
			assertLogged(error, with: .error)
		}
	}

	private func assertLogged(_ error: Error, with flag: DDLogFlag, file: StaticString = #filePath, line: UInt = #line) {
		let logger = CapturingLogger()
		DDLog.add(logger)
		defer {
			DDLog.remove(logger)
		}
		logRequestFailure(of: "TestRequest", error: error)
		DDLog.flushLog()
		let messages = logger.messages.filter { $0.contains("TestRequest") }
		XCTAssertEqual(messages, logger.messages(with: flag).filter { $0.contains("TestRequest") }, "Another level", file: file, line: line)
		XCTAssertEqual(1, messages.count, file: file, line: line)
		XCTAssertFalse(messages.contains { $0.contains("Secret") }, "\(messages)", file: file, line: line)
	}
}
