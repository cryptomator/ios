//
//  XCTest+Async.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 26.10.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import CryptomatorCommonCore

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

@MainActor
extension XCTestCase {
	/// Speeds up the animations in `window` and lets a progress HUD disappear at once.
	func skipPresentationDelays(in window: UIWindow) {
		window.layer.speed = 100
		let minimumDisplayTime = ProgressHUD.minimumDisplayTime
		ProgressHUD.minimumDisplayTime = 0
		addTeardownBlock { @MainActor in
			ProgressHUD.minimumDisplayTime = minimumDisplayTime
		}
	}
}
