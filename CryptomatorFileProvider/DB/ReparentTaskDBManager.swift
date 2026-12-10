//
//  ReparentTaskDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 22.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
import GRDB

protocol ReparentTaskManager: Sendable {
	/// Writes the record and moves the row to its target in one write, so that a failure leaves neither behind.
	func admitMove(_ itemMetadata: ItemMetadata, sourceCloudPath: CloudPath, targetCloudPath: CloudPath, newParentID: Int64, newName: String) throws -> ReparentTask
	func finishMove(_ taskRecord: ReparentTaskRecord) throws -> ItemMetadata?
	func restoreItem(afterRejectedMove taskRecord: ReparentTaskRecord) throws -> ItemMetadata?
	func getTaskRecordsForItemsWhichWere(in parentID: Int64) throws -> [ReparentTaskRecord]
	func getTaskRecordsForItemsWhichAreSoon(in parentID: Int64) throws -> [ReparentTaskRecord]
}

final class ReparentTaskDBManager: ReparentTaskManager {
	private let database: DatabaseWriter

	init(database: DatabaseWriter) throws {
		self.database = database
		_ = try database.write { db in
			// A move that a restart interrupted counts as finished, so that its row stops showing a stale "Waiting".
			for taskRecord in try ReparentTaskRecord.fetchAll(db) {
				if let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) {
					itemMetadata.statusCode = try Self.statusAfterMove(ofItemWithID: taskRecord.correspondingItem, db)
					try itemMetadata.update(db)
				}
			}
			try ReparentTaskRecord.deleteAll(db)
		}
	}

	func admitMove(_ itemMetadata: ItemMetadata, sourceCloudPath: CloudPath, targetCloudPath: CloudPath, newParentID: Int64, newName: String) throws -> ReparentTask {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		return try database.write { db in
			guard let currentMetadata = try ItemMetadata.fetchOne(db, key: id) else {
				throw DBManagerError.missingItemMetadata
			}
			let taskRecord = ReparentTaskRecord(correspondingItem: id, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: currentMetadata.parentID, newParentID: newParentID)
			try taskRecord.save(db)
			currentMetadata.name = newName
			currentMetadata.parentID = newParentID
			currentMetadata.statusCode = .isUploading
			try currentMetadata.update(db)
			return ReparentTask(taskRecord: taskRecord, itemMetadata: currentMetadata, cloudPath: sourceCloudPath)
		}
	}

	/**
	 Leaves the item at its target and releases the record, after the move succeeded or failed.

	 Writes only the target name and parent, the status and a cleared `isMaybeOutdated` onto the current row, so that edits made since survive. A row that a download wrote back with the source name and parent is put at the target again.

	 Returns `nil` and changes nothing when a later move of the item replaced the record or the item is gone.
	 */
	func finishMove(_ taskRecord: ReparentTaskRecord) throws -> ItemMetadata? {
		return try database.write { db in
			guard try ReparentTaskRecord.fetchOne(db, key: taskRecord.correspondingItem) == taskRecord, let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			itemMetadata.name = taskRecord.targetCloudPath.lastPathComponent
			itemMetadata.parentID = taskRecord.newParentID
			itemMetadata.isMaybeOutdated = false
			itemMetadata.statusCode = try Self.statusAfterMove(ofItemWithID: taskRecord.correspondingItem, db)
			try itemMetadata.update(db)
			try taskRecord.delete(db)
			return itemMetadata
		}
	}

	/// A move marks its item as uploading, so the status after it has to come from the file's own upload record: running, failed or none.
	private static func statusAfterMove(ofItemWithID itemID: Int64, _ db: Database) throws -> ItemStatus {
		guard let uploadTaskRecord = try UploadTaskRecord.fetchOne(db, key: itemID) else {
			return .isUploaded
		}
		return uploadTaskRecord.uploadErrorCode == nil ? .isUploading : .uploadError
	}

	/**
	 Puts the item back at its source after the cloud refused the move, so that the next listing of the target does not hand the item's row to the item that holds the target name.

	 Returns `nil` and changes nothing when a later move of the item replaced the record, when another row took the item's source name in the meantime, or when the source's parent now lies below the item, which would make the item its own ancestor.
	 */
	func restoreItem(afterRejectedMove taskRecord: ReparentTaskRecord) throws -> ItemMetadata? {
		return try database.write { db in
			guard try ReparentTaskRecord.fetchOne(db, key: taskRecord.correspondingItem) == taskRecord, let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			let sourceName = taskRecord.sourceCloudPath.lastPathComponent
			let sourceIsTaken = try ItemMetadata
				.filter(ItemMetadata.Columns.parentID == taskRecord.oldParentID && ItemMetadata.Columns.name == sourceName && ItemMetadata.Columns.id != taskRecord.correspondingItem)
				.fetchCount(db) > 0
			guard !sourceIsTaken, try !Self.parentChain(startingAt: taskRecord.oldParentID, reaches: taskRecord.correspondingItem, db) else {
				return nil
			}
			itemMetadata.name = sourceName
			itemMetadata.parentID = taskRecord.oldParentID
			itemMetadata.statusCode = try Self.statusAfterMove(ofItemWithID: taskRecord.correspondingItem, db)
			try itemMetadata.update(db)
			try taskRecord.delete(db)
			return itemMetadata
		}
	}

	/// A cycle in the chain counts as reaching the item.
	private static func parentChain(startingAt startID: Int64, reaches itemID: Int64, _ db: Database) throws -> Bool {
		var visitedIDs = Set<Int64>()
		var currentID = startID
		while true {
			guard currentID != itemID, visitedIDs.insert(currentID).inserted else {
				return true
			}
			guard let itemMetadata = try ItemMetadata.fetchOne(db, key: currentID), itemMetadata.parentID != currentID else {
				return false
			}
			currentID = itemMetadata.parentID
		}
	}

	func getTaskRecordsForItemsWhichWere(in parentID: Int64) throws -> [ReparentTaskRecord] {
		return try database.read { db in
			return try ReparentTaskRecord
				.filter(ReparentTaskRecord.Columns.oldParentID == parentID)
				.fetchAll(db)
		}
	}

	func getTaskRecordsForItemsWhichAreSoon(in parentID: Int64) throws -> [ReparentTaskRecord] {
		return try database.read { db in
			return try ReparentTaskRecord
				.filter(ReparentTaskRecord.Columns.newParentID == parentID)
				.fetchAll(db)
		}
	}
}
