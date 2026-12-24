//
//  UploadTaskDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 06.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import Foundation
import GRDB

/// An upload task record and its item's row, as one write left them.
struct RegisteredUpload {
	let taskRecord: UploadTaskRecord
	let itemMetadata: ItemMetadata
}

/// Each record belongs to one attempt to upload the item. A save starts a new attempt, so that an upload which still runs for an earlier one can tell that the item's record and cached file are no longer its own.
protocol UploadTaskManager: Sendable {
	/// Records a save as a new attempt, in place of the item's earlier one. When it is refused, the earlier attempt keeps its record and the item its status.
	func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> RegisteredUpload
	/**
	 Starts a new attempt to upload the cached file, for a retry or for a save that was never registered. Which file that is comes from the database, because a save can register another one after the caller looked.

	 Returns `nil` and changes nothing when nothing is left to upload. That is the case when the item or its cached file's entry is gone. It is also the case when the item has neither a record nor an unregistered save, and was uploaded in the meantime or only waits for its move.
	 */
	func restartUpload(forItemWithID id: Int64) throws -> RegisteredUpload?
	/// Like `restartUpload(forItemWithID:)`, but returns `nil` as well when the record is gone or belongs to another attempt.
	func restartUpload(of taskRecord: UploadTaskRecord) throws -> RegisteredUpload?
	/**
	 Hands an upload the attempt that is current when it starts, without the error an earlier upload recorded on it.

	 Returns `nil` and changes nothing in maintenance mode, when the item is gone, or when it has no record. A record ends only once its save was uploaded or that save's bytes are gone, so nothing registered is left to send.
	 */
	func claimUpload(forItemWithID id: Int64) throws -> RegisteredUpload?
	/**
	 Stores what the cloud reports about the uploaded file and releases the attempt.

	 When the sizes differ, the cloud's metadata may describe another version, so the cached file stays but counts as outdated. When another attempt replaced the record, that record, the cached file and the status it implies stay. That attempt's edit then counts as based on the uploaded version, or on an unknown one if the sizes differ.

	 Returns `nil` when the item is gone.
	 */
	func finishUpload(of taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata, uploadedSize: Int?) throws -> ItemMetadata?
	/**
	 Records the failure unless another attempt replaced the record or the record is gone.

	 - Parameter cloudItemMetadata: The metadata of the uploaded file when only the bookkeeping failed. It is stored in any case, because the next upload has to be allowed to replace that file.
	 - Returns: The item's current row, or `nil` when the item is gone.
	 */
	func recordFailure(of taskRecord: UploadTaskRecord, error: NSError, cloudItemMetadata: CloudItemMetadata?) throws -> ItemMetadata?
	/// Records a failure that belongs to no attempt, such as a save that could not be registered. It counts as a new attempt, so that the success of a running upload does not erase it. Returns `nil` when the item is gone.
	func recordFailure(forItemWithID id: Int64, error: NSError) throws -> ItemMetadata?
	func getTaskRecord(for id: Int64) throws -> UploadTaskRecord?
	func getCorrespondingTaskRecords(ids: [Int64]) throws -> [UploadTaskRecord?]
	func removeTaskRecord(for id: Int64) throws
	func getTask(for uploadTask: UploadTaskRecord, onURLSessionTaskCreation: URLSessionUploadTaskCreationHook?) throws -> UploadTask
	func getActiveUploadTaskRecords() throws -> [UploadTaskRecord]
	func getRetryableUploadTaskRecords() throws -> [UploadTaskRecord]
	/// Leaves out placeholders without a record, whose import was interrupted.
	func getIDsOfItemsWithUnreportedEdits() throws -> [Int64]
}

extension UploadTaskManager {
	func getTaskRecord(for itemMetadata: ItemMetadata) throws -> UploadTaskRecord? {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		return try getTaskRecord(for: id)
	}

	func getTaskRecords(for itemMetadata: [ItemMetadata]) throws -> [UploadTaskRecord?] {
		let ids: [Int64] = try itemMetadata.map {
			guard let id = $0.id else {
				throw DBManagerError.nonSavedItemMetadata
			}
			return id
		}
		return try getCorrespondingTaskRecords(ids: ids)
	}

	func removeTaskRecord(for itemMetadata: ItemMetadata) throws {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		try removeTaskRecord(for: id)
	}
}

final class UploadTaskDBManager: UploadTaskManager {
	private let database: DatabaseWriter
	private let itemMetadataManager: ItemMetadataManager

	init(database: DatabaseWriter, itemMetadataManager: ItemMetadataManager) {
		self.database = database
		self.itemMetadataManager = itemMetadataManager
	}

	func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> RegisteredUpload {
		return try database.write { db in
			try Self.registerUpload(forItemWithID: id, localURL: localURL, lastModifiedDate: lastModifiedDate, in: db)
		}
	}

	static func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?, comparesWithCloud: Bool = false, in db: Database) throws -> RegisteredUpload {
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
			throw DBManagerError.missingItemMetadata
		}
		// First, because the cached file's entry still holds the date of the cloud version that the edit is based on.
		let upload = try startAttempt(UUID(), for: itemMetadata, comparesWithCloud: comparesWithCloud, db)
		try CachedFileDBManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate, in: db)
		return upload
	}

	func restartUpload(forItemWithID id: Int64) throws -> RegisteredUpload? {
		return try database.write { db in
			try restartUpload(forItemWithID: id, db)
		}
	}

	func restartUpload(of taskRecord: UploadTaskRecord) throws -> RegisteredUpload? {
		return try database.write { db in
			guard let currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem), currentTaskRecord.isSameAttempt(as: taskRecord) else {
				return nil
			}
			return try restartUpload(forItemWithID: taskRecord.correspondingItem, db)
		}
	}

	private func restartUpload(forItemWithID id: Int64, _ db: Database) throws -> RegisteredUpload? {
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id), var cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id) else {
			return nil
		}
		let editDate = try cachedFile.unreportedEditDate(ofFileAt: cachedFile.localURL)
		if editDate == nil, try !UploadTaskRecord.exists(db, key: id) {
			// Without a record or an edit, only the status shows that something is left to upload, except while a move is pending, which marks its item as uploading as well.
			guard itemMetadata.statusCode != .isUploaded, try !ReparentTaskRecord.exists(db, key: id) else {
				return nil
			}
		}
		let upload = try Self.startAttempt(UUID(), for: itemMetadata, comparesWithCloud: true, db)
		// The upload also sends a save that was never registered, so that save must no longer count as unreported.
		if let editDate = editDate {
			cachedFile.localLastModifiedDate = editDate
			try cachedFile.update(db)
		}
		return upload
	}

	/**
	 Inserts the record rather than updating an existing one, because the maintenance mode refuses only an insert.

	 The new attempt takes over what the earlier one's edit is based on. It also compares with the cloud if the earlier one had to or failed, because the cloud can have changed since.
	 */
	private static func startAttempt(_ attemptID: UUID?, for itemMetadata: ItemMetadata, comparesWithCloud: Bool = false, _ db: Database) throws -> RegisteredUpload {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		let taskRecord: UploadTaskRecord
		let previousTaskRecord = try UploadTaskRecord.fetchOne(db, key: id)
		if let previousTaskRecord = previousTaskRecord {
			let comparesWithCloud = comparesWithCloud || previousTaskRecord.comparesWithCloud || previousTaskRecord.uploadErrorCode != nil
			taskRecord = UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: attemptID, comparesWithCloud: comparesWithCloud, baseCloudDate: previousTaskRecord.baseCloudDate)
			try previousTaskRecord.delete(db)
		} else {
			taskRecord = try UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: attemptID, comparesWithCloud: comparesWithCloud, baseCloudDate: cachedCloudDate(forItemWithID: id, db))
		}
		try taskRecord.insert(db)
		itemMetadata.statusCode = .isUploading
		try itemMetadata.update(db)
		return RegisteredUpload(taskRecord: taskRecord, itemMetadata: itemMetadata)
	}

	private static func cachedCloudDate(forItemWithID id: Int64, _ db: Database) throws -> Date? {
		return try LocalCachedFileInfo.fetchOne(db, key: id)?.lastModifiedDate
	}

	func claimUpload(forItemWithID id: Int64) throws -> RegisteredUpload? {
		do {
			return try database.write { db in
				guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id), let currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: id) else {
					return nil
				}
				if currentTaskRecord.uploadErrorCode == nil {
					return RegisteredUpload(taskRecord: currentTaskRecord, itemMetadata: itemMetadata)
				}
				return try Self.startAttempt(currentTaskRecord.attemptID, for: itemMetadata, db)
			}
		} catch let error as DatabaseError where error.message == "Maintenance Mode" {
			return nil
		}
	}

	func finishUpload(of taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata, uploadedSize: Int?) throws -> ItemMetadata? {
		return try database.write { db in
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			itemMetadata.setCloudColumns(from: cloudItemMetadata)
			let uploadedCloudDate = uploadedSize == cloudItemMetadata.size ? cloudItemMetadata.lastModifiedDate : nil
			if var currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem), !currentTaskRecord.isSameAttempt(as: taskRecord) {
				currentTaskRecord.baseCloudDate = uploadedCloudDate
				try currentTaskRecord.update(db)
				itemMetadata.statusCode = currentTaskRecord.itemStatus
			} else {
				itemMetadata.statusCode = .isUploaded
				try UploadTaskRecord.deleteOne(db, key: taskRecord.correspondingItem)
				if var cachedFile = try LocalCachedFileInfo.fetchOne(db, key: taskRecord.correspondingItem) {
					// Leaves `localLastModifiedDate` alone, because moving it forward would hide a save that was not reported yet.
					cachedFile.lastModifiedDate = uploadedCloudDate
					try cachedFile.update(db)
				}
			}
			try itemMetadata.update(db)
			return itemMetadata
		}
	}

	func recordFailure(of taskRecord: UploadTaskRecord, error: NSError, cloudItemMetadata: CloudItemMetadata?) throws -> ItemMetadata? {
		return try database.write { db in
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			if let cloudItemMetadata = cloudItemMetadata {
				itemMetadata.setCloudColumns(from: cloudItemMetadata)
			}
			if var currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem), currentTaskRecord.isSameAttempt(as: taskRecord) {
				currentTaskRecord.setError(error)
				try currentTaskRecord.update(db)
				itemMetadata.statusCode = .uploadError
			}
			try itemMetadata.update(db)
			return itemMetadata
		}
	}

	func recordFailure(forItemWithID id: Int64, error: NSError) throws -> ItemMetadata? {
		return try database.write { db in
			guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
				return nil
			}
			var taskRecord = try UploadTaskRecord.fetchOne(db, key: id) ?? UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), baseCloudDate: Self.cachedCloudDate(forItemWithID: id, db))
			taskRecord.attemptID = UUID()
			taskRecord.setError(error)
			// Updates an existing record, which works in maintenance mode as well.
			try taskRecord.save(db)
			itemMetadata.statusCode = .uploadError
			try itemMetadata.update(db)
			return itemMetadata
		}
	}

	func getTaskRecord(for id: Int64) throws -> UploadTaskRecord? {
		return try database.read { db in
			return try UploadTaskRecord.fetchOne(db, key: id)
		}
	}

	func getCorrespondingTaskRecords(ids: [Int64]) throws -> [UploadTaskRecord?] {
		return try database.read { db in
			let rows = try UploadTaskRecord.filter(keys: ids).fetchAll(db)
			let dict = Dictionary(uniqueKeysWithValues: rows.map { ($0.correspondingItem, $0) })
			return ids.map { dict[$0] }
		}
	}

	func removeTaskRecord(for id: Int64) throws {
		_ = try database.write { db in
			try UploadTaskRecord.deleteOne(db, key: id)
		}
	}

	func getTask(for uploadTask: UploadTaskRecord, onURLSessionTaskCreation: URLSessionUploadTaskCreationHook?) throws -> UploadTask {
		let itemMetadata: ItemMetadata = try database.read { db in
			guard let metadata = try uploadTask.itemMetadata.fetchOne(db) else {
				throw DBManagerError.missingItemMetadata
			}
			return metadata
		}
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		let cloudPath = try itemMetadataManager.getCloudPath(for: id)
		return UploadTask(taskRecord: uploadTask, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: onURLSessionTaskCreation)
	}

	func getActiveUploadTaskRecords() throws -> [UploadTaskRecord] {
		return try database.read { db in
			return try UploadTaskRecord
				.filter(UploadTaskRecord.Columns.uploadErrorCode == nil)
				.fetchAll(db)
		}
	}

	func getRetryableUploadTaskRecords() throws -> [UploadTaskRecord] {
		return try database.read { db in
			return try UploadTaskRecord
				.filter(UploadTaskRecord.Columns.uploadErrorDomain == NSFileProviderErrorDomain &&
					UploadTaskRecord.Columns.uploadErrorCode == NSFileProviderError.serverUnreachable.rawValue)
				.fetchAll(db)
		}
	}

	func getIDsOfItemsWithUnreportedEdits() throws -> [Int64] {
		let cachedFiles = try database.read { db in
			return try LocalCachedFileInfo.fetchAll(db, sql: """
			SELECT cachedFiles.* FROM cachedFiles JOIN itemMetadata ON itemMetadata.id = cachedFiles.correspondingItem
			WHERE NOT itemMetadata.isPlaceholderItem
			OR EXISTS (SELECT 1 FROM uploadTasks WHERE uploadTasks.correspondingItem = itemMetadata.id)
			""")
		}
		return cachedFiles.filter { cachedFile in
			do {
				return try cachedFile.unreportedEditDate(ofFileAt: cachedFile.localURL) != nil
			} catch {
				DDLogError("Looking for an unreported edit of item \(cachedFile.correspondingItem) failed with \(error.domainAndCode)")
				return false
			}
		}.map(\.correspondingItem)
	}
}

private extension ItemMetadata {
	func setCloudColumns(from cloudItemMetadata: CloudItemMetadata) {
		isPlaceholderItem = false
		size = cloudItemMetadata.size
		lastModifiedDate = cloudItemMetadata.lastModifiedDate
	}
}

private extension UploadTaskRecord {
	mutating func setError(_ error: NSError) {
		lastFailedUploadDate = Date()
		uploadErrorCode = error.code
		uploadErrorDomain = error.domain
	}
}
