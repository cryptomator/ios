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
		manager = ReparentTaskDBManager(database: inMemoryDB)
		itemMetadataManager = ItemMetadataDBManager(database: inMemoryDB)
	}

	func testAdmitMoveWritesRecordAndRowTogether() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)

		let reparentTask = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/Target/B"), newParentID: targetFolderID, newName: "B")

		let expectedRecord = ReparentTaskRecord(correspondingItem: 2, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/Target/B"), oldParentID: rootID, newParentID: targetFolderID, admissionOrder: 1)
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

	func testEachAdmittedMoveGetsTheHighestNumber() throws {
		func admitMove(ofItemWithID id: Int64) throws -> ReparentTaskRecord {
			let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
			return try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/Source"), targetCloudPath: CloudPath("/Target"), newParentID: rootID, newName: "Target").taskRecord
		}
		for id: Int64 in [2, 3, 4] {
			_ = try cacheItem(id: id, name: "Item \(id)", parentID: rootID)
		}

		let replacedRecord = try admitMove(ofItemWithID: 2)
		let secondRecord = try admitMove(ofItemWithID: 3)
		let thirdRecord = try admitMove(ofItemWithID: 2)
		XCTAssertNil(try manager.finishMove(replacedRecord), "Ended a later move with the same paths")
		XCTAssertNotNil(try manager.finishMove(secondRecord))
		let fourthRecord = try admitMove(ofItemWithID: 4)

		XCTAssertEqual([1, 2, 3, 4], [replacedRecord, secondRecord, thirdRecord, fourthRecord].map(\.admissionOrder))
		XCTAssertEqual([thirdRecord, fourthRecord], try [getTaskRecord(for: 2), getTaskRecord(for: 4)])
	}

	func testRowIsNotFlaggedAsMaybeOutdatedWhileItsMoveIsPending() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: 2)?.isMaybeOutdated)

		let reparentTask = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/B"), newParentID: rootID, newName: "B")
		XCTAssertEqual(false, try itemMetadataManager.getCachedMetadata(for: 2)?.isMaybeOutdated)

		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		XCTAssertEqual([targetFolderID], try itemMetadataManager.getMaybeOutdatedItems(withParentID: rootID).map(\.id))

		_ = try manager.restoreItem(afterFailedMove: reparentTask.taskRecord)
		XCTAssertEqual(false, try itemMetadataManager.getCachedMetadata(for: 2)?.isMaybeOutdated)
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

	func testRestoreItemAfterFailedMoveStatusFollowsTheUploadRecord() throws {
		let withoutRecord = try cacheItem(id: 2, name: "A", parentID: rootID)
		let withActiveRecord = try cacheItem(id: 3, name: "B", parentID: rootID)
		let withErroredRecord = try cacheItem(id: 4, name: "C", parentID: rootID)
		try inMemoryDB.insertUploadTaskRecord(for: withActiveRecord)
		try inMemoryDB.insertUploadTaskRecord(for: withErroredRecord, error: NSFileProviderError(.serverUnreachable) as NSError)
		let taskRecords = try [withoutRecord, withActiveRecord, withErroredRecord].map { try moveLocally($0, to: "Moved \($0.name)", in: targetFolderID) }

		let statusCodes = try taskRecords.map { try XCTUnwrap(manager.restoreItem(afterFailedMove: $0).restoredMove).itemMetadata.statusCode }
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

	func testNewManagerKeepsTheMovesARestartInterrupted() throws {
		for id: Int64 in [2, 3, 4, 5] {
			_ = try moveLocally(cacheItem(id: id, name: "Item \(id)", parentID: rootID), to: "Moved \(id)", in: targetFolderID)
		}
		// Files moved item 3 first, and an earlier version admitted the moves of items 4 and 5.
		try inMemoryDB.write { db in
			for (id, admissionOrder) in [(2, 2), (3, 1), (4, nil), (5, nil)] as [(Int64, Int64?)] {
				try ReparentTaskRecord.filter(key: id).updateAll(db, ReparentTaskRecord.Columns.admissionOrder.set(to: admissionOrder))
			}
		}

		manager = ReparentTaskDBManager(database: inMemoryDB)

		XCTAssertEqual([4, 5, 3, 2], try manager.getInterruptedMoves().map(\.correspondingItem))
		let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		XCTAssertEqual(ItemPlace(parentID: targetFolderID, name: "Moved 2"), itemMetadata.place)
		XCTAssertEqual(.isUploading, itemMetadata.statusCode)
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

	func testRestoreItemAfterFailedMoveKeepsItsIdentityThroughTheNextListing() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let itemMetadata = ItemMetadata(id: 2, name: "A", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, favoriteRank: 1, tagData: Data([1]))
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try moveLocally(itemMetadata, to: "B", sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/B"))

		let restoredItemMetadata = try XCTUnwrap(manager.restoreItem(afterFailedMove: taskRecord).restoredMove).itemMetadata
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

	func testRestoreItemAfterFailedMoveLeavesALaterMove() throws {
		let itemMetadata = ItemMetadata(id: 2, name: "A", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let rejectedTaskRecord = try moveLocally(itemMetadata, to: "B", sourceCloudPath: CloudPath("/A"), targetCloudPath: CloudPath("/B"))
		let laterTaskRecord = try moveLocally(itemMetadata, to: "C", sourceCloudPath: CloudPath("/B"), targetCloudPath: CloudPath("/C"))

		guard case .noRecord = try manager.restoreItem(afterFailedMove: rejectedTaskRecord) else {
			return XCTFail("Put back an item that a later move owns")
		}
		XCTAssertEqual("C", try itemMetadataManager.getCachedMetadata(for: 2)?.name)
		XCTAssertEqual(laterTaskRecord, try getTaskRecord(for: 2))
	}

	func testFailedMoveCancelsTheDeletionOfAFolderThatTheItemLeft() throws {
		try assertFailedMove(leavesDeletionsOf: [])
	}

	func testFailedMoveOfAnItemWithoutARowCancelsTheDeletionOfAFolderThatTheItemLeft() throws {
		try assertFailedMove(leavesDeletionsOf: [], after: {
			try self.itemMetadataManager.removeItemMetadata(with: 4)
		}, endedBy: { try self.manager.cancelDeletions(ofFolderWithID: $0.oldParentID, leftFor: $0.newParentID) })
	}

	func testFailedRenameOfAnItemWithoutARowLeavesTheDeletionOfItsFolder() throws {
		try assertFailedMove(to: 3, leavesDeletionsOf: [2], after: {
			try self.itemMetadataManager.removeItemMetadata(with: 4)
		}, endedBy: { try self.manager.cancelDeletions(ofFolderWithID: $0.oldParentID, leftFor: $0.newParentID) })
	}

	func testFailedMoveWhoseRecordIsGoneLeavesTheDeletionOfAFolderThatTheItemLeft() throws {
		try assertFailedMove(leavesDeletionsOf: [2]) {
			_ = try self.manager.admitMove(XCTUnwrap(self.itemMetadataManager.getCachedMetadata(for: 4)), sourceCloudPath: CloudPath("/Target/B"), targetCloudPath: CloudPath("/Target/C"), newParentID: 5, newName: "C")
		}
	}

	func testFailedRenameLeavesTheDeletionOfItsFolder() throws {
		try assertFailedMove(to: 3, leavesDeletionsOf: [2])
	}

	/// The target can be about to leave the deleted folder.
	func testFailedMoveBetweenFoldersOfADeletedFolderCancelsItsDeletion() throws {
		try assertFailedMove(to: 2, leavesDeletionsOf: [])
	}

	func testUnsettledMoveOfADeletedItemLeavesTheDeletionOfItsFolder() throws {
		try assertFailedMove(leavesDeletionsOf: [2], after: {
			_ = try self.delete(itemWithID: 4)
		}, endedBy: { try self.manager.restoreItem(afterFailedMove: $0, cancellingDeletions: true) })
	}

	func testFailedMoveOfADeletedItemLeavesTheDeletionOfItsFolder() throws {
		try assertFailedMove(leavesDeletionsOf: [2, 4]) {
			_ = try self.delete(itemWithID: 4)
		}
	}

	/// Another move can be waiting to take the item out of the deleted folder.
	func testFailedMoveIntoADeletedFolderCancelsTheDeletionOfAFolderThatTheItemLeft() throws {
		try assertFailedMove(leavesDeletionsOf: [5]) {
			_ = try self.delete(itemWithID: 5)
		}
	}

	/// Moves the item 4, which is two levels below the folder 2, and deletes that folder.
	private func assertFailedMove(to newParentID: Int64 = 5, leavesDeletionsOf expectedIDs: [Int64], after change: () throws -> Void = {}, endedBy endMove: ((ReparentTaskRecord) throws -> Any)? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let items = [("Outer", rootID), ("Folder", 2), ("A", 3), ("Target", rootID)].map { ItemMetadata(name: $0.0, type: .folder, size: nil, parentID: $0.1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		try items.forEach(itemMetadataManager.cacheMetadata)
		XCTAssertEqual([2, 3, 4, 5], items.map(\.id), file: file, line: line)
		let taskRecord = try manager.admitMove(items[2], sourceCloudPath: CloudPath("/Outer/Folder/A"), targetCloudPath: CloudPath("/Target/B"), newParentID: newParentID, newName: "B").taskRecord
		try inMemoryDB.write { try DeletionTaskRecord(correspondingItem: 2, cloudPath: CloudPath("/Outer"), parentID: rootID, itemType: .folder).insert($0) }
		try change()

		_ = try (endMove ?? manager.restoreItem(afterFailedMove:))(taskRecord)

		XCTAssertEqual(expectedIDs, try getIDsOfDeletedItems(), file: file, line: line)
	}

	func testRestoreItemAfterFailedMoveLeavesAnItemWhoseSourceFolderIsGone() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		let folderID = try XCTUnwrap(folder.id)
		let itemMetadata = ItemMetadata(name: "A", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try manager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/Folder/A"), targetCloudPath: CloudPath("/A"), newParentID: rootID, newName: "A").taskRecord
		try itemMetadataManager.removeItemMetadata(with: folderID)

		let itemID = try XCTUnwrap(itemMetadata.id)
		let deletion = try delete(itemWithID: itemID)
		XCTAssertEqual([deletion], try manager.restoreItem(afterFailedMove: taskRecord).moveLeftAtTarget?.keptItems.cancelledDeletions)
		XCTAssertEqual(rootID, try itemMetadataManager.getCachedMetadata(for: itemID)?.parentID)
		XCTAssertNil(try manager.getTaskRecord(for: itemID))
	}

	func testRestoreItemAfterFailedMoveIgnoresAnotherRowOfItsName() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let taskRecord = try moveLocally(itemMetadata, to: "B", in: rootID)
		try itemMetadataManager.cacheMetadata(ItemMetadata(id: 3, name: "A", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true))

		XCTAssertNotNil(try manager.restoreItem(afterFailedMove: taskRecord).restoredMove)
		XCTAssertEqual("A", try itemMetadataManager.getCachedMetadata(for: 2)?.name)
		XCTAssertNil(try manager.getTaskRecord(for: 2))
	}

	func testRestoreItemAfterFailedMoveAlsoPutsBackItsOldParentThatNowLiesBelowIt() throws {
		for cancelsDeletions in [false, true] {
			try setUpWithError()
			try cacheFolders(["P": rootID, "A": 2])
			let taskRecord = try admitMove(ofItemWithID: 3, to: rootID)
			_ = try admitMove(ofItemWithID: 2, to: 3)

			XCTAssertNotNil(try manager.restoreItem(afterFailedMove: taskRecord, cancellingDeletions: cancelsDeletions).restoredMove)

			XCTAssertEqual([rootID, 2], try getParentIDs(ofItemsWithIDs: [2, 3]))
			XCTAssertNil(try manager.getTaskRecord(for: 2))
			XCTAssertNil(try manager.getTaskRecord(for: 3))
		}
	}

	/// The old parent's own old parent lies below the item as well.
	func testRestoreItemAfterFailedMovePutsBackEveryMoveThatKeepsItsOldParentBelowIt() throws {
		try cacheFolders(["Q": rootID, "P": 2, "A": 3, "Other": rootID])
		let taskRecord = try admitMove(ofItemWithID: 4, to: rootID)
		_ = try admitMove(ofItemWithID: 3, to: 4)
		_ = try admitMove(ofItemWithID: 2, to: 4)
		let unrelatedTaskRecord = try admitMove(ofItemWithID: 5, to: 4)

		XCTAssertNotNil(try manager.restoreItem(afterFailedMove: taskRecord).restoredMove)

		XCTAssertEqual([rootID, 2, 3, 4], try getParentIDs(ofItemsWithIDs: [2, 3, 4, 5]))
		XCTAssertEqual([unrelatedTaskRecord], try manager.getTaskRecordsForItemsWhichAreSoon(in: 4))
	}

	/// The rename can be running, so its record has to stay.
	func testRestoreItemAfterFailedMoveLeavesTheRenameOfAFolderOnTheWay() throws {
		try cacheFolders(["Q": rootID, "P": 2, "A": 3])
		let taskRecord = try admitMove(ofItemWithID: 4, to: rootID)
		let renameRecord = try moveLocally(XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 3)), to: "Renamed", in: 2)
		_ = try admitMove(ofItemWithID: 2, to: 4)

		XCTAssertNotNil(try manager.restoreItem(afterFailedMove: taskRecord).restoredMove)

		XCTAssertEqual([rootID, 2, 3], try getParentIDs(ofItemsWithIDs: [2, 3, 4]))
		XCTAssertEqual(renameRecord, try manager.getTaskRecord(for: 3))
		XCTAssertEqual("Renamed", try itemMetadataManager.getCachedMetadata(for: 3)?.name)
	}

	/// The cloud still holds /O/P/X, although the rows say that O is empty.
	func testFailedMoveCancelsTheDeletionOfAFolderThatItsOldParentLeft() throws {
		for isOldParentDeleted in [false, true] {
			try setUpWithError()
			try cacheFolders(["O": rootID, "P": 2, "X": 3])
			let taskRecord = try admitMove(ofItemWithID: 4, to: rootID)
			_ = try admitMove(ofItemWithID: 3, to: 4)
			let deletionOfOuter = try delete(itemWithID: 2)
			if isOldParentDeleted {
				_ = try delete(itemWithID: 3)
			}

			let settledMove = try XCTUnwrap(manager.restoreItem(afterFailedMove: taskRecord).restoredMove)

			XCTAssert(settledMove.keptItems.cancelledDeletions.contains(deletionOfOuter))
			XCTAssertEqual([], try getIDsOfDeletedItems())
			XCTAssertEqual([rootID, 2, 3], try getParentIDs(ofItemsWithIDs: [2, 3, 4]))
		}
	}

	/// The move of P doesn't wait for the one of X, so P can be in F in the cloud although it goes back with X.
	func testFailedMoveCancelsTheDeletionOfAFolderThatItsOldParentWentInto() throws {
		for isItemDeleted in [false, true] {
			try setUpWithError()
			try cacheFolders(["P": rootID, "X": 2, "Q": rootID, "T": rootID, "F": 5])
			let taskRecord = try admitMove(ofItemWithID: 3, to: 4)
			_ = try admitMove(ofItemWithID: 2, to: 6)
			_ = try admitMove(ofItemWithID: 5, to: 3)
			let deletion = try delete(itemWithID: 6)
			if isItemDeleted {
				_ = try delete(itemWithID: 3)
			}

			let settledMove = try XCTUnwrap(manager.restoreItem(afterFailedMove: taskRecord).restoredMove)

			XCTAssertEqual(isItemDeleted ? [] : [deletion], settledMove.keptItems.cancelledDeletions)
			XCTAssertEqual(!isItemDeleted, settledMove.keptItems.ids.isSuperset(of: [2, 5, 6]), "A deletion of them can still wait for its admission")
			XCTAssertEqual(isItemDeleted ? [3, 6] : [], try getIDsOfDeletedItems())
			XCTAssertEqual(2, try itemMetadataManager.getCachedMetadata(for: 3)?.parentID)
		}
	}

	func testFolderThatGoesBackWithADeletedItemCancelsTheDeletionOfTheFolderThatItLeft() throws {
		try cacheFolders(["O": rootID, "P": 2, "X": 3])
		let taskRecord = try admitMove(ofItemWithID: 4, to: rootID)
		_ = try admitMove(ofItemWithID: 3, to: 4)
		let deletionOfOuter = try delete(itemWithID: 2)
		_ = try delete(itemWithID: 4)

		XCTAssertEqual([deletionOfOuter], try manager.restoreItem(afterFailedMove: taskRecord).restoredMove?.keptItems.cancelledDeletions)
		XCTAssertEqual([4], try getIDsOfDeletedItems())
	}

	/// An earlier version could record a wrong source, so the item that the next listing finds there can be another one.
	func testOnlyAPutBackToAnUnprovenSourceCancelsTheDeletionsInTheItem() throws {
		for (isNumbered, isUnsettled) in [(true, false), (true, true), (false, false)] {
			try setUpWithError()
			try cacheFolders(["A": rootID, "Child": 2])
			var taskRecord = try admitMove(ofItemWithID: 2, to: rootID)
			if !isNumbered {
				taskRecord.admissionOrder = nil
				try inMemoryDB.write { try taskRecord.update($0) }
			}
			let deletion = try delete(itemWithID: 3)

			let settledMove = try XCTUnwrap(manager.restoreItem(afterFailedMove: taskRecord, cancellingDeletions: isUnsettled).restoredMove)

			let isProven = isNumbered && !isUnsettled
			XCTAssertEqual(isProven ? [] : [deletion], settledMove.keptItems.cancelledDeletions)
			XCTAssertEqual(isProven ? [3] : [], try getIDsOfDeletedItems())
		}
	}

	/// The cloud still holds /A/Leaving/Child, although the rows say that the folder left.
	func testDeletionsInAFolderThatIsLeavingTheItemAreCancelledWithThoseBelowTheItem() throws {
		for isPutBack in [true, false] {
			try setUpWithError()
			try cacheFolders(["A": rootID, "Leaving": 2, "Child": 3, "Target": rootID])
			let taskRecord = try admitMove(ofItemWithID: 2, to: 5)
			_ = try admitMove(ofItemWithID: 3, to: rootID)
			let deletion = try delete(itemWithID: 4)

			let settledMove = try isPutBack ? manager.restoreItem(afterFailedMove: taskRecord, cancellingDeletions: true).restoredMove : manager.finishMove(taskRecord, cancellingDeletions: true)

			XCTAssertEqual([deletion], settledMove?.keptItems.cancelledDeletions)
		}
	}

	func testFinishMoveCancelsTheDeletionsOfTheItemAndBelowItOnlyOnRequest() throws {
		for cancelsDeletions in [false, true] {
			try setUpWithError()
			try cacheFolders(["A": rootID, "Child": 2, "Target": rootID])
			let taskRecord = try admitMove(ofItemWithID: 2, to: 4)
			let deletions = try [2, 3].map(delete(itemWithID:))
			_ = try delete(itemWithID: 4)

			let settledMove = try XCTUnwrap(manager.finishMove(taskRecord, cancellingDeletions: cancelsDeletions))

			XCTAssertEqual(cancelsDeletions ? deletions : [], settledMove.keptItems.cancelledDeletions)
			XCTAssertEqual(cancelsDeletions ? [4] : [2, 3, 4], try getIDsOfDeletedItems())
		}
	}

	func testRestoreItemAfterFailedMoveStopsAtParentCycle() throws {
		try cacheFolders(["X": rootID, "Y": 2, "A": 2])
		let taskRecord = try admitMove(ofItemWithID: 4, to: rootID)
		let firstMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: 2))
		firstMetadata.parentID = 3
		try inMemoryDB.update(firstMetadata)

		XCTAssertNotNil(try manager.restoreItem(afterFailedMove: taskRecord).moveLeftAtTarget)
		XCTAssertEqual([rootID], try getParentIDs(ofItemsWithIDs: [4]))
		XCTAssertNil(try manager.getTaskRecord(for: 4))
	}

	func testChangeTargetNameChangesRecordAndRow() throws {
		let itemMetadata = try cacheItem(id: 2, name: "A", parentID: rootID)
		let taskRecord = try moveLocally(itemMetadata, to: "B", in: targetFolderID)

		let renamedTaskRecord = try XCTUnwrap(manager.changeTargetName(of: taskRecord, to: "B (1)"))

		XCTAssertEqual(CloudPath("/Target/B (1)"), renamedTaskRecord.targetCloudPath)
		XCTAssertEqual(CloudPath("/A"), renamedTaskRecord.sourceCloudPath)
		XCTAssertEqual(renamedTaskRecord, try getTaskRecord(for: 2))
		XCTAssertEqual(ItemPlace(parentID: targetFolderID, name: "B (1)"), try itemMetadataManager.getCachedMetadata(for: 2)?.place)
		XCTAssertNil(try manager.changeTargetName(of: taskRecord, to: "C"), "Changed a record that was replaced")
		XCTAssertEqual("B (1)", try itemMetadataManager.getCachedMetadata(for: 2)?.name)
	}

	func testFolderWhoseCreationFailedStaysFailedAfterItsMove() throws {
		let folder = ItemMetadata(id: 2, name: "A", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(folder)

		let taskRecord = try admitMove(ofItemWithID: 2, to: rootID)

		XCTAssertEqual(.uploadError, try manager.finishMove(taskRecord)?.statusCode)
	}

	func testMoveRecordLeavesItsOldParentAndEveryFolderAboveIt() throws {
		try cacheFolders(["Outer": rootID, "Old": 2, "A": 3, "New": rootID])
		let taskRecord = try admitMove(ofItemWithID: 4, to: 5)
		XCTAssertEqual([true, true, false, false], try [2, 3, 4, 5].map(manager.hasMoveRecord(leavingFolderWithID:)))

		_ = try manager.finishMove(taskRecord)
		XCTAssertFalse(try manager.hasMoveRecord(leavingFolderWithID: 3))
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

	/// Takes each folder's name with the ID of its parent. The folders get the IDs from 2 on, in the passed order.
	private func cacheFolders(_ parentIDs: KeyValuePairs<String, Int64>) throws {
		for (name, parentID) in parentIDs {
			try itemMetadataManager.cacheMetadata(ItemMetadata(name: name, type: .folder, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		}
	}

	/// Keeps the item's name.
	private func admitMove(ofItemWithID id: Int64, to parentID: Int64) throws -> ReparentTaskRecord {
		let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
		let targetCloudPath = try itemMetadataManager.getCloudPath(for: parentID).appendingPathComponent(itemMetadata.name)
		return try manager.admitMove(itemMetadata, sourceCloudPath: itemMetadataManager.getCloudPath(for: id), targetCloudPath: targetCloudPath, newParentID: parentID, newName: itemMetadata.name).taskRecord
	}

	private func getParentIDs(ofItemsWithIDs ids: [Int64]) throws -> [Int64] {
		return try itemMetadataManager.getCachedMetadata(forIDs: ids).sorted { $0.id! < $1.id! }.map(\.parentID)
	}

	private func delete(itemWithID id: Int64) throws -> DeletionTaskRecord {
		let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
		let taskRecord = try DeletionTaskRecord(correspondingItem: id, cloudPath: itemMetadataManager.getCloudPath(for: id), parentID: itemMetadata.parentID, itemType: itemMetadata.type)
		try inMemoryDB.write { try taskRecord.insert($0) }
		return taskRecord
	}

	private func getIDsOfDeletedItems() throws -> [Int64] {
		return try inMemoryDB.read { try DeletionTaskRecord.fetchAll($0) }.map(\.correspondingItem).sorted()
	}

	/// Leaves the record without a number, like that of a move that an earlier version admitted.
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

private extension FailedMoveOutcome {
	var restoredMove: SettledMove? {
		guard case let .restored(settledMove) = self else {
			return nil
		}
		return settledMove
	}

	var moveLeftAtTarget: SettledMove? {
		guard case let .leftAtTarget(settledMove) = self else {
			return nil
		}
		return settledMove
	}
}
