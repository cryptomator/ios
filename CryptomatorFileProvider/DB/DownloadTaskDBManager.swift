//
//  DownloadTaskDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 19.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
import GRDB

struct FinishedDownload {
	enum Outcome {
		/// `replacedAnotherVersion` tells whether the file took the place of another version, which an app can still hold. `false` for the same contents as before, even if the file's row stays protected.
		case published(replacedAnotherVersion: Bool)
		/// The item has an edit that is not in the cloud, maybe in a file under another name, so the downloaded file was not published. `registeredUpload` is the edit's record when this download registered it, and nothing has scheduled its upload yet.
		case keptEdit(registeredUpload: UploadTaskRecord?)
	}

	let itemMetadata: ItemMetadata
	let outcome: Outcome
}

protocol DownloadTaskManager: Sendable {
	func createTask(for item: ItemMetadata, localURL: URL, onURLSessionTaskCreation: URLSessionDownloadTaskCreationHook?) throws -> DownloadTask
	/**
	 Decides in one write whether the downloaded file becomes the item's cached file, and publishes it at the record's `localURL` if so. A save registers in a write of its own, so no registration can slip in between.

	 The download gives way to an edit of any of the item's files. An upload task record whose file is gone keeps nothing, so it is removed, unless the item is a placeholder.

	 The item's status follows the upload task record it has afterwards.

	 Returns `nil` and changes nothing when the item is gone.
	 */
	func finishDownload(_ taskRecord: DownloadTaskRecord, downloadedFileURL: URL, lastModifiedDate: Date?, contentHash: String?) throws -> FinishedDownload?
	func removeTaskRecord(_ task: DownloadTaskRecord) throws
}

final class DownloadTaskDBManager: DownloadTaskManager {
	private let database: DatabaseWriter
	private let itemMetadataManager: ItemMetadataManager

	init(database: DatabaseWriter, itemMetadataManager: ItemMetadataManager) throws {
		self.database = database
		self.itemMetadataManager = itemMetadataManager
		_ = try database.write { db in
			try DownloadTaskRecord.deleteAll(db)
		}
	}

	func createTask(for item: ItemMetadata, localURL: URL, onURLSessionTaskCreation: URLSessionDownloadTaskCreationHook?) throws -> DownloadTask {
		guard let id = item.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		let cloudPath = try itemMetadataManager.getCloudPath(for: id)
		return try database.write { db in
			let taskRecord = DownloadTaskRecord(correspondingItem: id, localURL: localURL)
			try taskRecord.save(db)
			return DownloadTask(taskRecord: taskRecord, itemMetadata: item, cloudPath: cloudPath, onURLSessionTaskCreation: onURLSessionTaskCreation)
		}
	}

	func finishDownload(_ taskRecord: DownloadTaskRecord, downloadedFileURL: URL, lastModifiedDate: Date?, contentHash: String?) throws -> FinishedDownload? {
		return try database.write { db in
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			let uploadTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem)
			if let keptEdit = try keepRegisteredEdit(of: uploadTaskRecord, itemMetadata, db) {
				return keptEdit
			}
			if let upload = try registerEdit(insteadOf: taskRecord, db) {
				return FinishedDownload(itemMetadata: upload.itemMetadata, outcome: .keptEdit(registeredUpload: upload.taskRecord))
			}
			// Again, because an app that replaces the main file can bring it back during the search for an edit.
			if let keptEdit = try keepRegisteredEdit(of: uploadTaskRecord, itemMetadata, db) {
				return keptEdit
			}
			let replacedAnotherVersion = try CachedFileDBManager.cacheDownloadedFileInfo(of: taskRecord, downloadedFileURL: downloadedFileURL, lastModifiedDate: lastModifiedDate, contentHash: contentHash, in: db)
			if let uploadTaskRecord = uploadTaskRecord, itemMetadata.isPlaceholderItem {
				// Keeps the record, because it tells which cloud file can be the placeholder's own.
				itemMetadata.statusCode = uploadTaskRecord.itemStatus
			} else {
				// The record would send the downloaded file as an edit.
				try uploadTaskRecord?.delete(db)
				itemMetadata.statusCode = .isUploaded
			}
			try itemMetadata.update(db)
			// Last, so that a failure rolls the rows back.
			try CachedFileDBManager.publish(downloadedFileURL, at: taskRecord.localURL)
			return FinishedDownload(itemMetadata: itemMetadata, outcome: .published(replacedAnotherVersion: replacedAnotherVersion))
		}
	}

	/// Returns `nil` if the item has no record or the file that it stands for is gone.
	private func keepRegisteredEdit(of uploadTaskRecord: UploadTaskRecord?, _ itemMetadata: ItemMetadata, _ db: Database) throws -> FinishedDownload? {
		guard let uploadTaskRecord = uploadTaskRecord, try CachedFileDBManager.cachedFileExists(forItemWithID: uploadTaskRecord.correspondingItem, db) else {
			return nil
		}
		itemMetadata.statusCode = uploadTaskRecord.itemStatus
		try itemMetadata.update(db)
		return FinishedDownload(itemMetadata: itemMetadata, outcome: .keptEdit(registeredUpload: nil))
	}

	/// Registers the edit that was saved first among the item's files, including the one that the download would replace.
	private func registerEdit(insteadOf taskRecord: DownloadTaskRecord, _ db: Database) throws -> RegisteredUpload? {
		let id = taskRecord.correspondingItem
		if let editDate = try getEditDate(ofFileAt: taskRecord.localURL, ofItemWithID: id, db) {
			return try UploadTaskDBManager.registerUpload(forItemWithID: id, localURL: taskRecord.localURL, lastModifiedDate: editDate, in: db)
		}
		return try UploadTaskDBManager.registerWaitingEdit(forItemWithID: id, in: db)
	}

	private func getEditDate(ofFileAt url: URL, ofItemWithID id: Int64, _ db: Database) throws -> Date? {
		if let cachedFile = try CachedFileDBManager.fetchCachedFile(for: id, at: url, in: db) {
			return try cachedFile.unreportedEditDate(ofFileAt: url)
		}
		guard try CachedFileDBManager.untrackedFileHoldsEdit(at: url, ofItemWithID: id, in: db) else {
			return nil
		}
		return try LocalCachedFileInfo.modificationDate(ofFileAt: url)
	}

	func removeTaskRecord(_ task: DownloadTaskRecord) throws {
		_ = try database.write { db in
			try task.delete(db)
		}
	}
}
