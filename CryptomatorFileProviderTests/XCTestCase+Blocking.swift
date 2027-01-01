//
//  XCTestCase+Blocking.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 15.10.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import XCTest

@MainActor
extension XCTestCase {
	/// Cancels `operation` before returning.
	func assertStaysBlocked(_ operation: @escaping @MainActor () async throws -> Void) async {
		let finished = XCTestExpectation(description: "Operation finished")
		finished.isInverted = true
		let task = Task { @MainActor in
			try? await operation()
			if !Task.isCancelled {
				finished.fulfill()
			}
		}
		await fulfillment(of: [finished], timeout: 0.2)
		task.cancel()
	}

	func assertFinishes(_ operation: @escaping @MainActor () async throws -> Void) async {
		let finished = XCTestExpectation(description: "Operation finished")
		let task = Task { @MainActor in
			try? await operation()
			finished.fulfill()
		}
		await fulfillment(of: [finished], timeout: 120.0)
		task.cancel()
	}
}

extension XCTestCase {
	/// Runs where its caller runs, because not every test class is on the main actor.
	nonisolated(nonsending) func waitUntil(_ description: String = "the condition", file: StaticString = #filePath, line: UInt = #line, _ condition: () throws -> Bool) async rethrows {
		let deadline = ContinuousClock.now + .seconds(120)
		while try !condition() {
			guard ContinuousClock.now < deadline else {
				XCTFail("Still waiting: \(description)", file: file, line: line)
				return
			}
			try? await Task.sleep(for: .milliseconds(2))
		}
	}
}
