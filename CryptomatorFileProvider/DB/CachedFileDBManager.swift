//
//  CachedFileDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 01.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import FileProvider
import Foundation
import GRDB

protocol CachedFileManager: Sendable {
	func getLocalCachedFileInfo(for id: Int64) throws -> LocalCachedFileInfo?
	func getLocalCachedFileInfo(forIds ids: [Int64]) throws -> [LocalCachedFileInfo?]
	func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws
	/// Throws `fileHasUnsyncedEdits` and removes nothing when the item has an upload task record or its file may hold an edit that was never reported.
	func removeCachedFile(for id: Int64) throws
	/**
	 Removes everything below the folder together with the cached files, but leaves the folder's own row in place.

	 Throws `fileHasUnsyncedEdits` when any item below the folder has an upload task record or its file may hold an edit that was never reported. No row is removed then, but if a file was saved only during the removal, the files before it can be gone already.

	 - Returns: The ids of the removed rows.
	 */
	func removeContents(ofFolderWithID id: Int64) throws -> [Int64]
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

enum CachedFileManagerError: LocalizedError {
	case fileHasUnsyncedEdits

	var errorDescription: String? {
		switch self {
		case .fileHasUnsyncedEdits:
			return LocalizedString.getValue("fileProvider.error.unsyncedEdits")
		}
	}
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

	 - Parameter check: Runs once no other coordinated access can change the item anymore. The item stays when it throws.
	 */
	func removeItem(at url: URL, check: (URL) throws -> Void) throws {
		try coordinateDeletion(of: url) { url in
			try check(url)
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
			try Self.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate, in: db)
		}
	}

	/// The current date becomes the one that a later change of the file is measured against.
	static func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?, in db: Database) throws {
		try LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: id, localLastModifiedDate: Date(), localURL: localURL).save(db)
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
			try removeFile(of: entry)
		}
	}

	/// The files go last, so that a refused row removal costs none of them. When a file cannot be removed, the rows stay, and the next call skips the files that are already gone.
	func removeContents(ofFolderWithID id: Int64) throws -> [Int64] {
		return try database.write { db in
			let hasUnsyncedEdits = try Bool.fetchOne(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT EXISTS (SELECT 1 FROM uploadTasks WHERE correspondingItem IN (SELECT id FROM subtree))
			""", arguments: [id]) ?? false
			guard !hasUnsyncedEdits else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			let removedIDs = try Int64.fetchAll(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT id FROM subtree WHERE id != ?
			""", arguments: [id, id])
			let entries = try LocalCachedFileInfo.fetchAll(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT * FROM cachedFiles WHERE correspondingItem IN (SELECT id FROM subtree WHERE id != ?)
			""", arguments: [id, id])
			guard try !entries.contains(where: { try $0.mayHoldUnreportedEdit(at: $0.localURL) }) else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			// Before the item rows, because `cachedFiles` has no cascade and refuses the removal of a row it references.
			for entry in entries {
				try entry.delete(db)
			}
			// Matches only the direct children, because the `parentID` cascade takes the deeper levels. The root is its own parent.
			try ItemMetadata
				.filter(ItemMetadata.Columns.parentID == id && ItemMetadata.Columns.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue)
				.deleteAll(db)
			for entry in entries {
				try removeFile(of: entry)
			}
			return removedIDs
		}
	}

	func clearCache() throws {
		try database.write { db in
			let entries = try fetchEvictableEntries(db)
			for entry in entries {
				try? db.inSavepoint({
					try entry.delete(db)
					try removeFile(of: entry)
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

	private func removeFile(of entry: LocalCachedFileInfo) throws {
		do {
			try fileManagerHelper.removeItem(at: entry.localURL) { url in
				guard try !entry.mayHoldUnreportedEdit(at: url) else {
					throw CachedFileManagerError.fileHasUnsyncedEdits
				}
			}
		} catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
			// Already gone, which counts as removed.
		}
	}

	/**
	 Skips items that never reached the cloud as well as pending uploads, because a package file gets no upload task until its folder exists in the cloud, and its cached bytes can be the only copy the user has left.

	 A file that may hold an unreported edit is skipped as well, such as one that was saved while the vault was locked. So is one whose date can't be read.
	 */
	private func fetchEvictableEntries(_ db: Database) throws -> [LocalCachedFileInfo] {
		let entries = try LocalCachedFileInfo.fetchAll(db, sql: """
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
		return entries.filter { entry in
			(try? entry.mayHoldUnreportedEdit(at: entry.localURL)) == false
		}
	}
}
