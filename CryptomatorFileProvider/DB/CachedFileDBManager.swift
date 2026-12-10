//
//  CachedFileDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 01.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation
import GRDB

protocol CachedFileManager: Sendable {
	func getLocalCachedFileInfo(for id: Int64) throws -> LocalCachedFileInfo?
	func getLocalCachedFileInfo(forIds ids: [Int64]) throws -> [LocalCachedFileInfo?]
	func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws
	func removeCachedFile(for id: Int64) throws
	func clearCache() throws
	func getLocalCacheSizeInBytes() throws -> Int
}

extension CachedFileManager {
	func getLocalCachedFileInfo(for itemMetadata: ItemMetadata) throws -> LocalCachedFileInfo? {
		guard let id = itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		return try getLocalCachedFileInfo(for: id)
	}

	func getLocalCachedFileInfo(for itemMetadata: [ItemMetadata]) throws -> [LocalCachedFileInfo?] {
		let ids: [Int64] = try itemMetadata.map {
			guard let id = $0.id else {
				throw DBManagerError.nonSavedItemMetadata
			}
			return id
		}
		return try getLocalCachedFileInfo(forIds: ids)
	}

	func removeCachedFile(for itemIdentifier: NSFileProviderItemIdentifier) throws {
		guard let itemID = itemIdentifier.databaseValue else {
			return
		}
		try removeCachedFile(for: itemID)
	}
}

enum CachedFileManagerError: Error {
	case fileHasUnsyncedEdits
}

/// @unchecked Sendable: all stored properties are immutable and Sendable; the class is only subclassed by test doubles
class CachedFileManagerHelper: @unchecked Sendable {
	let fileCoordinatorPurposeIdentifier: String

	init(fileCoordinatorPurposeIdentifier: String) {
		self.fileCoordinatorPurposeIdentifier = fileCoordinatorPurposeIdentifier
	}

	/**
	 Removes the file or directory at the specified URL.

	 This sets the `.immutable` attribute of the file or directory at the specified URL to `false` prior to deletion.
	 */
	func removeItem(at url: URL) throws {
		try coordinateDeletion(of: url) { url in
			try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
			try FileManager.default.removeItem(at: url)
		}
	}

	/**
	 Leaves the moved item mutable, so that a plain `FileManager` removal can delete it.

	 - Returns: Whether the item was immutable, for a caller that moves it back and restores the attribute.
	 */
	func moveItem(at sourceURL: URL, to targetURL: URL) throws -> Bool {
		var isImmutable = false
		try coordinateDeletion(of: sourceURL) { url in
			isImmutable = try FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool ?? false
			try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
			do {
				try FileManager.default.moveItem(at: url, to: targetURL)
			} catch {
				if isImmutable {
					try? FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
				}
				throw error
			}
		}
		return isImmutable
	}

	private func coordinateDeletion(of url: URL, accessor: (URL) throws -> Void) throws {
		var accessorError: Error?
		var fileCoordinatorError: NSError?
		let fileCoordinator = NSFileCoordinator()
		fileCoordinator.purposeIdentifier = fileCoordinatorPurposeIdentifier
		fileCoordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &fileCoordinatorError) { url in
			do {
				try accessor(url)
			} catch {
				accessorError = error
			}
		}
		if let error = accessorError ?? fileCoordinatorError {
			throw error
		}
	}
}

final class CachedFileDBManager: CachedFileManager {
	private let database: DatabaseWriter
	private let fileManagerHelper: CachedFileManagerHelper

	init(database: DatabaseWriter, fileManagerHelper: CachedFileManagerHelper) {
		self.database = database
		self.fileManagerHelper = fileManagerHelper
	}

	func getLocalCachedFileInfo(for id: Int64) throws -> LocalCachedFileInfo? {
		return try database.read { db in
			return try LocalCachedFileInfo.fetchOne(db, key: id)
		}
	}

	func getLocalCachedFileInfo(forIds ids: [Int64]) throws -> [LocalCachedFileInfo?] {
		return try database.read { db in
			let rows = try LocalCachedFileInfo.filter(keys: ids).fetchAll(db)
			let dict = Dictionary(uniqueKeysWithValues: rows.map { ($0.correspondingItem, $0) })
			return ids.map { dict[$0] }
		}
	}

	func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws {
		try database.write { db in
			try LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: id, localLastModifiedDate: Date(), localURL: localURL).save(db)
		}
	}

	func removeCachedFile(for id: Int64) throws {
		return try database.write { db in
			guard try UploadTaskRecord.fetchOne(db, key: id) == nil else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			guard let entry = try LocalCachedFileInfo.fetchOne(db, key: id) else {
				return
			}
			try entry.delete(db)
			do {
				try fileManagerHelper.removeItem(at: entry.localURL)
			} catch CocoaError.fileNoSuchFile {
				// no-op the local cached file is already removed and therefore it is okay to remove the entry from the DB
			}
		}
	}

	func clearCache() throws {
		try database.write { db in
			let entries = try fetchEvictableEntries(db)
			for entry in entries {
				try? db.inSavepoint({
					try entry.delete(db)
					do {
						try fileManagerHelper.removeItem(at: entry.localURL)
					} catch CocoaError.fileNoSuchFile {
						// the local cached file is already removed and therefore it is okay to remove the entry from the DB
						return .commit
					}
					return .commit
				})
			}
		}
	}

	func getLocalCacheSizeInBytes() throws -> Int {
		try database.read({ db in
			let entries = try fetchEvictableEntries(db)
			return try entries.reduce(0) {
				do {
					let attributes = try $1.localURL.resourceValues(forKeys: [.fileSizeKey])
					let filesize = attributes.fileSize ?? 0
					return filesize + $0
				} catch CocoaError.fileReadNoSuchFile {
					return $0
				}
			}
		})
	}

	/// Skips items that never reached the cloud as well as pending uploads, because a package file gets no upload task until its folder exists in the cloud, and its cached bytes can be the only copy the user has left.
	private func fetchEvictableEntries(_ db: Database) throws -> [LocalCachedFileInfo] {
		return try LocalCachedFileInfo.fetchAll(db, sql: """
			  SELECT \(LocalCachedFileInfo.databaseTableName).*
			  FROM \(LocalCachedFileInfo.databaseTableName)
			  LEFT JOIN \(UploadTaskRecord.databaseTableName)
			  ON \(UploadTaskRecord.databaseTableName).correspondingItem = \(LocalCachedFileInfo.databaseTableName).correspondingItem
			  WHERE \(UploadTaskRecord.databaseTableName).correspondingItem IS NULL
			  AND NOT EXISTS (
			  	SELECT 1 FROM \(ItemMetadata.databaseTableName)
			  	WHERE \(ItemMetadata.databaseTableName).id = \(LocalCachedFileInfo.databaseTableName).correspondingItem
			  	AND \(ItemMetadata.databaseTableName).isPlaceholderItem
			  )
		""")
	}
}
