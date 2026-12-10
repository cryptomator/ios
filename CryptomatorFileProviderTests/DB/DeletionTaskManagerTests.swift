//
//  DeletionTaskManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 12.09.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class DeletionTaskManagerTests: XCTestCase {
	var database: DatabaseQueue!
	var manager: DeletionTaskDBManager!
	var itemMetadataManager: ItemMetadataDBManager!
	var cachedFileManager: CachedFileDBManager!
	var uploadTaskManager: UploadTaskDBManager!
	var tmpDirectory: URL!

	override func setUpWithError() throws {
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		manager = createManager(fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "DeletionTaskManagerTests"))
		itemMetadataManager = ItemMetadataDBManager(database: database)
		cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "DeletionTaskManagerTests"))
		uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
		tmpDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: tmpDirectory, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		if let enumerator = FileManager.default.enumerator(atPath: tmpDirectory.path) {
			for case let relativePath as String in enumerator {
				try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: tmpDirectory.appendingPathComponent(relativePath).path)
			}
		}
		try FileManager.default.removeItem(at: tmpDirectory)
	}

	func testCreateAndGetTaskRecord() throws {
		let cloudPath = CloudPath("/Test")
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let createdTask = try manager.createTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		let fetchedTaskRecord = try getTaskRecord(for: XCTUnwrap(itemMetadata.id))
		XCTAssertEqual(fetchedTaskRecord, createdTask.taskRecord)
		XCTAssertEqual(itemMetadata.id, fetchedTaskRecord.correspondingItem)
		XCTAssertEqual(itemMetadata.parentID, fetchedTaskRecord.parentID)
		XCTAssertEqual(cloudPath, fetchedTaskRecord.cloudPath)
		XCTAssertEqual(itemMetadata, createdTask.itemMetadata)
		XCTAssertEqual(cloudPath, createdTask.cloudPath)
		XCTAssertFalse(createdTask.confirmsAbsenceOnly)
	}

	func testRemoveTaskRecord() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let createdTask = try manager.createTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		try manager.removeTaskRecord(createdTask.taskRecord)
		XCTAssertThrowsError(try getTaskRecord(for: XCTUnwrap(itemMetadata.id))) { error in
			guard case DBManagerError.taskNotFound = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testGetConfirmationTask() throws {
		let cloudPath = CloudPath("/Test")
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try manager.createTask(for: itemMetadata, cloudPath: cloudPath).taskRecord
		let confirmationTask = try XCTUnwrap(manager.getConfirmationTask(for: taskRecord))
		XCTAssertEqual(itemMetadata, confirmationTask.itemMetadata)
		XCTAssertEqual(taskRecord, confirmationTask.taskRecord)
		XCTAssertEqual(cloudPath, confirmationTask.cloudPath)
		XCTAssert(confirmationTask.confirmsAbsenceOnly)
	}

	func testGetConfirmationTaskReturnsNilForReplacedOrRemovedRecord() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let replacedRecord = try manager.createTask(for: itemMetadata, cloudPath: CloudPath("/Test")).taskRecord
		let laterRecord = try manager.createTask(for: itemMetadata, cloudPath: CloudPath("/Renamed")).taskRecord

		XCTAssertNil(try manager.getConfirmationTask(for: replacedRecord))

		try manager.removeTaskRecord(laterRecord)
		XCTAssertNil(try manager.getConfirmationTask(for: laterRecord))
	}

	func testInitKeepsRecords() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try manager.createTask(for: itemMetadata, cloudPath: CloudPath("/Test")).taskRecord

		_ = createManager(fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "DeletionTaskManagerTests"))

		XCTAssertEqual(taskRecord, try getTaskRecord(for: XCTUnwrap(itemMetadata.id)))
	}

	func testGetAllTaskRecords() throws {
		let fileMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let folderMetadata = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([fileMetadata, folderMetadata])
		let fileRecord = try manager.createTask(for: fileMetadata, cloudPath: CloudPath("/File")).taskRecord
		let folderRecord = try manager.createTask(for: folderMetadata, cloudPath: CloudPath("/Folder")).taskRecord

		let taskRecords = try manager.getAllTaskRecords()

		XCTAssertEqual(Set([fileRecord.correspondingItem, folderRecord.correspondingItem]), Set(taskRecords.map(\.correspondingItem)))
	}

	func testHasPendingDeletionOnItemOrAncestorOf() throws {
		let grandparent = try insertFolder(named: "Grandparent", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let parent = try insertFolder(named: "Parent", parentID: grandparent)
		let grandchild = try insertFile(named: "Grandchild", parentID: parent)
		let sibling = try insertFolder(named: "Sibling", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let siblingChild = try insertFile(named: "SiblingChild", parentID: sibling)
		XCTAssertFalse(try manager.hasPendingDeletion(onItemOrAncestorOf: grandchild))

		_ = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: grandparent)), cloudPath: CloudPath("/Grandparent"))

		XCTAssert(try manager.hasPendingDeletion(onItemOrAncestorOf: grandparent))
		XCTAssert(try manager.hasPendingDeletion(onItemOrAncestorOf: grandchild))
		XCTAssertFalse(try manager.hasPendingDeletion(onItemOrAncestorOf: sibling))
		XCTAssertFalse(try manager.hasPendingDeletion(onItemOrAncestorOf: siblingChild))
		XCTAssertFalse(try manager.hasPendingDeletion(onItemOrAncestorOf: NSFileProviderItemIdentifier.rootContainerDatabaseValue))
	}

	func testHasPendingDeletionReaches1025LevelsBelowTheRecord() throws {
		let recordedFolder = try insertFolder(named: "Recorded", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		var chain = [recordedFolder]
		try database.write { db in
			for depth in 1 ... 1026 {
				let folder = ItemMetadata(name: "Level \(depth)", type: .folder, size: nil, parentID: chain.last!, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
				try folder.insert(db)
				chain.append(folder.id!)
			}
		}
		_ = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: recordedFolder)), cloudPath: CloudPath("/Recorded"))

		XCTAssert(try manager.hasPendingDeletion(onItemOrAncestorOf: chain[1025]))
		XCTAssertFalse(try manager.hasPendingDeletion(onItemOrAncestorOf: chain[1026]))
	}

	// MARK: - Finish Deletion

	func testFinishDeletionRemovesCachedDescendantsDespiteForeignKey() throws {
		let folder = try insertFolder(named: "Folder", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let subfolder = try insertFolder(named: "Subfolder", parentID: folder)
		let file = try insertFile(named: "File", parentID: subfolder)
		let localURL = try cacheFile(for: file)
		let fileMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: file))
		_ = try uploadTaskManager.createNewTaskRecord(for: fileMetadata)
		try uploadTaskManager.updateTaskRecord(for: fileMetadata, with: NSFileProviderError(.serverUnreachable) as NSError)
		let taskRecord = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: folder)), cloudPath: CloudPath("/Folder")).taskRecord

		XCTAssertNotNil(try manager.finishDeletion(taskRecord))

		XCTAssertFalse(FileManager.default.fileExists(atPath: localURL.path))
		try database.read { db in
			XCTAssertEqual(0, try ItemMetadata.filter(keys: [folder, subfolder, file]).fetchCount(db))
			XCTAssertEqual(0, try LocalCachedFileInfo.fetchCount(db))
			XCTAssertEqual(0, try UploadTaskRecord.fetchCount(db))
			XCTAssertEqual(0, try DeletionTaskRecord.fetchCount(db))
		}
	}

	func testFinishDeletionReportsTheRowsInTheFolderWhenItFinishes() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folder = try insertFolder(named: "Folder", parentID: rootID)
		let movedOut = try insertFile(named: "MovedOut", parentID: folder)
		let movedIn = try insertFile(named: "MovedIn", parentID: rootID)
		let taskRecord = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: folder)), cloudPath: CloudPath("/Folder")).taskRecord
		try database.write { db in
			try db.execute(sql: "UPDATE itemMetadata SET parentID = ? WHERE id = ?", arguments: [rootID, movedOut])
			try db.execute(sql: "UPDATE itemMetadata SET parentID = ? WHERE id = ?", arguments: [folder, movedIn])
		}

		XCTAssertEqual(Set([folder, movedIn]), try Set(XCTUnwrap(manager.finishDeletion(taskRecord))))
		XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: movedOut))
	}

	func testFinishDeletionRemovesImmutableCachedFile() throws {
		let file = try insertFile(named: "File", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let localURL = try cacheFile(for: file)
		try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: localURL.path)
		let taskRecord = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: file)), cloudPath: CloudPath("/File")).taskRecord

		XCTAssertNotNil(try manager.finishDeletion(taskRecord))

		XCTAssertFalse(FileManager.default.fileExists(atPath: localURL.path))
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: file))
	}

	func testFinishDeletionKeepsRowsWhenFileRemovalFails() throws {
		let file = try insertFile(named: "File", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let localURL = try cacheFile(for: file)
		let taskRecord = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: file)), cloudPath: CloudPath("/File")).taskRecord
		let manager = createManager(fileManagerHelper: FailingMoveFileManagerHelper(failingURL: localURL))

		XCTAssertThrowsError(try manager.finishDeletion(taskRecord))

		XCTAssert(FileManager.default.fileExists(atPath: localURL.path))
		XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: file))
		XCTAssertNotNil(try cachedFileManager.getLocalCachedFileInfo(for: file))
		XCTAssertEqual(taskRecord, try getTaskRecord(for: file))
	}

	func testFinishDeletionRestoresFilesWhenASecondRemovalFails() throws {
		let folder = try insertFolder(named: "Folder", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let firstFile = try insertFile(named: "First", parentID: folder)
		let secondFile = try insertFile(named: "Second", parentID: folder)
		let firstURL = try cacheFile(for: firstFile)
		let secondURL = try cacheFile(for: secondFile)
		try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: firstURL.path)
		let taskRecord = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: folder)), cloudPath: CloudPath("/Folder")).taskRecord
		let manager = createManager(fileManagerHelper: FailingMoveFileManagerHelper(failingURL: secondURL))

		XCTAssertThrowsError(try manager.finishDeletion(taskRecord))

		XCTAssert(FileManager.default.fileExists(atPath: firstURL.path))
		XCTAssertEqual(true, try FileManager.default.attributesOfItem(atPath: firstURL.path)[.immutable] as? Bool, "The put-back file lost its immutable attribute")
		XCTAssert(FileManager.default.fileExists(atPath: secondURL.path))
		XCTAssertEqual(3, try itemMetadataManager.getCachedMetadata(forIDs: [folder, firstFile, secondFile]).count)
		XCTAssertNotNil(try cachedFileManager.getLocalCachedFileInfo(for: firstFile))
		XCTAssertNotNil(try cachedFileManager.getLocalCachedFileInfo(for: secondFile))
		XCTAssertEqual(taskRecord, try getTaskRecord(for: folder))
	}

	func testFinishDeletionRemovesRowsOfAFileAlreadyGoneOnDisk() throws {
		let file = try insertFile(named: "File", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let localURL = try cacheFile(for: file)
		try FileManager.default.removeItem(at: localURL)
		let taskRecord = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: file)), cloudPath: CloudPath("/File")).taskRecord

		XCTAssertNotNil(try manager.finishDeletion(taskRecord))

		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: file))
		XCTAssertNil(try cachedFileManager.getLocalCachedFileInfo(for: file))
		XCTAssertThrowsError(try getTaskRecord(for: file))
	}

	/// The staging folder goes with a plain `FileManager` removal, like the startup purge's, which an immutable file refuses.
	func testFinishDeletionOfImmutableFileRemovesItsStagingFolder() throws {
		let file = try insertFile(named: "File", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let localURL = try cacheFile(for: file)
		try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: localURL.path)
		let taskRecord = try manager.createTask(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: file)), cloudPath: CloudPath("/File")).taskRecord
		let fileManagerHelper = RecordingMoveFileManagerHelper()
		let manager = createManager(fileManagerHelper: fileManagerHelper)

		XCTAssertNotNil(try manager.finishDeletion(taskRecord))

		let stagedURL = try XCTUnwrap(fileManagerHelper.targetURLs.first)
		let stagingFolder = stagedURL.deletingLastPathComponent()
		defer {
			try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: stagedURL.path)
			try? FileManager.default.removeItem(at: stagingFolder)
		}
		XCTAssertFalse(FileManager.default.fileExists(atPath: stagingFolder.path), "Left the staging folder behind")
	}

	func testFinishDeletionReturnsNilForReplacedOrMissingRecord() throws {
		let file = try insertFile(named: "File", parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let fileMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: file))
		let replacedRecord = try manager.createTask(for: fileMetadata, cloudPath: CloudPath("/File")).taskRecord
		_ = try manager.createTask(for: fileMetadata, cloudPath: CloudPath("/Renamed"))

		XCTAssertNil(try manager.finishDeletion(replacedRecord))
		XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: file))

		let missingRecord = DeletionTaskRecord(correspondingItem: file + 1, cloudPath: CloudPath("/Missing"), parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, itemType: .file)
		XCTAssertNil(try manager.finishDeletion(missingRecord))
	}

	// MARK: - Helpers

	private func createManager(fileManagerHelper: CachedFileManagerHelper) -> DeletionTaskDBManager {
		return DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper)
	}

	private func getTaskRecord(for id: Int64) throws -> DeletionTaskRecord {
		try database.read { db in
			guard let taskRecord = try DeletionTaskRecord.fetchOne(db, key: id) else {
				throw DBManagerError.taskNotFound
			}
			return taskRecord
		}
	}

	private func insertFolder(named name: String, parentID: Int64) throws -> Int64 {
		let folder = ItemMetadata(name: name, type: .folder, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		return try XCTUnwrap(folder.id)
	}

	private func insertFile(named name: String, parentID: Int64) throws -> Int64 {
		let file = ItemMetadata(name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(file)
		return try XCTUnwrap(file.id)
	}

	private func cacheFile(for id: Int64) throws -> URL {
		let localURL = tmpDirectory.appendingPathComponent(UUID().uuidString)
		try Data("content".utf8).write(to: localURL)
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
		return localURL
	}

	private final class RecordingMoveFileManagerHelper: CachedFileManagerHelper, @unchecked Sendable {
		private(set) var targetURLs = [URL]()

		init() {
			super.init(fileCoordinatorPurposeIdentifier: "DeletionTaskManagerTests")
		}

		override func moveItem(at sourceURL: URL, to targetURL: URL) throws -> Bool {
			targetURLs.append(targetURL)
			return try super.moveItem(at: sourceURL, to: targetURL)
		}
	}

	private final class FailingMoveFileManagerHelper: CachedFileManagerHelper, @unchecked Sendable {
		private let failingURL: URL

		init(failingURL: URL) {
			self.failingURL = failingURL
			super.init(fileCoordinatorPurposeIdentifier: "DeletionTaskManagerTests")
		}

		override func moveItem(at sourceURL: URL, to targetURL: URL) throws -> Bool {
			if sourceURL.standardizedFileURL == failingURL.standardizedFileURL {
				throw CocoaError(.fileWriteNoPermission)
			}
			return try super.moveItem(at: sourceURL, to: targetURL)
		}
	}
}
