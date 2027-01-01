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
	/// Writes the record and moves the row to its target in one write, so that a failure leaves neither behind. Numbers the record after all others. Clears the row's `isMaybeOutdated`, so that a running listing neither removes the row nor gives it to another item.
	func admitMove(_ itemMetadata: ItemMetadata, sourceCloudPath: CloudPath, targetCloudPath: CloudPath, newParentID: Int64, newName: String) throws -> ReparentTask
	func getTaskRecord(for id: Int64) throws -> ReparentTaskRecord?
	/// Returns every record in the order in which the moves have to be settled. Those without a number were admitted by an earlier version, so they come first.
	func getInterruptedMoves() throws -> [ReparentTaskRecord]
	/// Gives the item another name at the target of its move, on the record and the row. Returns the record as it is now, or `nil` and changes nothing when the record is gone or was replaced.
	func changeTargetName(of taskRecord: ReparentTaskRecord, to name: String) throws -> ReparentTaskRecord?
	/// - Parameter cancellingDeletions: Whether the pending deletions of the item and of everything below it are cancelled, because nothing proves that the item at the target is the moved one.
	func finishMove(_ taskRecord: ReparentTaskRecord, cancellingDeletions: Bool) throws -> SettledMove?
	/// - Parameter cancellingDeletions: Whether the pending deletions of the item and of everything below it are cancelled, because nothing proves that the item at the source is the moved one. That always happens for a move that an earlier version admitted, and if the item can't go back.
	func restoreItem(afterFailedMove taskRecord: ReparentTaskRecord, cancellingDeletions: Bool) throws -> FailedMoveOutcome
	/// For an item that was to leave the folder for another one, although the cloud can still hold it there. Cancels the pending deletions of the folder and of every folder above it. Does nothing if both folders are the same, because a renamed item goes with its folder.
	func cancelDeletions(ofFolderWithID folderID: Int64, leftFor targetFolderID: Int64) throws -> KeptItems
	/// Whether a pending move starts in the folder or below it.
	func hasMoveRecord(leavingFolderWithID id: Int64) throws -> Bool
	func getTaskRecordsForItemsWhichWere(in parentID: Int64) throws -> [ReparentTaskRecord]
	func getTaskRecordsForItemsWhichAreSoon(in parentID: Int64) throws -> [ReparentTaskRecord]
}

struct SettledMove {
	let itemMetadata: ItemMetadata
	let keptItems: KeptItems
}

/// The items whose pending deletion must not run, because a move ended in a certain way or was refused.
struct KeptItems {
	/// Also those without a recorded deletion, see `WaitingDeletions`.
	var ids = Set<Int64>()
	/// Their records are already removed from the database.
	var cancelledDeletions = [DeletionTaskRecord]()

	static func += (lhs: inout KeptItems, rhs: KeptItems) {
		lhs.ids.formUnion(rhs.ids)
		lhs.cancelledDeletions += rhs.cancelledDeletions
	}
}

enum FailedMoveOutcome {
	case restored(SettledMove)
	/// The item has no place to go back to, so its record was released at the target.
	case leftAtTarget(SettledMove)
	/// The item is gone, or the record is gone or was replaced, and nothing changed.
	case noRecord
}

final class ReparentTaskDBManager: ReparentTaskManager {
	private let database: DatabaseWriter

	init(database: DatabaseWriter) {
		self.database = database
	}

	func admitMove(_ itemMetadata: ItemMetadata, sourceCloudPath: CloudPath, targetCloudPath: CloudPath, newParentID: Int64, newName: String) throws -> ReparentTask {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		return try database.write { db in
			guard let currentMetadata = try ItemMetadata.fetchOne(db, key: id) else {
				throw DBManagerError.missingItemMetadata
			}
			let highestAdmissionOrder = try ReparentTaskRecord.select(max(ReparentTaskRecord.Columns.admissionOrder), as: Int64.self).fetchOne(db) ?? 0
			let taskRecord = ReparentTaskRecord(correspondingItem: id, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: currentMetadata.parentID, newParentID: newParentID, admissionOrder: highestAdmissionOrder + 1)
			try taskRecord.save(db)
			currentMetadata.name = newName
			currentMetadata.parentID = newParentID
			currentMetadata.isMaybeOutdated = false
			currentMetadata.statusCode = .isUploading
			try currentMetadata.update(db)
			return ReparentTask(taskRecord: taskRecord, itemMetadata: currentMetadata, cloudPath: sourceCloudPath)
		}
	}

	func getTaskRecord(for id: Int64) throws -> ReparentTaskRecord? {
		return try database.read { db in
			return try ReparentTaskRecord.fetchOne(db, key: id)
		}
	}

	func getInterruptedMoves() throws -> [ReparentTaskRecord] {
		return try database.read { db in
			// SQLite sorts NULL before every number.
			return try ReparentTaskRecord
				.order(ReparentTaskRecord.Columns.admissionOrder, ReparentTaskRecord.Columns.correspondingItem)
				.fetchAll(db)
		}
	}

	func changeTargetName(of taskRecord: ReparentTaskRecord, to name: String) throws -> ReparentTaskRecord? {
		return try database.write { db in
			guard let itemMetadata = try Self.getItemMetadata(ofCurrent: taskRecord, db) else {
				return nil
			}
			var renamedTaskRecord = taskRecord
			renamedTaskRecord.setTargetName(to: name)
			try renamedTaskRecord.update(db)
			itemMetadata.name = name
			try itemMetadata.update(db)
			return renamedTaskRecord
		}
	}

	/**
	 Leaves the item at its target and releases the record, after the move succeeded or had nothing to do in the cloud.

	 Writes only the target name and parent, the status and a cleared `isMaybeOutdated` onto the current row, so that edits made since survive.

	 Returns `nil` and changes nothing when the record is gone or was replaced, or the item is gone.
	 */
	func finishMove(_ taskRecord: ReparentTaskRecord, cancellingDeletions: Bool) throws -> SettledMove? {
		return try database.write { db in
			guard let itemMetadata = try Self.getItemMetadata(ofCurrent: taskRecord, db) else {
				return nil
			}
			return try Self.release(taskRecord, of: itemMetadata, cancellingDeletions: cancellingDeletions, db)
		}
	}

	private static func release(_ taskRecord: ReparentTaskRecord, of itemMetadata: ItemMetadata, cancellingDeletions: Bool, _ db: Database) throws -> SettledMove {
		let keptItems = try cancellingDeletions ? cancelDeletions(onItemAndDescendantsOf: taskRecord.correspondingItem, db) : KeptItems()
		try end(taskRecord, leaving: itemMetadata, at: taskRecord.targetPlace, db)
		return SettledMove(itemMetadata: itemMetadata, keptItems: keptItems)
	}

	/// Returns `nil` when the record was replaced or is gone. A missing item row takes its record along.
	private static func getItemMetadata(ofCurrent taskRecord: ReparentTaskRecord, _ db: Database) throws -> ItemMetadata? {
		guard try ReparentTaskRecord.fetchOne(db, key: taskRecord.correspondingItem) == taskRecord else {
			return nil
		}
		return try taskRecord.itemMetadata.fetchOne(db)
	}

	private static func end(_ taskRecord: ReparentTaskRecord, leaving itemMetadata: ItemMetadata, at place: ItemPlace, _ db: Database) throws {
		itemMetadata.name = place.name
		itemMetadata.parentID = place.parentID
		itemMetadata.isMaybeOutdated = false
		itemMetadata.statusCode = try statusAfterMove(of: itemMetadata, db)
		try itemMetadata.update(db)
		try taskRecord.delete(db)
	}

	/// A move marks its item as uploading, so the status after it has to come from the file's own upload record: running, failed or none. A folder can still have the record of a file that an earlier version made it out of, but nothing uploads that one. A folder that is a placeholder after its move is one whose creation failed.
	private static func statusAfterMove(of itemMetadata: ItemMetadata, _ db: Database) throws -> ItemStatus {
		guard itemMetadata.type == .file else {
			return itemMetadata.isPlaceholderItem ? .uploadError : .isUploaded
		}
		return try UploadTaskRecord.fetchOne(db, key: itemMetadata.id)?.itemStatus ?? .isUploaded
	}

	/**
	 Puts the item back at its source after its move failed, so that the next listing of the target does not hand the item's row to the item that holds the target name.

	 Another row can have taken the item's source name in the meantime. It waits for this move and resolves its own collision.

	 The source's parent can lie below the item now, which would make the item its own ancestor. Pending moves on that way then go back as well, until the item's parents lead up to the root again.

	 The cloud can still hold each of these items in the folder that it returns to. The pending deletions of that folder and of those above it are therefore cancelled, unless the item was itself being deleted or only renamed. That also applies if the rows show the target in a folder that is being deleted, because another move can be waiting to take the item or its target folder out of it.

	 A move that goes back with this one doesn't have to wait for it, so it can have reached the cloud already. The folders that lay both above and below the item then still hold it there, so their pending deletions are cancelled too.
	 */
	func restoreItem(afterFailedMove taskRecord: ReparentTaskRecord, cancellingDeletions: Bool) throws -> FailedMoveOutcome {
		return try database.write { db in
			guard let itemMetadata = try Self.getItemMetadata(ofCurrent: taskRecord, db) else {
				return .noRecord
			}
			guard let (returningMoves, cycleIDs) = try Self.getMovesToUndo(with: taskRecord, db) else {
				return try .leftAtTarget(Self.release(taskRecord, of: itemMetadata, cancellingDeletions: true, db))
			}
			// Read before the cancellations below, which can remove the item's own deletion.
			let movesOfKeptItems = try returningMoves.filter { try !DeletionTaskRecord.exists(db, key: $0.correspondingItem) }
			var keptItems = KeptItems()
			for move in returningMoves where move.admissionOrder == nil || cancellingDeletions && move == taskRecord {
				keptItems += try Self.cancelDeletions(onItemAndDescendantsOf: move.correspondingItem, db)
			}
			for move in returningMoves {
				let returningMetadata = try move == taskRecord ? itemMetadata : move.itemMetadata.fetchOne(db)
				try returningMetadata.map { try Self.end(move, leaving: $0, at: move.sourcePlace, db) }
			}
			for move in movesOfKeptItems where move.oldParentID != move.newParentID {
				keptItems += try Self.cancelDeletions(onItemAndAncestorsOf: move.oldParentID, db)
			}
			if movesOfKeptItems.contains(taskRecord) {
				keptItems += try Self.cancelDeletions(onItemsWithIDs: cycleIDs, db)
			}
			return .restored(SettledMove(itemMetadata: itemMetadata, keptItems: keptItems))
		}
	}

	/// Returns the failed move and those that have to go back with it, and the items on the cycles that they ended, the failed one included. Returns `nil` if its item can't go back.
	private static func getMovesToUndo(with failedMove: ReparentTaskRecord, _ db: Database) throws -> (moves: [ReparentTaskRecord], cycleIDs: Set<Int64>)? {
		guard try ItemMetadata.exists(db, key: failedMove.oldParentID) else {
			return nil
		}
		var moves = [failedMove]
		var cycleIDs = Set<Int64>()
		while let cycle = try getCycle(above: failedMove.correspondingItem, undoing: moves, db) {
			guard let nextMove = try getMoveToUndo(amongItemsWithIDs: cycle, besides: moves, db) else {
				return nil
			}
			moves.append(nextMove)
			cycleIDs.formUnion(cycle)
		}
		return (moves, cycleIDs)
	}

	/// Returns the pending move of the first item that left another folder which still has a row. Undoing a rename wouldn't end the cycle.
	private static func getMoveToUndo(amongItemsWithIDs itemIDs: [Int64], besides moves: [ReparentTaskRecord], _ db: Database) throws -> ReparentTaskRecord? {
		for itemID in itemIDs where !moves.contains(where: { $0.correspondingItem == itemID }) {
			if let move = try ReparentTaskRecord.fetchOne(db, key: itemID), move.oldParentID != move.newParentID, try ItemMetadata.exists(db, key: move.oldParentID) {
				return move
			}
		}
		return nil
	}

	/// Follows the parents up from the item as they are once the moves are undone. Returns the items on the way, or `nil` if it ends at the top.
	private static func getCycle(above itemID: Int64, undoing moves: [ReparentTaskRecord], _ db: Database) throws -> [Int64]? {
		let oldParentIDs = Dictionary(uniqueKeysWithValues: moves.map { ($0.correspondingItem, $0.oldParentID) })
		var visitedIDs = [Int64]()
		var currentID = itemID
		while !visitedIDs.contains(currentID) {
			guard let itemMetadata = try ItemMetadata.fetchOne(db, key: currentID) else {
				return nil
			}
			let parentID = oldParentIDs[currentID] ?? itemMetadata.parentID
			guard parentID != currentID else {
				return nil
			}
			visitedIDs.append(currentID)
			currentID = parentID
		}
		return visitedIDs
	}

	func cancelDeletions(ofFolderWithID folderID: Int64, leftFor targetFolderID: Int64) throws -> KeptItems {
		guard folderID != targetFolderID else {
			return KeptItems()
		}
		return try database.write { db in
			return try Self.cancelDeletions(onItemAndAncestorsOf: folderID, db)
		}
	}

	private static func cancelDeletions(onItemAndAncestorsOf id: Int64, _ db: Database) throws -> KeptItems {
		return try cancelDeletions(onItemsIn: "\(ItemMetadata.withAncestors) SELECT id FROM ancestors", arguments: [id], db)
	}

	/// Includes the items that a pending move takes out of the subtree, because the cloud still holds them there.
	private static func cancelDeletions(onItemAndDescendantsOf id: Int64, _ db: Database) throws -> KeptItems {
		return try cancelDeletions(onItemsIn: """
		WITH RECURSIVE subtree(id) AS (
			SELECT ?
			UNION
			SELECT m.id FROM itemMetadata m JOIN subtree s ON m.parentID = s.id
			UNION
			SELECT r.correspondingItem FROM reparentTasks r JOIN subtree s ON r.oldParentID = s.id
		)
		SELECT id FROM subtree
		""", arguments: [id], db)
	}

	private static func cancelDeletions(onItemsIn query: String, arguments: StatementArguments, _ db: Database) throws -> KeptItems {
		return try cancelDeletions(onItemsWithIDs: Int64.fetchSet(db, sql: query, arguments: arguments), db)
	}

	private static func cancelDeletions(onItemsWithIDs ids: Set<Int64>, _ db: Database) throws -> KeptItems {
		// Matched in memory, because a subtree can hold more items than SQLite binds parameters in one statement.
		let taskRecords = try DeletionTaskRecord.fetchAll(db).filter { ids.contains($0.correspondingItem) }
		for taskRecord in taskRecords {
			try taskRecord.delete(db)
		}
		return KeptItems(ids: ids, cancelledDeletions: taskRecords)
	}

	func hasMoveRecord(leavingFolderWithID id: Int64) throws -> Bool {
		return try database.read { db in
			return try Bool.fetchOne(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT EXISTS (SELECT 1 FROM reparentTasks WHERE oldParentID IN (SELECT id FROM subtree))
			""", arguments: [id]) ?? false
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
