//
//  LegacyTemporaryItemSweeperTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import XCTest
@testable import CryptomatorCommonCore

class LegacyTemporaryItemSweeperTests: XCTestCase {
	private var root: URL!
	private var outsideRoot: URL!
	private var lockedURLs = [URL]()
	/// Change dates can't be backdated, so `now` lies two days ahead, which makes every item's change date old. Whole seconds survive the round trip through a file's modification date exactly.
	private let now = Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate) + 2 * 24 * 60 * 60)
	private lazy var oldDate = now.addingTimeInterval(-2 * 24 * 60 * 60)
	private lazy var youngDate = now.addingTimeInterval(-24 * 60 * 60 + 1)

	override func setUpWithError() throws {
		let testRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		root = testRoot.appendingPathComponent("tmp", isDirectory: true)
		outsideRoot = testRoot.appendingPathComponent("outside", isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		for url in lockedURLs {
			try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
		}
		try FileManager.default.removeItem(at: root.deletingLastPathComponent())
	}

	// MARK: - Matching Shapes

	func testUUIDFile() throws {
		let old = try createFile(UUID().uuidString, in: root, date: oldDate)
		let young = try createFile(UUID().uuidString, in: root, date: youngDate)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertDeleted(old)
		assertExists(young)
	}

	func testFolderWithUUIDFiles() throws {
		let old = try createFolder(UUID().uuidString, in: root, children: [UUID().uuidString, UUID().uuidString], date: oldDate)
		let young = try createFolder(UUID().uuidString, in: root, children: [UUID().uuidString], date: youngDate)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertDeleted(old)
		assertExists(young)
	}

	func testEmptyUUIDFolder() throws {
		let old = try createFolder(UUID().uuidString, in: root, children: [], date: oldDate)
		let young = try createFolder(UUID().uuidString, in: root, children: [], date: youngDate)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertDeleted(old)
		assertExists(young)
	}

	func testDatabaseFolder() throws {
		let old = try createFolder(UUID().uuidString, in: root, children: ["db.sqlite", "db.sqlite-journal", UUID().uuidString], date: oldDate)
		let young = try createFolder(UUID().uuidString, in: root, children: ["db.sqlite"], date: youngDate)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertDeleted(old)
		assertExists(young)
	}

	func testLogArchiveFolder() throws {
		let old = try createFolder(UUID().uuidString, in: root, children: ["Logs.zip"], date: oldDate)
		let young = try createFolder(UUID().uuidString, in: root, children: ["Logs.zip"], date: youngDate)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertDeleted(old)
		assertExists(young)
	}

	// MARK: - Ignored Shapes

	func testSymbolicLinkToFile() throws {
		let target = try createFile(UUID().uuidString, in: outsideRoot, date: oldDate)
		let link = try createSymbolicLink(UUID().uuidString, in: root, to: target)
		assertIgnored(link)
		assertExists(target)
	}

	func testSymbolicLinkToUUIDFolder() throws {
		let target = try createFolder(UUID().uuidString, in: outsideRoot, children: [UUID().uuidString], date: oldDate)
		let link = try createSymbolicLink(UUID().uuidString, in: root, to: target)
		assertIgnored(link)
		XCTAssertEqual(1, try FileManager.default.contentsOfDirectory(atPath: target.path).count)
	}

	func testFolderWithNestedFolder() throws {
		let folder = try createFolder(UUID().uuidString, in: root, children: [], date: oldDate)
		_ = try createFolder(UUID().uuidString, in: folder, children: [], date: oldDate)
		try setDate(oldDate, of: folder)
		assertIgnored(folder)
	}

	func testFolderWithSymbolicLink() throws {
		let target = try createFile(UUID().uuidString, in: outsideRoot, date: oldDate)
		let folder = try createFolder(UUID().uuidString, in: root, children: [], date: oldDate)
		_ = try createSymbolicLink(UUID().uuidString, in: folder, to: target)
		try setDate(oldDate, of: folder)
		assertIgnored(folder)
		assertExists(target)
	}

	func testFolderWithHiddenFile() throws {
		try assertIgnored(createFolder(UUID().uuidString, in: root, children: [UUID().uuidString, ".DS_Store"], date: oldDate))
	}

	func testLowercaseUUIDFile() throws {
		try assertIgnored(createFile("e621e1f8-c36c-495a-93fc-0c247a3e6e5f", in: root, date: oldDate))
	}

	func testLibraryFolder() throws {
		try assertIgnored(createFolder("CryptomatorCloudAccess", in: root, children: [UUID().uuidString], date: oldDate))
	}

	func testScratchFolder() throws {
		try assertIgnored(createFolder(AppTemporaryDirectory.folderName, in: root, children: [UUID().uuidString], date: oldDate))
	}

	func testConflictFolder() throws {
		try assertIgnored(createFolder(UUID().uuidString, in: root, children: ["Report (1).pdf"], date: oldDate))
	}

	// MARK: - Boundaries

	func testKeepsCandidateAgedExactly24Hours() throws {
		let file = try createFile(UUID().uuidString, in: root, date: now.addingTimeInterval(-24 * 60 * 60))
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertExists(file)
	}

	func testKeepsFileWithOldModificationDateButRecentChangeDate() throws {
		let file = try createFile(UUID().uuidString, in: root, date: Date().addingTimeInterval(-2 * 24 * 60 * 60))
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: Date()))
		assertExists(file)
	}

	func testLogArchiveNextToUUIDFile() throws {
		try assertIgnored(createFolder(UUID().uuidString, in: root, children: ["Logs.zip", UUID().uuidString], date: oldDate))
	}

	func testWriteAheadLogFolder() throws {
		try assertIgnored(createFolder(UUID().uuidString, in: root, children: ["db.sqlite-wal"], date: oldDate))
	}

	// MARK: - Age, Failures and Races

	func testKeepsOldFolderWithYoungChild() throws {
		let folder = try createFolder(UUID().uuidString, in: root, children: [], date: oldDate)
		_ = try createFile(UUID().uuidString, in: folder, date: youngDate)
		try setDate(oldDate, of: folder)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertExists(folder)
	}

	func testReportsFolderThatCannotBeDeleted() throws {
		let folder = try createFolder(UUID().uuidString, in: root, children: [UUID().uuidString], date: oldDate)
		try lock(folder, permissions: 0o555)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertExists(folder)
	}

	func testReportsUnreadableUUIDFolder() throws {
		let folder = try createFolder(UUID().uuidString, in: root, children: [UUID().uuidString], date: oldDate)
		try lock(folder, permissions: 0o000)
		XCTAssertEqual(.unreadable, LegacyTemporaryItemSweeper.classify(folder))
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
		assertExists(folder)
	}

	func testMissingRootLeavesNothingBehind() {
		XCTAssertFalse(LegacyTemporaryItemSweeper.sweep(root: root.appendingPathComponent("missing", isDirectory: true), now: now))
	}

	func testReportsUnlistableRoot() throws {
		_ = try createFile(UUID().uuidString, in: root, date: oldDate)
		try lock(root, permissions: 0o000)
		XCTAssertTrue(LegacyTemporaryItemSweeper.sweep(root: root, now: now))
	}

	func testKeepsChildAddedAfterClassification() throws {
		let folder = try createFolder(UUID().uuidString, in: root, children: [UUID().uuidString], date: oldDate)
		guard case let .candidate(_, children) = LegacyTemporaryItemSweeper.classify(folder) else {
			XCTFail("Folder is no candidate")
			return
		}
		let addedChild = try createFile(UUID().uuidString, in: folder, date: now)
		XCTAssertFalse(LegacyTemporaryItemSweeper.delete(folder, children: children))
		XCTAssertEqual([addedChild.lastPathComponent], try FileManager.default.contentsOfDirectory(atPath: folder.path))
	}

	// MARK: - Run If Needed

	func testRunIfNeededRecordsCleanRun() throws {
		let defaults = try makeDefaults()
		let old = try createFile(UUID().uuidString, in: root, date: oldDate)
		LegacyTemporaryItemSweeper.runIfNeeded(root: root, now: now, defaults: defaults)
		assertDeleted(old)
		XCTAssertEqual(1, defaults.integer(forKey: LegacyTemporaryItemSweeper.sweepVersionKey))
	}

	func testRunIfNeededDoesNotRecordRunThatLeftYoungItem() throws {
		let defaults = try makeDefaults()
		_ = try createFile(UUID().uuidString, in: root, date: youngDate)
		LegacyTemporaryItemSweeper.runIfNeeded(root: root, now: now, defaults: defaults)
		XCTAssertNil(defaults.object(forKey: LegacyTemporaryItemSweeper.sweepVersionKey))
	}

	func testRunIfNeededRecordsRunAfterUnlistableRoot() throws {
		let defaults = try makeDefaults()
		let old = try createFile(UUID().uuidString, in: root, date: oldDate)
		try lock(root, permissions: 0o000)
		LegacyTemporaryItemSweeper.runIfNeeded(root: root, now: now, defaults: defaults)
		XCTAssertNil(defaults.object(forKey: LegacyTemporaryItemSweeper.sweepVersionKey))

		try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
		LegacyTemporaryItemSweeper.runIfNeeded(root: root, now: now, defaults: defaults)
		assertDeleted(old)
		XCTAssertEqual(1, defaults.integer(forKey: LegacyTemporaryItemSweeper.sweepVersionKey))
	}

	func testRunIfNeededSkipsOnceRecorded() throws {
		let defaults = try makeDefaults()
		defaults.set(1, forKey: LegacyTemporaryItemSweeper.sweepVersionKey)
		let old = try createFile(UUID().uuidString, in: root, date: oldDate)
		LegacyTemporaryItemSweeper.runIfNeeded(root: root, now: now, defaults: defaults)
		assertExists(old)
	}

	// MARK: - Helpers

	private func assertIgnored(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(.ignore, LegacyTemporaryItemSweeper.classify(url), file: file, line: line)
		XCTAssertFalse(LegacyTemporaryItemSweeper.sweep(root: root, now: now), file: file, line: line)
		assertExists(url, file: file, line: line)
	}

	private func assertExists(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: url.path), "\(url.lastPathComponent) is missing", file: file, line: line)
	}

	private func assertDeleted(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: url.path), "\(url.lastPathComponent) still exists", file: file, line: line)
	}

	private func createFile(_ name: String, in folder: URL, date: Date) throws -> URL {
		let url = folder.appendingPathComponent(name, isDirectory: false)
		try Data("content".utf8).write(to: url)
		try setDate(date, of: url)
		return url
	}

	/// Backdates the folder after its children, because adding a child updates the folder's modification date.
	private func createFolder(_ name: String, in parent: URL, children: [String], date: Date) throws -> URL {
		let url = parent.appendingPathComponent(name, isDirectory: true)
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
		for child in children {
			_ = try createFile(child, in: url, date: date)
		}
		try setDate(date, of: url)
		return url
	}

	private func createSymbolicLink(_ name: String, in folder: URL, to target: URL) throws -> URL {
		let url = folder.appendingPathComponent(name, isDirectory: false)
		try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
		return url
	}

	private func setDate(_ date: Date, of url: URL) throws {
		try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
	}

	private func lock(_ url: URL, permissions: Int) throws {
		try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
		lockedURLs.append(url)
	}

	private func makeDefaults() throws -> UserDefaults {
		let suiteName = "LegacyTemporaryItemSweeperTests-\(UUID().uuidString)"
		addTeardownBlock {
			UserDefaults().removePersistentDomain(forName: suiteName)
		}
		return try XCTUnwrap(UserDefaults(suiteName: suiteName))
	}
}
