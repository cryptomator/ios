//
//  URL+ImmutableFlagsTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest
@testable import CryptomatorCommonCore

class URLImmutableFlagsTests: XCTestCase {
	private var folderURL: URL!
	private var subfolderURL: URL!
	private var fileURL: URL!

	override func setUpWithError() throws {
		folderURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		subfolderURL = folderURL.appendingPathComponent("Subfolder", isDirectory: true)
		try FileManager.default.createDirectory(at: subfolderURL, withIntermediateDirectories: true)
		fileURL = subfolderURL.appendingPathComponent("File")
		try Data("Content".utf8).write(to: fileURL)
	}

	override func tearDownWithError() throws {
		for url in [subfolderURL, fileURL] {
			try? setImmutable(false, of: XCTUnwrap(url))
		}
		try? FileManager.default.removeItem(at: folderURL)
	}

	func testRemovalTakesImmutableFilesAndFoldersAtEveryLevel() throws {
		for url in [fileURL, subfolderURL] {
			try setImmutable(true, of: XCTUnwrap(url))
		}

		try folderURL.removeWithImmutableFiles()

		XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.path))
	}

	func testRemovalOfAMissingItemThrows() {
		XCTAssertThrowsError(try folderURL.appendingPathComponent("Missing").removeWithImmutableFiles()) { error in
			XCTAssertEqual(.fileNoSuchFile, (error as? CocoaError)?.code)
		}
	}

	func testRemovalTakesAFileThatBecameImmutableAfterTheURLReadItsFlag() throws {
		let url = try XCTUnwrap(fileURL)
		XCTAssertEqual(false, try url.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable)
		try setImmutable(true, of: url)
		XCTAssertEqual(false, try url.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable, "The URL has to hold the outdated value")

		try url.removeWithImmutableFiles()

		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
	}

	private func setImmutable(_ isImmutable: Bool, of url: URL) throws {
		try FileManager.default.setAttributes([.immutable: isImmutable], ofItemAtPath: url.path)
	}
}
