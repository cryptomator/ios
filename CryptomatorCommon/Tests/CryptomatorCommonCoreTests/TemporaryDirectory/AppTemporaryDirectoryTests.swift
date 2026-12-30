//
//  AppTemporaryDirectoryTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import XCTest
@testable import CryptomatorCommonCore

class AppTemporaryDirectoryTests: XCTestCase {
	private var root: URL!
	private var folder: URL!
	/// Change dates can't be backdated, so `now` lies two days ahead, which makes every item's change date old. Whole seconds survive the round trip through a file's modification date exactly.
	private let now = Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate) + 2 * 24 * 60 * 60)
	private lazy var oldDate = now.addingTimeInterval(-2 * 24 * 60 * 60)
	private lazy var youngDate = now.addingTimeInterval(-24 * 60 * 60 + 1)

	override func setUpWithError() throws {
		root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		folder = AppTemporaryDirectory.url(in: root)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try FileManager.default.removeItem(at: root)
	}

	func testPurgeDeletesOldEntriesAndKeepsYoungOnes() throws {
		let oldFile = try createFile(in: folder, date: oldDate)
		let oldFolder = try createFolder(in: folder, date: oldDate, childDate: oldDate)
		let youngFile = try createFile(in: folder, date: youngDate)
		let youngFolder = try createFolder(in: folder, date: youngDate, childDate: youngDate)
		AppTemporaryDirectory.purge(folder: folder, now: now)
		XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
		XCTAssertFalse(FileManager.default.fileExists(atPath: oldFolder.path))
		XCTAssert(FileManager.default.fileExists(atPath: youngFile.path))
		XCTAssert(FileManager.default.fileExists(atPath: youngFolder.path))
	}

	/// A cached file is immutable without the full version, and so is its copy.
	func testPurgeDeletesImmutableFiles() throws {
		let oldFolder = try createFolder(in: folder, date: oldDate, childDate: oldDate)
		let childName = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: oldFolder.path).first)
		let childPath = oldFolder.appendingPathComponent(childName).path
		try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: childPath)
		defer {
			// Otherwise `tearDown` can't remove the folder of a failed test.
			try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: childPath)
		}

		AppTemporaryDirectory.purge(folder: folder, now: now)

		XCTAssertFalse(FileManager.default.fileExists(atPath: oldFolder.path))
	}

	func testPurgeKeepsFreshFolderHoldingOldFile() throws {
		let freshFolder = try createFolder(in: folder, date: now, childDate: oldDate)
		AppTemporaryDirectory.purge(folder: folder, now: now)
		XCTAssert(FileManager.default.fileExists(atPath: freshFolder.path))
	}

	func testPurgeKeepsOldFolderHoldingYoungFile() throws {
		let oldFolder = try createFolder(in: folder, date: oldDate, childDate: youngDate)
		AppTemporaryDirectory.purge(folder: folder, now: now)
		XCTAssert(FileManager.default.fileExists(atPath: oldFolder.path))
	}

	func testPurgeKeepsEntryAgedExactly24Hours() throws {
		let file = try createFile(in: folder, date: now.addingTimeInterval(-24 * 60 * 60))
		AppTemporaryDirectory.purge(folder: folder, now: now)
		XCTAssert(FileManager.default.fileExists(atPath: file.path))
	}

	func testPurgeKeepsEntryWithOldModificationDateButRecentChangeDate() throws {
		let file = try createFile(in: folder, date: Date().addingTimeInterval(-2 * 24 * 60 * 60))
		AppTemporaryDirectory.purge(folder: folder, now: Date())
		XCTAssert(FileManager.default.fileExists(atPath: file.path))
	}

	func testPurgeIgnoresMissingFolder() throws {
		try FileManager.default.removeItem(at: folder)
		AppTemporaryDirectory.purge(folder: folder, now: now)
		XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
	}

	func testPurgeSharedScratchFoldersDeletesOnlyOldFoldersNamedByUUID() throws {
		let oldFolder = try createFolder(in: root, date: oldDate, childDate: oldDate)
		let youngFolder = try createFolder(in: root, date: youngDate, childDate: youngDate)
		let oldFile = try createFile(in: root, date: oldDate)
		let otherOldFolder = root.appendingPathComponent("com.apple.nsurlsessiond", isDirectory: true)
		try FileManager.default.moveItem(at: createFolder(in: root, date: oldDate, childDate: oldDate), to: otherOldFolder)
		AppTemporaryDirectory.purgeSharedScratchFolders(in: root, now: now)
		XCTAssertFalse(FileManager.default.fileExists(atPath: oldFolder.path))
		XCTAssert(FileManager.default.fileExists(atPath: youngFolder.path))
		XCTAssert(FileManager.default.fileExists(atPath: oldFile.path))
		XCTAssert(FileManager.default.fileExists(atPath: otherOldFolder.path))
	}

	func testMakeScratchFolderCreatesAppFolder() throws {
		try FileManager.default.removeItem(at: folder)
		let scratchFolder = try AppTemporaryDirectory.makeScratchFolder(in: root)
		XCTAssertEqual(folder.standardizedFileURL, scratchFolder.deletingLastPathComponent().standardizedFileURL)
		XCTAssertNotNil(UUID(uuidString: scratchFolder.lastPathComponent))
		var isDirectory: ObjCBool = false
		XCTAssert(FileManager.default.fileExists(atPath: scratchFolder.path, isDirectory: &isDirectory))
		XCTAssert(isDirectory.boolValue)
	}

	/// The copy of an immutable file is immutable as well.
	func testRemoveScratchFolderTakesImmutableFiles() throws {
		let scratchFolder = try AppTemporaryDirectory.makeScratchFolder(in: root)
		let file = try createFile(in: scratchFolder, date: now)
		try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
		defer {
			try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
		}

		AppTemporaryDirectory.removeScratchFolder(scratchFolder)

		XCTAssertFalse(FileManager.default.fileExists(atPath: scratchFolder.path))
	}

	private func createFile(in parent: URL, date: Date) throws -> URL {
		let url = parent.appendingPathComponent(UUID().uuidString, isDirectory: false)
		try Data("content".utf8).write(to: url)
		try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
		return url
	}

	/// Backdates the folder after its child, because adding a child updates the folder's modification date.
	private func createFolder(in parent: URL, date: Date, childDate: Date) throws -> URL {
		let url = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
		_ = try createFile(in: url, date: childDate)
		try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
		return url
	}
}
