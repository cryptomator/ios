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

struct FinishedTransfer {
	let cloudItemMetadata: CloudItemMetadata
	let uploadedSize: Int?
	let contentHash: String

	/// `nil` if the sizes differ, because the cloud's metadata may describe another version then.
	var uploadedCloudDate: Date? {
		return uploadedSize == cloudItemMetadata.size ? cloudItemMetadata.lastModifiedDate : nil
	}
}

enum CloudFileAdoption {
	case adopted
	/// Another attempt replaced the record, or the record or the item is gone.
	case attemptIsNoLongerCurrent
	/// Another item holds the name, so the file counts as that item's.
	case nameIsTaken
	/// A pending deletion hides the item, or another upload of it changed the recorded hash in the meantime, so the hash no longer proves whose file it is.
	case heldBack
}

/// Each record belongs to one attempt to upload the item. A save starts a new attempt, so that an upload which still runs for an earlier one can tell that the item's record and cached file are no longer its own.
protocol UploadTaskManager: Sendable {
	/// Records a save as a new attempt, in place of the item's earlier one. When it is refused, the earlier attempt keeps its record and the item its status.
	func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> RegisteredUpload
	/**
	 Starts a new attempt to upload the cached file, for a retry or for a save that was never registered. Which file that is comes from the database, because a save can register another one after the caller looked.

	 Returns `nil` and changes nothing when nothing is left to upload. That is the case when the item or its cached file's entry is gone, or when the item is no file. It is also the case when the item has neither a record nor an unregistered save, and was uploaded in the meantime or only waits for its move.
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

	 When the sizes differ, the cloud's metadata may describe another version, so the cached file stays but counts as outdated. When another attempt replaced the record, that record, the cached file and the status it implies stay. That attempt's edit then counts as based on the uploaded version, but on an unknown date if the sizes differ.

	 A placeholder doesn't claim the file if another item holds its name by now. It gets a name collision instead if the record still belongs to this attempt. A placeholder doesn't claim the file either if another attempt replaced the record and met a name collision in the meantime.

	 Returns `nil` when the item is gone.
	 */
	func finishUpload(of taskRecord: UploadTaskRecord, transfer: FinishedTransfer) throws -> ItemMetadata?
	/**
	 Records the failure unless another attempt replaced the record or the record is gone.

	 A name collision makes the file a placeholder, because what holds its name in the cloud belongs to another item.

	 - Parameter finishedTransfer: The upload when only its bookkeeping failed. The item's edit then counts as based on the uploaded version, also when another attempt replaced the record, because the next upload has to be allowed to replace that file. Nothing of it is stored for a placeholder that `finishUpload(of:transfer:)` wouldn't let claim the file.
	 - Returns: The item's current row, or `nil` when the item is gone.
	 */
	func recordFailure(of taskRecord: UploadTaskRecord, error: NSError, finishedTransfer: FinishedTransfer?) throws -> ItemMetadata?
	/**
	 Records a failure that belongs to no attempt. It counts as a new attempt, so that the success of a running upload does not erase it. A name collision makes the file a placeholder here as well. Returns `nil` when the item is gone.

	 - Parameter savedFileURL: The file of a save that could not be registered, which Retry then sends. `nil` if there is none.
	 */
	func recordFailure(forItemWithID id: Int64, savedFileURL: URL?, error: NSError) throws -> ItemMetadata?
	/// Stores the hash of what a placeholder's attempt is about to send. Returns `false` and changes nothing when the record is gone, belongs to another attempt or no longer holds the expected hash.
	func storeSentContentHash(_ contentHash: String, replacing expectedContentHash: String?, for taskRecord: UploadTaskRecord) throws -> Bool
	/// Takes back the hash of a file that the cloud refused or that was never sent. Applies to a later attempt as well, because a save in between inherits the hash.
	func replaceSentContentHash(_ contentHash: String, with earlierContentHash: String?, forItemWithID id: Int64) throws
	/// Whether another item has the item's parent and name, or has a pending move that starts there. A placeholder counts only for its pending move. A pending deletion makes no difference.
	func isNameHeldByAnotherItem(forItemWithID id: Int64) throws -> Bool
	/// Makes the cloud's file the placeholder's own, after its contents turned out to be those that an earlier attempt sent.
	func adoptCloudFile(for taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata, contentHash: String) throws -> CloudFileAdoption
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

	static func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?, in db: Database) throws -> RegisteredUpload {
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
			throw DBManagerError.missingItemMetadata
		}
		// First, because the cached file's entry still describes the cloud version that the edit is based on.
		let upload = try startAttempt(UUID(), for: itemMetadata, savedFileURL: localURL, db)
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
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id), itemMetadata.type == .file, var cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id) else {
			return nil
		}
		let editDate = try cachedFile.unreportedEditDate(ofFileAt: cachedFile.localURL)
		if editDate == nil, try !UploadTaskRecord.exists(db, key: id) {
			// Without a record or an edit, only the status shows that something is left to upload, except while a move is pending, which marks its item as uploading as well.
			guard itemMetadata.statusCode != .isUploaded, try !ReparentTaskRecord.exists(db, key: id) else {
				return nil
			}
		}
		let upload = try Self.startAttempt(UUID(), for: itemMetadata, savedFileURL: cachedFile.localURL, db)
		// The upload also sends a save that was never registered, so that save must no longer count as unreported.
		if let editDate = editDate {
			cachedFile.localLastModifiedDate = editDate
			try cachedFile.update(db)
		}
		return upload
	}

	/// Inserts the record rather than updating an existing one, because the maintenance mode refuses only an insert. The new attempt takes over what the earlier one's edit is based on.
	private static func startAttempt(_ attemptID: UUID?, for itemMetadata: ItemMetadata, savedFileURL: URL?, _ db: Database) throws -> RegisteredUpload {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		let taskRecord: UploadTaskRecord
		if let previousTaskRecord = try UploadTaskRecord.fetchOne(db, key: id) {
			taskRecord = UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: attemptID, baseCloudDate: previousTaskRecord.baseCloudDate, baseContentHash: previousTaskRecord.baseContentHash)
			try previousTaskRecord.delete(db)
		} else {
			taskRecord = try makeFirstTaskRecord(forItemWithID: id, isPlaceholderItem: itemMetadata.isPlaceholderItem, savedFileURL: savedFileURL, attemptID: attemptID, db)
		}
		try taskRecord.insert(db)
		itemMetadata.statusCode = .isUploading
		try itemMetadata.update(db)
		return RegisteredUpload(taskRecord: taskRecord, itemMetadata: itemMetadata)
	}

	/**
	 Takes the version that the cached file's entry describes as the one that the edit is based on, unless the edit can be based on another one. Without a date and a hash, the upload downloads the cloud's version and keeps it as a copy, unless it equals the edit.

	 A placeholder has no version in the cloud, so a cloud version in its entry can only be another item's.

	 - Parameter savedFileURL: The file that holds the edit. An editor that kept the file open during a rename saves under its old name. `nil` if it is unknown, which leaves the version unknown as well.
	 */
	private static func makeFirstTaskRecord(forItemWithID id: Int64, isPlaceholderItem: Bool, savedFileURL: URL?, attemptID: UUID?, _ db: Database) throws -> UploadTaskRecord {
		var taskRecord = UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: attemptID)
		if !isPlaceholderItem, let savedFileURL = savedFileURL, let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id), !cachedFile.replacedAnotherVersion, cachedFile.describesFile(at: savedFileURL) {
			taskRecord.baseCloudDate = cachedFile.lastModifiedDate
			taskRecord.baseContentHash = cachedFile.contentHash
		}
		return taskRecord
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
				return try Self.startAttempt(currentTaskRecord.attemptID, for: itemMetadata, savedFileURL: nil, db)
			}
		} catch let error as DatabaseError where error.message == "Maintenance Mode" {
			return nil
		}
	}

	func finishUpload(of taskRecord: UploadTaskRecord, transfer: FinishedTransfer) throws -> ItemMetadata? {
		return try database.write { db in
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			let currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem)
			guard try Self.mayClaimFile(sentBy: taskRecord, currentTaskRecord: currentTaskRecord, itemMetadata, db) else {
				if let currentTaskRecord = currentTaskRecord, currentTaskRecord.isSameAttempt(as: taskRecord) {
					try Self.recordFailure(NSFileProviderError(.filenameCollision) as NSError, on: currentTaskRecord, of: itemMetadata, db)
				}
				return itemMetadata
			}
			itemMetadata.setCloudColumns(from: transfer.cloudItemMetadata)
			if var currentTaskRecord = currentTaskRecord, !currentTaskRecord.isSameAttempt(as: taskRecord) {
				currentTaskRecord.setBase(to: transfer)
				try currentTaskRecord.update(db)
				itemMetadata.statusCode = currentTaskRecord.itemStatus
			} else {
				itemMetadata.statusCode = .isUploaded
				try UploadTaskRecord.deleteOne(db, key: taskRecord.correspondingItem)
				if var cachedFile = try LocalCachedFileInfo.fetchOne(db, key: taskRecord.correspondingItem) {
					// Leaves `localLastModifiedDate` alone, because moving it forward would hide a save that was not reported yet.
					cachedFile.lastModifiedDate = transfer.uploadedCloudDate
					cachedFile.contentHash = transfer.contentHash
					cachedFile.replacedAnotherVersion = false
					try cachedFile.update(db)
				}
			}
			try itemMetadata.update(db)
			return itemMetadata
		}
	}

	func recordFailure(of taskRecord: UploadTaskRecord, error: NSError, finishedTransfer: FinishedTransfer?) throws -> ItemMetadata? {
		return try database.write { db in
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			var currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem)
			if let finishedTransfer = finishedTransfer, try Self.mayClaimFile(sentBy: taskRecord, currentTaskRecord: currentTaskRecord, itemMetadata, db) {
				itemMetadata.setCloudColumns(from: finishedTransfer.cloudItemMetadata)
				try itemMetadata.update(db)
				currentTaskRecord?.setBase(to: finishedTransfer)
				try currentTaskRecord?.update(db)
			}
			if let currentTaskRecord = currentTaskRecord, currentTaskRecord.isSameAttempt(as: taskRecord) {
				try Self.recordFailure(error, on: currentTaskRecord, of: itemMetadata, db)
			}
			return itemMetadata
		}
	}

	func recordFailure(forItemWithID id: Int64, savedFileURL: URL?, error: NSError) throws -> ItemMetadata? {
		return try database.write { db in
			try Self.recordFailure(forItemWithID: id, savedFileURL: savedFileURL, error: error, in: db)
		}
	}

	@discardableResult
	static func recordFailure(forItemWithID id: Int64, savedFileURL: URL?, error: NSError, in db: Database) throws -> ItemMetadata? {
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
			return nil
		}
		var taskRecord = try UploadTaskRecord.fetchOne(db, key: id) ?? makeFirstTaskRecord(forItemWithID: id, isPlaceholderItem: itemMetadata.isPlaceholderItem, savedFileURL: savedFileURL, attemptID: nil, db)
		taskRecord.attemptID = UUID()
		try recordFailure(error, on: taskRecord, of: itemMetadata, db)
		// Retry sends the file that the entry describes. A file that is missing can't take the place of one that waits for its upload.
		if let savedFileURL = savedFileURL, FileManager.default.fileExists(atPath: savedFileURL.path), try LocalCachedFileInfo.fetchOne(db, key: id)?.describesFile(at: savedFileURL) != true {
			try CachedFileDBManager.cacheLocalFileInfo(for: id, localURL: savedFileURL, lastModifiedDate: nil, in: db)
		}
		return itemMetadata
	}

	/// A folder's row stands for the folder in the cloud, even if an earlier version made it out of a file, so only a file becomes a placeholder.
	private static func recordFailure(_ error: NSError, on taskRecord: UploadTaskRecord, of itemMetadata: ItemMetadata, _ db: Database) throws {
		var taskRecord = taskRecord
		taskRecord.setError(error)
		itemMetadata.statusCode = .uploadError
		if taskRecord.failed(with: .filenameCollision), itemMetadata.type == .file {
			taskRecord.baseContentHash = UploadTaskRecord.collidedContentHash
			itemMetadata.isPlaceholderItem = true
			itemMetadata.isMaybeOutdated = false
		}
		// Updates the record if it exists, which works in maintenance mode as well. Only a first record is refused then.
		try taskRecord.save(db)
		try itemMetadata.update(db)
	}

	func storeSentContentHash(_ contentHash: String, replacing expectedContentHash: String?, for taskRecord: UploadTaskRecord) throws -> Bool {
		return try database.write { db in
			guard var currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem), currentTaskRecord.isSameAttempt(as: taskRecord), currentTaskRecord.baseContentHash == expectedContentHash else {
				return false
			}
			currentTaskRecord.baseContentHash = contentHash
			try currentTaskRecord.update(db)
			return true
		}
	}

	func replaceSentContentHash(_ contentHash: String, with earlierContentHash: String?, forItemWithID id: Int64) throws {
		try database.write { db in
			guard var currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: id), currentTaskRecord.baseContentHash == contentHash else {
				return
			}
			currentTaskRecord.baseContentHash = earlierContentHash
			try currentTaskRecord.update(db)
		}
	}

	func isNameHeldByAnotherItem(forItemWithID id: Int64) throws -> Bool {
		return try database.read { db in
			guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
				return false
			}
			return try Self.isNameHeldByAnotherItem(than: itemMetadata, db)
		}
	}

	private static func isNameHeldByAnotherItem(than itemMetadata: ItemMetadata, _ db: Database) throws -> Bool {
		let namesakes = try ItemMetadataDBManager.childrenOfFolder(parentID: itemMetadata.parentID, matching: [itemMetadata.name], includingPendingDeletions: true, database: db)
		if namesakes.contains(where: { $0.id != itemMetadata.id && !$0.isPlaceholderItem && $0.name == itemMetadata.name }) {
			return true
		}
		// The cloud still holds an item under its old name until its move ran.
		return try ReparentTaskRecord
			.filter(ReparentTaskRecord.Columns.oldParentID == itemMetadata.parentID)
			.fetchAll(db)
			.contains { $0.correspondingItem != itemMetadata.id && $0.sourceCloudPath.lastPathComponent == itemMetadata.name }
	}

	/// A later attempt that met a name collision disproves the claim of an earlier one whose success arrives late. If the earlier one started after that collision, its claim stands, because the later one only inherited the hash. An attempt's own success stands as well, because the collision can come from an old adapter that sent the same attempt.
	private static func mayClaimFile(sentBy taskRecord: UploadTaskRecord, currentTaskRecord: UploadTaskRecord?, _ itemMetadata: ItemMetadata, _ db: Database) throws -> Bool {
		if itemMetadata.isPlaceholderItem, let currentTaskRecord = currentTaskRecord, !currentTaskRecord.isSameAttempt(as: taskRecord), currentTaskRecord.baseContentHash == UploadTaskRecord.collidedContentHash, taskRecord.baseContentHash != UploadTaskRecord.collidedContentHash {
			return false
		}
		return try mayOwnCloudFile(itemMetadata, db)
	}

	/// An item that already owns its cloud file keeps it.
	private static func mayOwnCloudFile(_ itemMetadata: ItemMetadata, _ db: Database) throws -> Bool {
		return try !itemMetadata.isPlaceholderItem || !isNameHeldByAnotherItem(than: itemMetadata, db)
	}

	func adoptCloudFile(for taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata, contentHash: String) throws -> CloudFileAdoption {
		return try database.write { db in
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db), var currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem), currentTaskRecord.isSameAttempt(as: taskRecord) else {
				return .attemptIsNoLongerCurrent
			}
			guard try Self.mayOwnCloudFile(itemMetadata, db) else {
				return .nameIsTaken
			}
			guard currentTaskRecord.baseContentHash == contentHash, try !DeletionTaskDBManager.hasPendingDeletion(onItemOrAncestorOf: taskRecord.correspondingItem, in: db) else {
				return .heldBack
			}
			itemMetadata.setCloudColumns(from: cloudItemMetadata)
			try itemMetadata.update(db)
			currentTaskRecord.baseCloudDate = cloudItemMetadata.lastModifiedDate
			try currentTaskRecord.update(db)
			return .adopted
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
	/// Clears the outdated flag too, because a listing that began before the upload would otherwise remove the row.
	func setCloudColumns(from cloudItemMetadata: CloudItemMetadata) {
		isPlaceholderItem = false
		isMaybeOutdated = false
		size = cloudItemMetadata.size
		lastModifiedDate = cloudItemMetadata.lastModifiedDate
	}
}

extension UploadTaskRecord {
	mutating func setBase(to transfer: FinishedTransfer) {
		baseCloudDate = transfer.uploadedCloudDate
		baseContentHash = transfer.contentHash
	}
}

private extension UploadTaskRecord {
	mutating func setError(_ error: NSError) {
		lastFailedUploadDate = Date()
		uploadErrorCode = error.code
		uploadErrorDomain = error.domain
	}
}
