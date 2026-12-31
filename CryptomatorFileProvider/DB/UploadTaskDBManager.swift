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
	/// The name of the local file that was sent. The item's cached file can be one under another name by now, and this upload tells nothing about that one.
	let fileName: String
	/// `false` if the attempt sent a protected file without an edit. Its contents can be the very version that a later edit must not replace.
	var canBeBaseOfLaterEdits = true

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
	/**
	 Records a save as a new attempt, in place of the item's earlier one. The saved file becomes the item's cached file. When it is refused, the earlier attempt keeps its record and the item its status.

	 When an edit under another name goes first, the save waits and counts as an edit until a later call registers it. Returns `nil` if the item's record already belongs to that other edit and its cached file still exists. If the other edit was saved earlier and has no record yet, it is registered and returned in place of the save, except for a placeholder, whose import registers its own file.
	 */
	func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> RegisteredUpload?
	/**
	 Registers the item's edit that was saved first, whatever the name of its file.

	 Returns `nil` and registers nothing when no edit waits, or while the item has a record whose cached file still exists. The item's unreported edits are judged all the same. Leaves out a placeholder without a record as well, because its import was interrupted.
	 */
	func registerWaitingEdit(forItemWithID id: Int64) throws -> RegisteredUpload?
	/**
	 Starts a new attempt for a retry or for a save that was never registered. Which file it sends comes from the database, because a save can register another one after the caller looked. With a record, that is the cached file, unless it is gone and an edit under another name waits. Without a record, it is the edit that was saved first, or else the cached file.

	 Returns `nil` and registers nothing when nothing is left to upload. That is the case when the item is gone or no file, or when it has neither an unregistered save nor a cached file's entry. It is also the case when the item has neither a record nor an unregistered save, and was uploaded in the meantime or only waits for its move.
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

	 When the sizes differ, the cloud's metadata may describe another version, so the cached file stays but counts as outdated. When another attempt replaced the record, that record, the cached file and the status it implies stay. That attempt's edit then counts as based on the uploaded version, but on an unknown date if the sizes differ. If that attempt sends a file of another name, its base stays, because its edit doesn't build on the uploaded one. It also stays if `transfer.canBeBaseOfLaterEdits` is `false`.

	 A placeholder doesn't claim the file if another item holds its name by now. It gets a name collision instead if the record still belongs to this attempt. A placeholder doesn't claim the file either if another attempt replaced the record and met a name collision in the meantime.

	 Returns `nil` when the item is gone.
	 */
	func finishUpload(of taskRecord: UploadTaskRecord, transfer: FinishedTransfer) throws -> ItemMetadata?
	/**
	 Records the failure unless another attempt replaced the record or the record is gone.

	 A name collision makes the file a placeholder, because what holds its name in the cloud belongs to another item.

	 A pause is stored only while the attempt has no error, because otherwise it comes late, from an upload that was already cancelled. Any other failure also replaces a stored pause.

	 - Parameter finishedTransfer: The upload when only its bookkeeping failed. Unless its `canBeBaseOfLaterEdits` is `false`, the item's edit then counts as based on the uploaded version, because the next upload has to be allowed to replace that file. That also applies when another attempt with the same file replaced the record. Nothing of it is stored for a placeholder that `finishUpload(of:transfer:)` wouldn't let claim the file.
	 - Returns: The item's current row, or `nil` when the item is gone.
	 */
	func recordFailure(of taskRecord: UploadTaskRecord, error: NSError, finishedTransfer: FinishedTransfer?) throws -> ItemMetadata?
	/// Records the pauses of the attempts that are still current, all or none. Returns the current rows of their items.
	func pauseUploads(_ pauses: [(taskRecord: UploadTaskRecord, error: UploadPauseError)]) throws -> [ItemMetadata]
	/**
	 Records a failure that belongs to no attempt. It counts as a new attempt, so that the success of a running upload does not erase it. A name collision makes the file a placeholder here as well. Returns `nil` when the item is gone.

	 While the item has a record whose cached file exists, a save of another file has to wait. The record and the item's status then stay as they are.

	 Otherwise, the edit that was saved first becomes the cached file, which Retry then sends, and a later save waits. That needs a saved file if the item has a record. A placeholder without a record keeps the saved file, if there is one.

	 - Parameter savedFileURL: The file of a save that could not be registered. `nil` if there is none.
	 */
	func recordFailure(forItemWithID id: Int64, savedFileURL: URL?, error: NSError) throws -> ItemMetadata?
	/// Makes the next attempt compare the contents. Applies to a later attempt as well, because a save in between inherits the date.
	func forgetBaseCloudDate(forItemWithID id: Int64) throws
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
	func getPausedUploadTaskRecords(with errors: [UploadPauseError]) throws -> [UploadTaskRecord]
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
	private struct UnreportedEdit {
		let cachedFile: LocalCachedFileInfo
		let lastModifiedDate: Date
		let savedAt: Date
	}

	private let database: DatabaseWriter
	private let itemMetadataManager: ItemMetadataManager

	init(database: DatabaseWriter, itemMetadataManager: ItemMetadataManager) {
		self.database = database
		self.itemMetadataManager = itemMetadataManager
	}

	func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> RegisteredUpload? {
		return try database.write { db in
			try Self.registerUpload(forItemWithID: id, localURL: localURL, lastModifiedDate: lastModifiedDate, in: db)
		}
	}

	static func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?, in db: Database) throws -> RegisteredUpload? {
		try CachedFileDBManager.judgeUnreportedEdits(ofItemsWithIDs: [id], in: db)
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
			throw DBManagerError.missingItemMetadata
		}
		let earlierEdit = try fetchWaitingEdit(savedBefore: localURL, of: itemMetadata, id, db)
		// Only now, because an app that replaces the main file can bring it back during the search.
		guard try !hasToWait(savedFileURL: localURL, ofItemWithID: id, db) else {
			try CachedFileDBManager.trackWaitingEdit(at: localURL, ofItemWithID: id, db)
			return nil
		}
		if let earlierEdit = earlierEdit {
			let upload = try startUpload(of: itemMetadata, id, localURL: earlierEdit.cachedFile.localURL, lastModifiedDate: earlierEdit.lastModifiedDate, db)
			// After the start, because only the row of another file can be marked, and the saved file can be the main one before.
			try CachedFileDBManager.trackWaitingEdit(at: localURL, ofItemWithID: id, db)
			return upload
		}
		return try startUpload(of: itemMetadata, id, localURL: localURL, lastModifiedDate: lastModifiedDate, db)
	}

	private static func startUpload(of itemMetadata: ItemMetadata, _ id: Int64, localURL: URL, lastModifiedDate: Date?, _ db: Database) throws -> RegisteredUpload {
		// Before the attempt, so that a save in between still counts as unreported.
		let cachedFile = try CachedFileDBManager.makeEditedFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate)
		let upload = try startAttempt(UUID(), for: itemMetadata, savedFileURL: localURL, db)
		// Only now, because until then the file's row describes the cloud version that the edit is based on.
		try CachedFileDBManager.makeMain(cachedFile, in: db)
		return upload
	}

	/// The item's record stands for the edit in its cached file. If a save under another name took over the record, that edit would never reach the cloud.
	private static func hasToWait(savedFileURL: URL, ofItemWithID id: Int64, _ db: Database) throws -> Bool {
		guard try UploadTaskRecord.exists(db, key: id), let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id) else {
			return false
		}
		return !cachedFile.describesFile(at: savedFileURL) && FileManager.default.fileExists(atPath: cachedFile.localURL.path)
	}

	func registerWaitingEdit(forItemWithID id: Int64) throws -> RegisteredUpload? {
		return try database.write { db in
			try Self.registerWaitingEdit(forItemWithID: id, in: db)
		}
	}

	/// - Parameter url: A file whose edit is left to its report. If that edit was saved first, the others have to wait for it. That takes an entry for the file.
	static func registerWaitingEdit(forItemWithID id: Int64, besides url: URL? = nil, in db: Database) throws -> RegisteredUpload? {
		// First, because an edit that has to wait can lose the time of its save.
		try CachedFileDBManager.judgeUnreportedEdits(ofItemsWithIDs: [id], in: db)
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id), itemMetadata.type == .file, let edit = try fetchWaitingEdit(of: itemMetadata, id, besides: url, db) else {
			return nil
		}
		if let url = url, try hasEarlierEdit(at: url, ofItemWithID: id, than: edit, db) {
			return nil
		}
		// Again, because an app that replaces the main file can bring it back during the search.
		guard try !hasToWait(savedFileURL: edit.cachedFile.localURL, ofItemWithID: id, db) else {
			return nil
		}
		return try startUpload(of: itemMetadata, id, localURL: edit.cachedFile.localURL, lastModifiedDate: edit.lastModifiedDate, db)
	}

	private static func hasEarlierEdit(at url: URL, ofItemWithID id: Int64, than edit: UnreportedEdit, _ db: Database) throws -> Bool {
		// The date first, because the look for an edit can read the whole file.
		guard let saveDate = url.getStatusChangeDate(), saveDate < edit.savedAt, let cachedFile = try CachedFileDBManager.fetchCachedFile(for: id, at: url, in: db) else {
			return false
		}
		return unreportedEditDate(of: cachedFile) != nil
	}

	/// Returns `nil` while the item has a record whose cached file exists, because that file's edit goes first. Leaves out a placeholder without a record as well.
	private static func fetchWaitingEdit(of itemMetadata: ItemMetadata, _ id: Int64, besides url: URL?, _ db: Database) throws -> UnreportedEdit? {
		if try UploadTaskRecord.exists(db, key: id) {
			guard try !CachedFileDBManager.cachedFileExists(forItemWithID: id, db) else {
				return nil
			}
		} else if itemMetadata.isPlaceholderItem {
			return nil
		}
		return try fetchUnreportedEdits(ofItemWithID: id, besides: url, db).first
	}

	/// If the later save were uploaded first, the earlier edit would then replace it in the cloud.
	private static func fetchWaitingEdit(savedBefore url: URL, of itemMetadata: ItemMetadata, _ id: Int64, _ db: Database) throws -> UnreportedEdit? {
		guard let saveDate = url.getStatusChangeDate(), let edit = try fetchWaitingEdit(of: itemMetadata, id, besides: url, db), edit.savedAt < saveDate else {
			return nil
		}
		return edit
	}

	/// The edit that was saved first comes first. The modification dates can't tell, because an app can set them.
	private static func fetchUnreportedEdits(ofItemWithID id: Int64, besides url: URL? = nil, _ db: Database) throws -> [UnreportedEdit] {
		return try CachedFileDBManager.fetchEntries(ofItemsWithIDs: [id], db)
			.filter { file in url.map { !file.describesFile(at: $0) } ?? true }
			.compactMap { file in unreportedEditDate(of: file).map { UnreportedEdit(cachedFile: file, lastModifiedDate: $0, savedAt: file.localURL.getStatusChangeDate() ?? .distantFuture) } }
			.sorted { $0.savedAt < $1.savedAt }
	}

	/// A file that can't be read must not hide the edits of others.
	static func unreportedEditDate(of cachedFile: LocalCachedFileInfo) -> Date? {
		do {
			return try cachedFile.unreportedEditDate(ofFileAt: cachedFile.localURL)
		} catch {
			DDLogError("Looking for an unreported edit of item \(cachedFile.correspondingItem) failed with \(error)")
			return nil
		}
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
		// Refuses while the item's record has a cached file to send.
		if let upload = try Self.registerWaitingEdit(forItemWithID: id, in: db) {
			return upload
		}
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id), itemMetadata.type == .file, var cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id) else {
			return nil
		}
		// Before the edit date, so that a save in between still counts as unreported.
		let generationIdentifier = try cachedFile.localURL.generationIdentifier()
		let editDate = try cachedFile.unreportedEditDate(ofFileAt: cachedFile.localURL)
		if editDate == nil, try !UploadTaskRecord.exists(db, key: id) {
			// Without a record or an edit, only the status shows that something is left to upload, except while a move is pending, which marks its item as uploading as well.
			guard itemMetadata.statusCode != .isUploaded, try !ReparentTaskRecord.exists(db, key: id) else {
				return nil
			}
		}
		let upload = try Self.startAttempt(UUID(), for: itemMetadata, savedFileURL: cachedFile.localURL, db)
		// The upload also sends a save that was never registered, so that save must not count as unreported once the upload finished.
		if let editDate = editDate {
			cachedFile.localLastModifiedDate = editDate
			cachedFile.generationIdentifier = generationIdentifier
			cachedFile.markAsMappedEditIfNeeded()
			cachedFile.protection = .none
			// The hashes belong to the version that the edit is based on, which the record knows.
			cachedFile.contentHash = nil
			cachedFile.downloadedContentHash = nil
			try cachedFile.update(db)
		}
		return upload
	}

	/**
	 Inserts the record rather than updating an existing one, because the maintenance mode refuses only an insert.

	 - Parameter savedFileURL: The file that the attempt sends. `nil` if it is the one that the existing record already stands for.
	 */
	private static func startAttempt(_ attemptID: UUID?, for itemMetadata: ItemMetadata, savedFileURL: URL?, _ db: Database) throws -> RegisteredUpload {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		let taskRecord = try makeTaskRecord(forItemWithID: id, isPlaceholderItem: itemMetadata.isPlaceholderItem, savedFileURL: savedFileURL, attemptID: attemptID, db)
		try UploadTaskRecord.deleteOne(db, key: id)
		try taskRecord.insert(db)
		itemMetadata.statusCode = .isUploading
		try itemMetadata.update(db)
		return RegisteredUpload(taskRecord: taskRecord, itemMetadata: itemMetadata)
	}

	/**
	 An attempt that sends the same file as the item's record takes over what that one's edit is based on. Otherwise, it takes the version that the saved file's own row describes, unless the row's `protection` tells that the edit can be based on the version before. Without a date and a hash, the upload downloads the cloud's version and keeps it as a copy, unless it equals the edit.

	 A placeholder has no version in the cloud, so a cloud version in a row can only be another item's.

	 - Parameter savedFileURL: The file that holds the edit. An editor that kept the file open during a rename saves under its old name. `nil` if it is the one that the item's record stands for. Without a record, that leaves the version unknown.
	 */
	private static func makeTaskRecord(forItemWithID id: Int64, isPlaceholderItem: Bool, savedFileURL: URL?, attemptID: UUID?, _ db: Database) throws -> UploadTaskRecord {
		var taskRecord = UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: attemptID)
		let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id)
		if let previousTaskRecord = try UploadTaskRecord.fetchOne(db, key: id), savedFileURL.map({ cachedFile?.describesFile(at: $0) ?? false }) ?? true {
			taskRecord.baseCloudDate = previousTaskRecord.baseCloudDate
			taskRecord.baseContentHash = previousTaskRecord.baseContentHash
		} else if !isPlaceholderItem, let savedFileURL = savedFileURL {
			if let cachedFile = cachedFile, cachedFile.describesFile(at: savedFileURL) {
				taskRecord.setBase(to: cachedFile)
			} else if let otherFile = try OtherLocalFile.fetchOne(db, key: savedFileURL.localFileKey(forItemWithID: id)) {
				taskRecord.setBase(to: otherFile.cachedFile)
				if let cachedFile = cachedFile, !otherFile.holdsSameCloudVersion(as: cachedFile) {
					// The upload then compares the contents.
					taskRecord.baseCloudDate = nil
				}
			}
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
			let sentFile = try Self.fetchCachedFile(sentBy: transfer, forItemWithID: taskRecord.correspondingItem, db)
			if var currentTaskRecord = currentTaskRecord, !currentTaskRecord.isSameAttempt(as: taskRecord) {
				if sentFile != nil {
					currentTaskRecord.setBase(to: transfer)
					try currentTaskRecord.update(db)
				}
				itemMetadata.statusCode = currentTaskRecord.itemStatus
			} else {
				itemMetadata.statusCode = .isUploaded
				try UploadTaskRecord.deleteOne(db, key: taskRecord.correspondingItem)
				if var cachedFile = sentFile {
					// Leaves `localLastModifiedDate` and `generationIdentifier` alone, because updating them would hide a save that was not reported yet.
					cachedFile.lastModifiedDate = transfer.uploadedCloudDate
					cachedFile.contentHash = transfer.contentHash
					// Leaves `protection` alone as well. The record of an edit ended it, so what is left belongs to a save that came since then or is still to come.
					try cachedFile.update(db)
					// Without the attempt's record, nothing tells which contents the file had when they were sent.
					if currentTaskRecord != nil {
						try Self.passCloudVersion(of: cachedFile, toItsClonesIn: db)
					}
				}
			}
			try itemMetadata.update(db)
			return itemMetadata
		}
	}

	/**
	 A clone that was made before the upload finished names no cloud version. A later edit of it would then keep the uploaded version as a copy.

	 Its clones are copies of what was sent only if the sent file hasn't changed since its registration. A clone keeps its `protection`, because an app can still hold the version that the clone replaced.
	 */
	private static func passCloudVersion(of sentFile: LocalCachedFileInfo, toItsClonesIn db: Database) throws {
		guard let generationIdentifier = sentFile.generationIdentifier, try sentFile.localURL.generationIdentifier() == generationIdentifier else {
			return
		}
		for var clone in try OtherLocalFile.filter(OtherLocalFile.Columns.correspondingItem == sentFile.correspondingItem && OtherLocalFile.Columns.copiedGeneration == generationIdentifier).fetchAll(db) {
			// An edit of the clone that waited for this upload is about to replace the sent version. As long as its entry names no cloud version, its upload keeps the sent one as a copy.
			guard (try? clone.cachedFile.holdsUnreportedEdit(at: clone.cachedFile.localURL)) == false else {
				continue
			}
			clone.cachedFile.lastModifiedDate = sentFile.lastModifiedDate
			clone.cachedFile.contentHash = sentFile.contentHash
			try clone.update(db)
		}
	}

	/// Returns `nil` when the item has no cached file anymore, or one under another name.
	private static func fetchCachedFile(sentBy transfer: FinishedTransfer, forItemWithID id: Int64, _ db: Database) throws -> LocalCachedFileInfo? {
		return try LocalCachedFileInfo.fetchOne(db, key: id).flatMap { $0.describesFile(named: transfer.fileName) ? $0 : nil }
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
				if try Self.fetchCachedFile(sentBy: finishedTransfer, forItemWithID: taskRecord.correspondingItem, db) != nil {
					currentTaskRecord?.setBase(to: finishedTransfer)
					try currentTaskRecord?.update(db)
				}
			}
			if let currentTaskRecord = currentTaskRecord, currentTaskRecord.isSameAttempt(as: taskRecord), error.domain != UploadPauseError.errorDomain || currentTaskRecord.uploadErrorCode == nil {
				try Self.recordFailure(error, on: currentTaskRecord, of: itemMetadata, db)
			}
			return itemMetadata
		}
	}

	func pauseUploads(_ pauses: [(taskRecord: UploadTaskRecord, error: UploadPauseError)]) throws -> [ItemMetadata] {
		return try database.write { db in
			try pauses.compactMap { taskRecord, error in
				guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db), let currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem), currentTaskRecord.isSameAttempt(as: taskRecord) else {
					return nil
				}
				try Self.recordFailure(error as NSError, on: currentTaskRecord, of: itemMetadata, db)
				return itemMetadata
			}
		}
	}

	func recordFailure(forItemWithID id: Int64, savedFileURL: URL?, error: NSError) throws -> ItemMetadata? {
		return try database.write { db in
			try Self.recordFailure(forItemWithID: id, savedFileURL: savedFileURL, error: error, in: db)
		}
	}

	@discardableResult
	static func recordFailure(forItemWithID id: Int64, savedFileURL: URL?, error: NSError, in db: Database) throws -> ItemMetadata? {
		try CachedFileDBManager.judgeUnreportedEdits(ofItemsWithIDs: [id], in: db)
		guard let itemMetadata = try ItemMetadata.fetchOne(db, key: id) else {
			return nil
		}
		// A file that is missing can neither wait nor take the place of the one that Retry sends.
		let existingFileURL = savedFileURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
		let earlierEdit = try existingFileURL.flatMap { try fetchWaitingEdit(savedBefore: $0, of: itemMetadata, id, db) }
		// Only now, because an app that replaces the main file can bring it back during the search.
		if let savedFileURL = savedFileURL, try hasToWait(savedFileURL: savedFileURL, ofItemWithID: id, db) {
			if let existingFileURL = existingFileURL {
				try CachedFileDBManager.trackWaitingEdit(at: existingFileURL, ofItemWithID: id, db)
			}
			return itemMetadata
		}
		var editedFileURL = earlierEdit?.cachedFile.localURL ?? existingFileURL
		if editedFileURL == nil, try !UploadTaskRecord.exists(db, key: id) {
			editedFileURL = try fetchUnreportedEdits(ofItemWithID: id, db).first?.cachedFile.localURL
		}
		let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id)
		let taskRecord = try makeTaskRecord(forItemWithID: id, isPlaceholderItem: itemMetadata.isPlaceholderItem, savedFileURL: editedFileURL ?? cachedFile?.localURL, attemptID: UUID(), db)
		try recordFailure(error, on: taskRecord, of: itemMetadata, db)
		// Retry sends the file that the entry describes.
		if let editedFileURL = editedFileURL {
			if var cachedFile = cachedFile, cachedFile.describesFile(at: editedFileURL) {
				// From now on, the record knows what the edit is based on.
				_ = try cachedFile.updateChanges(db) { $0.protection = .none }
			} else {
				try CachedFileDBManager.makeMain(CachedFileDBManager.makeEditedFileInfo(for: id, localURL: editedFileURL, lastModifiedDate: nil), in: db)
			}
		}
		if earlierEdit != nil, let existingFileURL = existingFileURL {
			// Only now, because the file can have been the main one before.
			try CachedFileDBManager.trackWaitingEdit(at: existingFileURL, ofItemWithID: id, db)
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

	func forgetBaseCloudDate(forItemWithID id: Int64) throws {
		try database.write { db in
			guard var currentTaskRecord = try UploadTaskRecord.fetchOne(db, key: id) else {
				return
			}
			currentTaskRecord.baseCloudDate = nil
			try currentTaskRecord.update(db)
		}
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

	func getPausedUploadTaskRecords(with errors: [UploadPauseError]) throws -> [UploadTaskRecord] {
		return try database.read { db in
			return try UploadTaskRecord
				.filter(UploadTaskRecord.Columns.uploadErrorDomain == UploadPauseError.errorDomain &&
					errors.map(\.errorCode).contains(UploadTaskRecord.Columns.uploadErrorCode))
				.fetchAll(db)
		}
	}

	func getIDsOfItemsWithUnreportedEdits() throws -> [Int64] {
		return try getIDsOfItemsWithUnreportedEdits { Self.unreportedEditDate(of: $0) != nil }
	}

	/// The files whose current contents never reached the cloud.
	///
	/// - Throws: Also if a file can't be read, because it can hold an edit.
	func getIDsOfUnsentFiles() throws -> Set<Int64> {
		var ids = try Set(getIDsOfItemsWithUnreportedEdits { try $0.holdsUnreportedEdit(at: $0.localURL) })
		try ids.formUnion(itemMetadataManager.getUnfinishedPlaceholdersWithoutUploadTask().filter { $0.type == .file }.compactMap(\.id))
		// Last, because a file that gets its record meanwhile no longer counts as one of the others.
		try ids.formUnion(database.read { db in
			try UploadTaskRecord.select(UploadTaskRecord.Columns.correspondingItem, as: Int64.self).fetchSet(db)
		})
		return ids
	}

	private func getIDsOfItemsWithUnreportedEdits(_ holdsUnreportedEdit: (LocalCachedFileInfo) throws -> Bool) throws -> [Int64] {
		let ids = try database.read { db in
			return try Int64.fetchAll(db, sql: """
			SELECT id FROM itemMetadata
			WHERE id IN (SELECT correspondingItem FROM \(LocalCachedFileInfo.databaseTableName) UNION SELECT correspondingItem FROM \(OtherLocalFile.databaseTableName))
			AND (NOT isPlaceholderItem OR EXISTS (SELECT 1 FROM uploadTasks WHERE uploadTasks.correspondingItem = itemMetadata.id))
			ORDER BY id
			""")
		}
		var idsWithUnreportedEdits = [Int64]()
		// Keeps only one chunk of rows in memory, because the extension's memory doesn't hold those of many files.
		try CachedFileDBManager.forEachChunk(of: ids) { ids in
			let files = try database.read { try CachedFileDBManager.fetchEntries(ofItemsWithIDs: ids, $0) }
			let editedIDs = try Set(files.filter(holdsUnreportedEdit).map(\.correspondingItem))
			idsWithUnreportedEdits += ids.filter(editedIDs.contains)
		}
		return idsWithUnreportedEdits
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
		guard transfer.canBeBaseOfLaterEdits else {
			return
		}
		baseCloudDate = transfer.uploadedCloudDate
		baseContentHash = transfer.contentHash
	}
}

private extension UploadTaskRecord {
	/// Leaves the base unknown if the edit can be based on the version that the file replaced. That also goes for an edit that wasn't judged.
	mutating func setBase(to cachedFile: LocalCachedFileInfo) {
		guard cachedFile.protection == .none else {
			return
		}
		baseCloudDate = cachedFile.lastModifiedDate
		baseContentHash = cachedFile.contentHash
	}

	mutating func setError(_ error: NSError) {
		lastFailedUploadDate = Date()
		uploadErrorCode = error.code
		uploadErrorDomain = error.domain
	}
}
