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

	func testAdmitMoveWritesRecordAndRowTogether() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)

		let reparentTask = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/Target/B"), newParentID: targetFolderID, newName: "B")

		let expectedRecord = ReparentTaskRecord(correspondingItem: 2, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/Target/B"), oldParentID: rootID, newParentID: targetFolderID)
		XCTAssertEqual(expectedRecord, reparentTask.taskRecord)
		XCTAssertEqual(expectedRecord, try getTaskRecord(for: 2))
		XCTAssertEqual(CloudPath("/A"), reparentTask.cloudPath)
		let storedMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual(storedMetadata, reparentTask.itemMetadata)
		XCTAssertEqual("B", storedMetadata.name)
		XCTAssertEqual(targetFolderID, storedMetadata.parentID)
		XCTAssertEqual(.isUploading, storedMetadata.statusCode)
	}

	func testAdmitMoveFailureLeavesNeitherRecordNorMove() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		// The maintenance mode refuses the record's insert inside the write.
		try MaintenanceDBManager(database: inMemoryDB).enableMaintenanceMode()

		XCTAssertThrowsError(try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/Target/B"), newParentID: targetFolderID, newName: "B"))

		XCTAssertThrowsError(try getTaskRecord(for: 2))
		let storedMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual("A", storedMetadata.name)
		XCTAssertEqual(rootID, storedMetadata.parentID)
		XCTAssertEqual(.isUploaded, storedMetadata.statusCode)
	}

	func testRowIsNotFlaggedAsMaybeOutdatedWhileItsMoveIsPending() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: 2)?.isMaybeOutdated)

		let reparentTask = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/B"), newParentID: rootID, newName: "B")
		XCTAssertEqual(false, try itemMetadataManager.getCachedMetadata(for: 2)?.isMaybeOutdated)

		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		XCTAssertEqual([targetFolderID], try itemMetadataManager.getMaybeOutdatedItems(withParentID: rootID).map(\.id))

		_ = try manager.restoreItem(afterRejectedMove: reparentTask.taskRecord)
		XCTAssertEqual(false, try itemMetadataManager.getCachedMetadata(for: 2)?.isMaybeOutdated)
	}

	/// A forced lock leaves the old adapter's listing running, while the next adapter deletes the move records.
	func testListingDoesNotClaimAMovedRowWhoseRecordANewManagerDeleted() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		_ = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/report"), newParentID: rootID, newName: "report")
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

		_ = try ReparentTaskDBManager(database: inMemoryDB)
		let listed = ItemMetadata(name: "Report", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([listed])

		XCTAssertNotEqual(2, listed.id)
		XCTAssertEqual("report", try itemMetadataManager.getCachedMetadata(for: 2)?.name)
	}

	func testAdmittedMoveRefusesGracefulLockOnlyWhileItsRecordExists() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let maintenanceManager = MaintenanceDBManager(database: inMemoryDB)
		let reparentTask = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/Target/B"), newParentID: targetFolderID, newName: "B")

		XCTAssertThrowsError(try maintenanceManager.enableMaintenanceMode())
		_ = try manager.finishMove(reparentTask.taskRecord)
		XCTAssertNoThrow(try maintenanceManager.enableMaintenanceMode())
	}

	func testFinishMoveLeavesItemUploadedAtItsTargetAndDeletesTheRecord() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let taskRecord = try moveLocally(itemMetadata, to: "B", in: targetFolderID)
		itemMetadata.isMaybeOutdated = true
		try inMemoryDB.update(itemMetadata)

		let finishedMetadata = try XCTUnwrap(manager.finishMove(taskRecord))
		let cachedMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual(cachedMetadata, finishedMetadata)
		XCTAssertEqual("B", cachedMetadata.name)
		XCTAssertEqual(targetFolderID, cachedMetadata.parentID)
		XCTAssertEqual(.isUploaded, cachedMetadata.statusCode)
		XCTAssertFalse(cachedMetadata.isMaybeOutdated)
		XCTAssertThrowsError(try getTaskRecord(for: 2)) { XCTAssert($0 is RecordError, "Throws the wrong error: \($0)") }
	}

	func testFinishMoveKeepsTagAndFavoriteRankWrittenDuringTheMove() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let taskRecord = try moveLocally(itemMetadata, to: "B", in: targetFolderID)
		try itemMetadataManager.setTagData(to: Data([1]), forItemWithID: 2)
		try itemMetadataManager.setFavoriteRank(to: 7, forItemWithID: 2)

		_ = try manager.finishMove(taskRecord)
		let cachedMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual(Data([1]), cachedMetadata.tagData)
		XCTAssertEqual(7, cachedMetadata.favoriteRank)
	}

	func testFinishMoveWritesTheTargetOverARowThatLeftIt() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let rowAtTheSource = ItemMetadata(id: 2, name: "A", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let taskRecord = try moveLocally(itemMetadata, to: "B", in: targetFolderID)
		try inMemoryDB.update(rowAtTheSource)

		_ = try manager.finishMove(taskRecord)
		let cachedMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual("B", cachedMetadata.name)
		XCTAssertEqual(targetFolderID, cachedMetadata.parentID)
	}

	func testFinishMoveStatusFollowsTheUploadRecord() throws {
		let withoutRecord = try cacheItem(id: 2, name: "A", parentID: rootID)
		let withActiveRecord = try cacheItem(id: 3, name: "B", parentID: rootID)
		let withErroredRecord = try cacheItem(id: 4, name: "C", parentID: rootID)
		try inMemoryDB.insertUploadTaskRecord(for: withActiveRecord)
		try inMemoryDB.insertUploadTaskRecord(for: withErroredRecord, error: NSFileProviderError(.serverUnreachable) as NSError)
		let taskRecords = try [withoutRecord, withActiveRecord, withErroredRecord].map { try moveLocally($0, to: "Moved \($0.name)", in: targetFolderID) }

		let statusCodes = try taskRecords.map { try XCTUnwrap(manager.finishMove($0)).statusCode }
		XCTAssertEqual([.isUploaded, .isUploading, .uploadError], statusCodes)
	}

	/// Earlier versions could make a folder out of a file and leave the file's record.
	func testFolderIsUploadedAfterItsMoveDespiteAnUploadRecord() throws {
		_ = try cacheItem(id: 2, name: "File", parentID: rootID)
		let folder = ItemMetadata(id: 3, name: "Folder", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		try inMemoryDB.insertUploadTaskRecord(for: folder, error: NSFileProviderError(.noSuchItem) as NSError)

		let taskRecord = try moveLocally(folder, to: "Moved", in: targetFolderID)

		XCTAssertEqual(.isUploaded, try manager.finishMove(taskRecord)?.statusCode)
	}

	func testRestoreItemAfterRejectedMoveStatusFollowsTheUploadRecord() throws {
		let withoutRecord = try cacheItem(id: 2, name: "A", parentID: rootID)
		let withActiveRecord = try cacheItem(id: 3, name: "B", parentID: rootID)
		let withErroredRecord = try cacheItem(id: 4, name: "C", parentID: rootID)
		try inMemoryDB.insertUploadTaskRecord(for: withActiveRecord)
		try inMemoryDB.insertUploadTaskRecord(for: withErroredRecord, error: NSFileProviderError(.serverUnreachable) as NSError)
		let taskRecords = try [withoutRecord, withActiveRecord, withErroredRecord].map { try moveLocally($0, to: "Moved \($0.name)", in: targetFolderID) }

		let statusCodes = try taskRecords.map { try XCTUnwrap(manager.restoreItem(afterRejectedMove: $0)).statusCode }
		XCTAssertEqual([.isUploaded, .isUploading, .uploadError], statusCodes)
	}

	func testFinishMoveLeavesALaterMove() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let earlierTaskRecord = try moveLocally(itemMetadata, to: "B", in: rootID)
		let laterTaskRecord = try moveLocally(itemMetadata, to: "C", in: targetFolderID)

		XCTAssertNil(try manager.finishMove(earlierTaskRecord))
		let cachedMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual("C", cachedMetadata.name)
		XCTAssertEqual(.isUploading, cachedMetadata.statusCode)
		XCTAssertEqual(laterTaskRecord, try getTaskRecord(for: 2))
	}

	func testNewManagerFinishesTheMovesARestartInterrupted() throws {
		let withoutRecord = try cacheItem(id: 2, name: "A", parentID: rootID)
		let withActiveRecord = try cacheItem(id: 3, name: "B", parentID: rootID)
		let withErroredRecord = try cacheItem(id: 4, name: "C", parentID: rootID)
		try inMemoryDB.insertUploadTaskRecord(for: withActiveRecord)
		try inMemoryDB.insertUploadTaskRecord(for: withErroredRecord, error: NSFileProviderError(.serverUnreachable) as NSError)
		for itemMetadata in [withoutRecord, withActiveRecord, withErroredRecord] {
			_ = try moveLocally(itemMetadata, to: "Moved \(itemMetadata.name)", in: targetFolderID)
		}

		manager = try ReparentTaskDBManager(database: inMemoryDB)
		let statusCodes = try [2, 3, 4].map { try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: $0)).statusCode }
		XCTAssertEqual([.isUploaded, .isUploading, .uploadError], statusCodes)
		XCTAssert(try manager.getTaskRecordsForItemsWhichAreSoon(in: targetFolderID).isEmpty)
	}

	func testFailedMoveWhoseMoveLandedKeepsItsIdentityAtTheTarget() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let taskRecord = try moveLocally(itemMetadata, to: "A", in: targetFolderID)
		_ = try manager.finishMove(taskRecord)

		let listedAtTarget = ItemMetadata(name: "A", type: .file, size: nil, parentID: targetFolderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([listedAtTarget])
		XCTAssertEqual(2, listedAtTarget.id)
		XCTAssertEqual(targetFolderID, try itemMetadataManager.getCachedMetadata(for: 2)?.parentID)
	}

	func testFailedMoveThatNeverLandedReappearsAtTheSource() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let taskRecord = try moveLocally(itemMetadata, to: "A", in: targetFolderID)
		_ = try manager.finishMove(taskRecord)

		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: targetFolderID)
		try itemMetadataManager.cacheMetadata([ItemMetadata]())
		for outdatedItem in try itemMetadataManager.getMaybeOutdatedItems(withParentID: targetFolderID) {
			try itemMetadataManager.removeItemMetadata(with: XCTUnwrap(outdatedItem.id))
		}
		let listedAtSource = ItemMetadata(name: "A", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([listedAtSource])

		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: 2))
		let listedID = try XCTUnwrap(listedAtSource.id)
		XCTAssertEqual(rootID, try itemMetadataManager.getCachedMetadata(for: listedID)?.parentID)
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

		_ = try createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: folderItemID)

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

		_ = try createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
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

		_ = try createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: newParentID)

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

		_ = try createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: targetCloudPath, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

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

	func testFailedMoveCancelsTheDeletionOfAFolderThatTheItemLeft() throws {
		try assertFailedMove(leavesDeletionsOf: [])
	}

	func testFailedMoveOfAnItemWithoutARowCancelsTheDeletionOfAFolderThatTheItemLeft() throws {
		try assertFailedMove(leavesDeletionsOf: []) {
			try self.itemMetadataManager.removeItemMetadata(with: 4)
		}
	}

	func testFailedMoveOfAnItemThatWasMovedAgainCancelsTheDeletionOfAFolderThatTheItemLeft() throws {
		try assertFailedMove(leavesDeletionsOf: []) {
			_ = try self.manager.admitMove(XCTUnwrap(self.itemMetadataManager.getCachedMetadata(for: 4)), sourceCloudPath: CloudPath("/Target/B"), targetCloudPath: CloudPath("/Target/C"), newParentID: 5, newName: "C")
		}
	}

	func testFailedRenameLeavesTheDeletionOfItsFolder() throws {
		try assertFailedMove(to: 3, leavesDeletionsOf: [2])
	}

	func testFailedMoveOfADeletedItemLeavesTheDeletionOfItsFolder() throws {
		for deletedID: Int64 in [4, 5] {
			try setUpWithError()
			try assertFailedMove(leavesDeletionsOf: [2, deletedID]) {
				try self.inMemoryDB.write { try DeletionTaskRecord(correspondingItem: deletedID, cloudPath: CloudPath("/Target"), parentID: 1, itemType: .folder).insert($0) }
			}
		}
	}

	/// Moves the item 4, which is two levels below the folder 2, and deletes that folder.
	private func assertFailedMove(to newParentID: Int64 = 5, leavesDeletionsOf expectedIDs: [Int64], after change: () throws -> Void = {}, file: StaticString = #filePath, line: UInt = #line) throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let items = [("Outer", rootID), ("Folder", 2), ("A", 3), ("Target", rootID)].map { ItemMetadata(name: $0.0, type: .folder, size: nil, parentID: $0.1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		try items.forEach(itemMetadataManager.cacheMetadata)
		XCTAssertEqual([2, 3, 4, 5], items.map(\.id), file: file, line: line)
		let taskRecord = try manager.admitMove(items[2], sourceCloudPath: CloudPath("/Outer/Folder/A"), targetCloudPath: CloudPath("/Target/B"), newParentID: newParentID, newName: "B").taskRecord
		try inMemoryDB.write { try DeletionTaskRecord(correspondingItem: 2, cloudPath: CloudPath("/Outer"), parentID: rootID, itemType: .folder).insert($0) }
		try change()

		try manager.cancelDeletion(ofFolderLeftBy: taskRecord)

		XCTAssertEqual(expectedIDs, try inMemoryDB.read { try DeletionTaskRecord.fetchAll($0) }.map(\.correspondingItem).sorted(), file: file, line: line)
	}

	func testRestoreItemAfterRejectedMoveLeavesAnItemWhoseSourceFolderIsGone() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		let folderID = try XCTUnwrap(folder.id)
		let itemMetadata = ItemMetadata(name: "A", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/Folder/A"), targetCloudPath: CloudPath("/A"), newParentID: rootID, newName: "A").taskRecord
		try itemMetadataManager.removeItemMetadata(with: folderID)

		XCTAssertNil(try manager.restoreItem(afterRejectedMove: taskRecord))
		XCTAssertEqual(rootID, try itemMetadataManager.getCachedMetadata(for: XCTUnwrap(itemMetadata.id))?.parentID)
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
		let taskRecord = try createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/P/A"), targetCloudPath: CloudPath("/A"), newParentID: rootID)
		itemMetadata.parentID = rootID
		try inMemoryDB.update(itemMetadata)
		parentMetadata.parentID = 3
		try inMemoryDB.update(parentMetadata)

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
		try inMemoryDB.update(firstMetadata)
		let taskRecord = try createTaskRecord(for: itemMetadata, sourceCloudPath: CloudPath("/X/A"), targetCloudPath: CloudPath("/A"), newParentID: rootID)
		itemMetadata.parentID = rootID
		try inMemoryDB.update(itemMetadata)

		XCTAssertNil(try manager.restoreItem(afterRejectedMove: taskRecord))
		XCTAssertEqual(rootID, try itemMetadataManager.getCachedMetadata(for: 4)?.parentID)
	}

	private let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
	private let targetFolderID: Int64 = 10

	private func cacheItem(id: Int64, name: String, parentID: Int64) throws -> ItemMetadata {
		if try itemMetadataManager.getCachedMetadata(for: targetFolderID) == nil {
			try itemMetadataManager.cacheMetadata(ItemMetadata(id: targetFolderID, name: "Target", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		}
		let itemMetadata = ItemMetadata(id: id, name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		return itemMetadata
	}

	/// Moves the item as `FileProviderAdapter.moveItemLocally` does.
	private func moveLocally(_ itemMetadata: ItemMetadata, to name: String, in parentID: Int64) throws -> ReparentTaskRecord {
		let sourceCloudPath = try itemMetadataManager.getCloudPath(for: XCTUnwrap(itemMetadata.id))
		let targetCloudPath = try itemMetadataManager.getCloudPath(for: parentID).appendingPathComponent(name)
		let taskRecord = try createTaskRecord(for: itemMetadata, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, newParentID: parentID)
		itemMetadata.name = name
		itemMetadata.parentID = parentID
		itemMetadata.statusCode = .isUploading
		try inMemoryDB.update(itemMetadata)
		return taskRecord
	}

	private func moveLocally(_ itemMetadata: ItemMetadata, to name: String, sourceCloudPath: CloudPath, targetCloudPath: CloudPath) throws -> ReparentTaskRecord {
		let taskRecord = try createTaskRecord(for: itemMetadata, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, newParentID: itemMetadata.parentID)
		itemMetadata.name = name
		itemMetadata.statusCode = .isUploading
		try inMemoryDB.update(itemMetadata)
		return taskRecord
	}

	private func createTaskRecord(for itemMetadata: ItemMetadata, sourceCloudPath: CloudPath, targetCloudPath: CloudPath, newParentID: Int64) throws -> ReparentTaskRecord {
		let taskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: newParentID)
		try inMemoryDB.write { db in
			try taskRecord.save(db)
		}
		return taskRecord
	}

	private func getTaskRecord(for id: Int64) throws -> ReparentTaskRecord {
		try inMemoryDB.read { db in
			try ReparentTaskRecord.find(db, key: id)
		}
	}
}
