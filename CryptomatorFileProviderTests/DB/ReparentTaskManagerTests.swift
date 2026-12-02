//
//  ReparentTaskManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 22.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class ReparentTaskManagerTests: XCTestCase {
	var manager: ReparentTaskDBManager!
	var itemMetadataManager: ItemMetadataDBManager!
	var inMemoryDB: DatabaseQueue!

	override func setUpWithError() throws {
		inMemoryDB = try DatabaseQueue()
		try DatabaseHelper.migrate(inMemoryDB)
		manager = try ReparentTaskDBManager(database: inMemoryDB)
		itemMetadataManager = ItemMetadataDBManager(database: inMemoryDB)
	}

	func testCreateAndGetTask() throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Foo.txt")
		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let newParentID: Int64 = 3
		let createdTask = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: newParentID)
		let fetchedTask = try getTaskRecord(for: itemID)
		XCTAssertEqual(createdTask, fetchedTask)
		XCTAssertEqual(itemID, fetchedTask.correspondingItem)
		XCTAssertEqual(sourceCloudPath, fetchedTask.sourceCloudPath)
		XCTAssertEqual(targetCloudPath, fetchedTask.targetCloudPath)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, fetchedTask.oldParentID)
		XCTAssertEqual(newParentID, fetchedTask.newParentID)
	}

	func testDeleteTask() throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Foo.txt")
		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: 3)
		let task = try getTaskRecord(for: itemID)
		try manager.removeTaskRecord(task)
		XCTAssertThrowsError(try getTaskRecord(for: itemID)) { error in
			guard case DBManagerError.taskNotFound = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testGetTasksWithOldParentIDWithDirectoryChange() throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Foo/Bar.txt")

		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		let folderItemID: Int64 = 3
		let folderItemMetadata = ItemMetadata(id: folderItemID, name: "Foo", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try itemMetadataManager.cacheMetadata(folderItemMetadata)

		_ = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: folderItemID)

		let retrievedTasks = try manager.getTaskRecordsForItemsWhichWere(in: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssertEqual(1, retrievedTasks.count)
		XCTAssertEqual(itemID, retrievedTasks[0].correspondingItem)
		XCTAssertEqual(sourceCloudPath, retrievedTasks[0].sourceCloudPath)
		XCTAssertEqual(targetCloudPath, retrievedTasks[0].targetCloudPath)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, retrievedTasks[0].oldParentID)
		XCTAssertEqual(folderItemID, retrievedTasks[0].newParentID)
	}

	func testGetTasksWithOldParentIDOnlyRename() throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Test2 - Only Renamed.txt")

		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		_ = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let retrievedTasks = try manager.getTaskRecordsForItemsWhichWere(in: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssertEqual(1, retrievedTasks.count)
		XCTAssertEqual(itemID, retrievedTasks[0].correspondingItem)
		XCTAssertEqual(sourceCloudPath, retrievedTasks[0].sourceCloudPath)
		XCTAssertEqual(targetCloudPath, retrievedTasks[0].targetCloudPath)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, retrievedTasks[0].oldParentID)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, retrievedTasks[0].newParentID)
	}

	func testGetTasksWithNewParentIdWithDirectoryChange() throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Foo/Test.txt")
		let newParentID: Int64 = 3

		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		_ = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: newParentID)

		let retrievedTasks = try manager.getTaskRecordsForItemsWhichAreSoon(in: newParentID)
		XCTAssertEqual(1, retrievedTasks.count)
		XCTAssertEqual(itemID, retrievedTasks[0].correspondingItem)
		XCTAssertEqual(sourceCloudPath, retrievedTasks[0].sourceCloudPath)
		XCTAssertEqual(targetCloudPath, retrievedTasks[0].targetCloudPath)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, retrievedTasks[0].oldParentID)
		XCTAssertEqual(newParentID, retrievedTasks[0].newParentID)
	}

	func testGetTasksWithNewParentIdOnlyRename() throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Test2 - Only Renamed.txt")

		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		_ = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

		let retrievedTasks = try manager.getTaskRecordsForItemsWhichAreSoon(in: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssertEqual(1, retrievedTasks.count)
		XCTAssertEqual(itemID, retrievedTasks[0].correspondingItem)
		XCTAssertEqual(sourceCloudPath, retrievedTasks[0].sourceCloudPath)
		XCTAssertEqual(targetCloudPath, retrievedTasks[0].targetCloudPath)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, retrievedTasks[0].oldParentID)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, retrievedTasks[0].newParentID)
	}

	func testRestoreItemAfterRejectedMoveKeepsItsIdentityThroughTheNextListing() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let itemMetadata = ItemMetadata(id: 2, name: "A", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, favoriteRank: 1, tagData: Data([1]))
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try moveLocally(itemMetadata, to: "B", sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/B"))

		let restoredItemMetadata = try XCTUnwrap(manager.restoreItem(afterRejectedMove: taskRecord))
		XCTAssertEqual("A", restoredItemMetadata.name)
		XCTAssertEqual(rootID, restoredItemMetadata.parentID)
		XCTAssertEqual(.isUploaded, restoredItemMetadata.statusCode)
		XCTAssert(try manager.getTaskRecordsForItemsWhichAreSoon(in: rootID).isEmpty)

		let listedA = ItemMetadata(name: "A", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let listedB = ItemMetadata(name: "B", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([listedA, listedB])
		let cachedA = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual("A", cachedA.name)
		XCTAssertEqual(1, cachedA.favoriteRank)
		XCTAssertEqual(Data([1]), cachedA.tagData)
		let listedBID = try XCTUnwrap(listedB.id)
		XCTAssertNotEqual(2, listedBID)
		let cachedB = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: listedBID))
		XCTAssertEqual(.isUploaded, cachedB.statusCode)
		XCTAssertNil(cachedB.favoriteRank)
		XCTAssertNil(cachedB.tagData)
	}

	func testRestoreItemAfterRejectedMoveLeavesALaterMove() throws {
		let itemMetadata = ItemMetadata(id: 2, name: "A", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let rejectedTaskRecord = try moveLocally(itemMetadata, to: "B", sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/B"))
		let laterTaskRecord = try moveLocally(itemMetadata, to: "C", sourceCloudPath: CloudPath("/B"), targetCloudPath: CloudPath("/C"))

		XCTAssertNil(try manager.restoreItem(afterRejectedMove: rejectedTaskRecord))
		XCTAssertEqual("C", try itemMetadataManager.getCachedMetadata(for: 2)?.name)
		XCTAssertEqual(laterTaskRecord, try getTaskRecord(for: 2))
	}

	func testRestoreItemAfterRejectedMoveLeavesATakenSource() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let itemMetadata = ItemMetadata(id: 2, name: "A", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try moveLocally(itemMetadata, to: "B", sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/B"))
		try itemMetadataManager.cacheMetadata(ItemMetadata(id: 3, name: "A", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true))

		XCTAssertNil(try manager.restoreItem(afterRejectedMove: taskRecord))
		XCTAssertEqual("B", try itemMetadataManager.getCachedMetadata(for: 2)?.name)
		XCTAssertEqual(taskRecord, try getTaskRecord(for: 2))
	}

	func testRestoreItemAfterRejectedMoveLeavesItemWhoseOldParentNowLiesBelowIt() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let parentMetadata = ItemMetadata(id: 2, name: "P", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemMetadata = ItemMetadata(id: 3, name: "A", type: .folder, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([parentMetadata, itemMetadata])
		let taskRecord = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/P/A"), targetCloudPath: CloudPath("/A"), newParentID: rootID)
		itemMetadata.parentID = rootID
		try itemMetadataManager.updateMetadata(itemMetadata)
		parentMetadata.parentID = 3
		try itemMetadataManager.updateMetadata(parentMetadata)

		XCTAssertNil(try manager.restoreItem(afterRejectedMove: taskRecord))
		XCTAssertEqual(rootID, try itemMetadataManager.getCachedMetadata(for: 3)?.parentID)
		XCTAssertEqual(taskRecord, try getTaskRecord(for: 3))
	}

	func testRestoreItemAfterRejectedMoveStopsAtParentCycle() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let firstMetadata = ItemMetadata(id: 2, name: "X", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let secondMetadata = ItemMetadata(id: 3, name: "Y", type: .folder, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemMetadata = ItemMetadata(id: 4, name: "A", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([firstMetadata, secondMetadata, itemMetadata])
		firstMetadata.parentID = 3
		try itemMetadataManager.updateMetadata(firstMetadata)
		let taskRecord = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/X/A"), targetCloudPath: CloudPath("/A"), newParentID: rootID)
		itemMetadata.parentID = rootID
		try itemMetadataManager.updateMetadata(itemMetadata)

		XCTAssertNil(try manager.restoreItem(afterRejectedMove: taskRecord))
		XCTAssertEqual(rootID, try itemMetadataManager.getCachedMetadata(for: 4)?.parentID)
	}

	private func moveLocally(_ itemMetadata: ItemMetadata, to name: String, sourceCloudPath: CloudPath, targetCloudPath: CloudPath) throws -> ReparentTaskRecord {
		let taskRecord = try manager.createTaskRecord(for: itemMetadata, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, newParentID: itemMetadata.parentID)
		itemMetadata.name = name
		itemMetadata.statusCode = .isUploading
		try itemMetadataManager.updateMetadata(itemMetadata)
		return taskRecord
	}

	private func getTaskRecord(for id: Int64) throws -> ReparentTaskRecord {
		try inMemoryDB.read { db in
			guard let task = try ReparentTaskRecord.fetchOne(db, key: id) else {
				throw DBManagerError.taskNotFound
			}
			return task
		}
	}
}
