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
		case published
		/// The live file can hold an edit that is not in the cloud, so the downloaded file was not published. `registeredUpload` is the edit's record when this download registered it, and nothing has scheduled its upload yet.
		case keptEdit(registeredUpload: UploadTaskRecord?)
	}

	let itemMetadata: ItemMetadata
	let outcome: Outcome
}

protocol DownloadTaskManager: Sendable {
	func createTask(for item: ItemMetadata, replaceExisting: Bool, localURL: URL, onURLSessionTaskCreation: URLSessionDownloadTaskCreationHook?) throws -> DownloadTask
	/**
	 Decides in one write whether the downloaded file replaces the live file, and publishes it if so. A save registers in a write of its own, so no registration can slip in between.

	 The item's status follows the upload task record it has afterwards.

	 Returns `nil` and changes nothing when the item is gone.
	 */
	func finishDownload(_ taskRecord: DownloadTaskRecord, downloadedFileURL: URL, lastModifiedDate: Date?) throws -> FinishedDownload?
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

	func createTask(for item: ItemMetadata, replaceExisting: Bool, localURL: URL, onURLSessionTaskCreation: URLSessionDownloadTaskCreationHook?) throws -> DownloadTask {
		guard let id = item.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		let cloudPath = try itemMetadataManager.getCloudPath(for: id)
		return try database.write { db in
			let taskRecord = DownloadTaskRecord(correspondingItem: id, replaceExisting: replaceExisting, localURL: localURL)
			try taskRecord.save(db)
			return DownloadTask(taskRecord: taskRecord, itemMetadata: item, cloudPath: cloudPath, onURLSessionTaskCreation: onURLSessionTaskCreation)
		}
	}

	func finishDownload(_ taskRecord: DownloadTaskRecord, downloadedFileURL: URL, lastModifiedDate: Date?) throws -> FinishedDownload? {
		return try database.write { db in
			guard let itemMetadata = try taskRecord.itemMetadata.fetchOne(db) else {
				return nil
			}
			if taskRecord.replaceExisting {
				return try finishReplacingDownload(taskRecord, of: itemMetadata, downloadedFileURL: downloadedFileURL, lastModifiedDate: lastModifiedDate, db)
			}
			return try finishFirstDownload(taskRecord, of: itemMetadata, lastModifiedDate: lastModifiedDate, db)
		}
	}

	/// Any upload task record keeps the live file, because it can stand for an edit that is not in the cloud. The edit's upload then has to compare with the cloud, which can hold a newer version.
	private func finishReplacingDownload(_ taskRecord: DownloadTaskRecord, of itemMetadata: ItemMetadata, downloadedFileURL: URL, lastModifiedDate: Date?, _ db: Database) throws -> FinishedDownload {
		if var uploadTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem) {
			uploadTaskRecord.comparesWithCloud = true
			try uploadTaskRecord.update(db)
			itemMetadata.statusCode = uploadTaskRecord.itemStatus
			try itemMetadata.update(db)
			return FinishedDownload(itemMetadata: itemMetadata, outcome: .keptEdit(registeredUpload: nil))
		}
		if let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: taskRecord.correspondingItem), let editDate = try cachedFile.unreportedEditDate(ofFileAt: taskRecord.localURL) {
			let upload = try UploadTaskDBManager.registerUpload(forItemWithID: taskRecord.correspondingItem, localURL: taskRecord.localURL, lastModifiedDate: editDate, comparesWithCloud: true, in: db)
			return FinishedDownload(itemMetadata: upload.itemMetadata, outcome: .keptEdit(registeredUpload: upload.taskRecord))
		}
		try CachedFileDBManager.cacheLocalFileInfo(for: taskRecord.correspondingItem, localURL: taskRecord.localURL, lastModifiedDate: lastModifiedDate, in: db)
		itemMetadata.statusCode = .isUploaded
		try itemMetadata.update(db)
		// Last, so that a failed replacement rolls the rows back.
		_ = try FileManager.default.replaceItemAt(taskRecord.localURL, withItemAt: downloadedFileURL, options: .usingNewMetadataOnly)
		return FinishedDownload(itemMetadata: itemMetadata, outcome: .published)
	}

	private func finishFirstDownload(_ taskRecord: DownloadTaskRecord, of itemMetadata: ItemMetadata, lastModifiedDate: Date?, _ db: Database) throws -> FinishedDownload {
		var uploadTaskRecord = try UploadTaskRecord.fetchOne(db, key: taskRecord.correspondingItem)
		// A rename leaves the cached file under its old name, where an editor can go on saving.
		if uploadTaskRecord != nil, let editedFile = try cachedFileUnderAnotherName(than: taskRecord, db) {
			// The entry goes on describing the edited file. The downloaded file gets the entry's date, because with its own later one it would count as an edit itself.
			try FileManager.default.setAttributes([.modificationDate: editedFile.localLastModifiedDate], ofItemAtPath: taskRecord.localURL.path)
		} else {
			try CachedFileDBManager.cacheLocalFileInfo(for: taskRecord.correspondingItem, localURL: taskRecord.localURL, lastModifiedDate: lastModifiedDate, in: db)
			// The bytes of the failed upload are gone, and its record would keep the cached file from being evicted. A deletion needs the record of a name collision to spare another item's cloud file.
			if let failedTaskRecord = uploadTaskRecord, failedTaskRecord.uploadErrorCode != nil, !failedTaskRecord.failed(with: .filenameCollision) {
				try failedTaskRecord.delete(db)
				uploadTaskRecord = nil
			}
		}
		itemMetadata.statusCode = uploadTaskRecord?.itemStatus ?? .isUploaded
		try itemMetadata.update(db)
		return FinishedDownload(itemMetadata: itemMetadata, outcome: .published)
	}

	/// Compares the names rather than the URLs, because a URL comparison tells the NFD spelling of an iOS file URL apart from the NFC one. The folder is always the item's own.
	private func cachedFileUnderAnotherName(than taskRecord: DownloadTaskRecord, _ db: Database) throws -> LocalCachedFileInfo? {
		guard let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: taskRecord.correspondingItem), cachedFile.localURL.lastPathComponent != taskRecord.localURL.lastPathComponent, FileManager.default.fileExists(atPath: cachedFile.localURL.path) else {
			return nil
		}
		return cachedFile
	}

	func removeTaskRecord(_ task: DownloadTaskRecord) throws {
		_ = try database.write { db in
			try task.delete(db)
		}
	}
}
