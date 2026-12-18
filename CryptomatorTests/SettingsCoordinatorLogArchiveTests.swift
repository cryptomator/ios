//
//  SettingsCoordinatorLogArchiveTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class SettingsCoordinatorLogArchiveTests: XCTestCase {
	private var root: URL!

	override func setUp() async throws {
		try await super.setUp()
		root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
	}

	override func tearDown() async throws {
		try FileManager.default.removeItem(at: root)
		try await super.tearDown()
	}

	func testMakeLogArchive() throws {
		let logsDirectoryURL = root.appendingPathComponent("Logs", isDirectory: true)
		try FileManager.default.createDirectory(at: logsDirectoryURL, withIntermediateDirectories: false)
		try Data("log".utf8).write(to: logsDirectoryURL.appendingPathComponent("log.txt"))

		let zippedLogsURL = try SettingsCoordinator.makeLogArchive(from: logsDirectoryURL, scratchRoot: root)
		XCTAssertEqual("Logs.zip", zippedLogsURL.lastPathComponent)
		XCTAssertNotNil(UUID(uuidString: zippedLogsURL.deletingLastPathComponent().lastPathComponent))
		XCTAssertEqual(AppTemporaryDirectory.url(in: root).path, zippedLogsURL.deletingLastPathComponent().deletingLastPathComponent().path)
		XCTAssert(FileManager.default.fileExists(atPath: zippedLogsURL.path))
	}

	func testMakeLogArchiveRemovesScratchFolderOnFailure() throws {
		let missingLogsDirectoryURL = root.appendingPathComponent("Logs", isDirectory: true)
		XCTAssertThrowsError(try SettingsCoordinator.makeLogArchive(from: missingLogsDirectoryURL, scratchRoot: root))
		XCTAssertEqual([], try FileManager.default.contentsOfDirectory(atPath: AppTemporaryDirectory.url(in: root).path))
	}
}
