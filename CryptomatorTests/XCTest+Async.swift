//
//  XCTest+Async.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 26.10.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Foundation
import XCTest

@MainActor
extension XCTest {
	func XCTAssertThrowsAsyncError<T>(
		_ expression: @autoclosure @MainActor () async throws -> T,
		_ message: @autoclosure () -> String = "",
		file: StaticString = #filePath,
		line: UInt = #line,
		_ errorHandler: (_ error: Error) -> Void = { _ in }
	) async {
		do {
			_ = try await expression()
			XCTFail(message(), file: file, line: line)
		} catch {
			errorHandler(error)
		}
	}

	/// The default timeout outlasts the stalls of the hosted CI runners.
	func waitUntil(timeout: Duration = .seconds(120), _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
		let deadline = ContinuousClock.now + timeout
		while !condition(), ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(50))
		}
		XCTAssert(condition(), "Timed out", file: file, line: line)
	}
}
