//
//  DeletionTaskDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 12.09.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import GRDB

protocol DeletionTaskManager: Sendable {
	func createTask(for item: ItemMetadata, cloudPath: CloudPath) throws -> DeletionTask
	func getAllTaskRecords() throws -> [DeletionTaskRecord]
	func removeTaskRecord(_ task: DeletionTaskRecord) throws
	/// Returns `nil` when the record is gone or was replaced.
	func getConfirmationTask(for taskRecord: DeletionTaskRecord) throws -> DeletionTask?
	/// Whether a deletion is pending on the item or on one of its ancestors up to `ItemMetadata.maxSubtreeDepth` levels above it. A missing row has none.
	func hasPendingDeletion(onItemOrAncestorOf id: Int64) throws -> Bool
	/// Returns the folder's children that have a pending deletion on them or at any depth below them, because removing such a child's row cascades through its whole subtree.
	func getIDsOfChildrenHoldingAPendingDeletion(inFolder parentID: Int64) throws -> Set<Int64>
	/**
	 Removes the item, everything below it, their cached files and their task records, after the cloud no longer holds the item.

	 Returns the ids of the removed rows, or `nil` and changes nothing when the record is gone or was replaced.
	 */
	func finishDeletion(_ taskRecord: DeletionTaskRecord) throws -> [Int64]?
}

final class DeletionTaskDBManager: DeletionTaskManager {
	private let database: DatabaseWriter
	private let fileManagerHelper: CachedFileManagerHelper

	init(database: DatabaseWriter, fileManagerHelper: CachedFileManagerHelper) {
		self.database = database
		self.fileManagerHelper = fileManagerHelper
	}

	func createTask(for item: ItemMetadata, cloudPath: CloudPath) throws -> DeletionTask {
		guard let id = item.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		return try database.write { db in
			guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
				throw DBManagerError.missingItemMetadata
			}
			let taskRecord = DeletionTaskRecord(correspondingItem: id, cloudPath: cloudPath, parentID: itemMetadata.parentID, itemType: itemMetadata.type)
			try taskRecord.save(db)
			return DeletionTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath)
		}
	}

	func getAllTaskRecords() throws -> [DeletionTaskRecord] {
		try database.read { db in
			try DeletionTaskRecord.fetchAll(db)
		}
	}

	func removeTaskRecord(_ task: DeletionTaskRecord) throws {
		_ = try database.write { db in
			try task.delete(db)
		}
	}

	func getConfirmationTask(for taskRecord: DeletionTaskRecord) throws -> DeletionTask? {
		try database.read { db in
			guard try DeletionTaskRecord.fetchOne(db, key: taskRecord.correspondingItem) == taskRecord else {
				return nil
			}
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				throw DBManagerError.missingItemMetadata
			}
			return DeletionTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: taskRecord.cloudPath, confirmsAbsenceOnly: true)
		}
	}

	func hasPendingDeletion(onItemOrAncestorOf id: Int64) throws -> Bool {
		try database.read { db in
			try Self.hasPendingDeletion(onItemOrAncestorOf: id, in: db)
		}
	}

	static func hasPendingDeletion(onItemOrAncestorOf id: Int64, in db: Database) throws -> Bool {
		guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM deletionTasks)") == true else {
			return false
		}
		return try Bool.fetchOne(db, sql: """
		WITH RECURSIVE ancestors(id, parentID, depth) AS (
			SELECT id, parentID, 0 FROM itemMetadata WHERE id = ?
			UNION ALL
			SELECT m.id, m.parentID, a.depth + 1
			FROM itemMetadata m
			JOIN ancestors a ON m.id = a.parentID
			WHERE a.id != a.parentID AND a.depth < \(ItemMetadata.maxSubtreeDepth)
		)
		SELECT EXISTS (SELECT 1 FROM deletionTasks WHERE correspondingItem IN (SELECT id FROM ancestors))
		""", arguments: [id]) ?? false
	}

	func getIDsOfChildrenHoldingAPendingDeletion(inFolder parentID: Int64) throws -> Set<Int64> {
		try database.read { db in
			// Walks up from each record rather than down from each child, so one query covers the whole folder.
			try Set(Int64.fetchAll(db, sql: """
			WITH RECURSIVE ancestors(id, parentID) AS (
				SELECT m.id, m.parentID FROM deletionTasks d JOIN itemMetadata m ON m.id = d.correspondingItem
				UNION
				SELECT m.id, m.parentID FROM itemMetadata m JOIN ancestors a ON m.id = a.parentID WHERE a.id != a.parentID
			)
			SELECT id FROM ancestors WHERE parentID = ? AND id != parentID
			""", arguments: [parentID]))
		}
	}

	/**
	 The cached files go first, because `cachedFiles` has no cascade and refuses the removal of a row it references. The item's row goes next, and its `parentID` cascade takes every descendant with its task records.

	 The files are moved aside inside the write and removed only after it committed, so a failure on either side leaves rows and files matching each other. They are staged mutable, so that the startup purge can remove what a crash leaves behind.
	 */
	func finishDeletion(_ taskRecord: DeletionTaskRecord) throws -> [Int64]? {
		var stagingFolder: URL?
		var stagedFiles = [StagedFile]()
		do {
			let removedIDs = try database.write { db -> [Int64]? in
				guard try DeletionTaskRecord.fetchOne(db, key: taskRecord.correspondingItem) == taskRecord else {
					return nil
				}
				// Unbounded and deduplicated by `UNION`, like the `parentID` cascade it has to match.
				let withSubtree = """
				WITH RECURSIVE subtree(id) AS (
					SELECT ?
					UNION
					SELECT m.id FROM itemMetadata m JOIN subtree s ON m.parentID = s.id WHERE m.id != m.parentID
				)
				"""
				let subtreeIDs = try Int64.fetchAll(db, sql: """
				\(withSubtree)
				SELECT id FROM subtree
				""", arguments: [taskRecord.correspondingItem])
				// A subquery rather than the fetched ids, because a subtree can exceed SQLite's limit on bound parameters.
				let cachedFiles = try LocalCachedFileInfo.fetchAll(db, sql: """
				\(withSubtree)
				SELECT * FROM cachedFiles WHERE correspondingItem IN (SELECT id FROM subtree)
				""", arguments: [taskRecord.correspondingItem])
				for cachedFile in cachedFiles {
					let folder = try stagingFolder ?? AppTemporaryDirectory.makeScratchFolder()
					stagingFolder = folder
					let stagedURL = folder.appendingPathComponent(String(cachedFile.correspondingItem))
					do {
						let wasImmutable = try fileManagerHelper.moveItem(at: cachedFile.localURL, to: stagedURL)
						stagedFiles.append(StagedFile(originalURL: cachedFile.localURL, stagedURL: stagedURL, wasImmutable: wasImmutable))
					} catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
						// Already gone, so only its row is left to remove.
					}
					try cachedFile.delete(db)
				}
				try ItemMetadata.deleteOne(db, key: taskRecord.correspondingItem)
				return subtreeIDs
			}
			removeStagingFolder(stagingFolder)
			return removedIDs
		} catch {
			restoreStagedFiles(stagedFiles, in: stagingFolder)
			throw error
		}
	}

	private struct StagedFile {
		let originalURL: URL
		let stagedURL: URL
		let wasImmutable: Bool
	}

	/// A plain removal suffices, because staging left every file mutable.
	private func removeStagingFolder(_ stagingFolder: URL?) {
		guard let stagingFolder = stagingFolder else {
			return
		}
		do {
			try FileManager.default.removeItem(at: stagingFolder)
		} catch let error as NSError {
			// Domain and code only, because a `FileManager` error names the path it failed on. The startup purge reclaims the folder.
			DDLogError("Removing the cached files of a finished deletion failed with \(error.domain) \(error.code)")
		}
	}

	/// Keeps the staging folder when a file cannot go back, because it then holds the only copy.
	private func restoreStagedFiles(_ stagedFiles: [StagedFile], in stagingFolder: URL?) {
		guard let stagingFolder = stagingFolder else {
			return
		}
		var allRestored = true
		for stagedFile in stagedFiles.reversed() {
			do {
				_ = try fileManagerHelper.moveItem(at: stagedFile.stagedURL, to: stagedFile.originalURL)
			} catch let error as NSError {
				allRestored = false
				DDLogError("Putting back a cached file after a failed deletion cleanup failed with \(error.domain) \(error.code)")
				continue
			}
			if stagedFile.wasImmutable {
				do {
					try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stagedFile.originalURL.path)
				} catch let error as NSError {
					DDLogError("Making a put-back cached file immutable again failed with \(error.domain) \(error.code)")
				}
			}
		}
		if allRestored {
			try? FileManager.default.removeItem(at: stagingFolder)
		}
	}
}
