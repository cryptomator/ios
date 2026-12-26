//
//  CachedFileDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 01.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import Foundation
import GRDB

protocol CachedFileManager: Sendable {
	func getLocalCachedFileInfo(for id: Int64) throws -> LocalCachedFileInfo?
	func getLocalCachedFileInfo(forIds ids: [Int64]) throws -> [LocalCachedFileInfo?]
	func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws
	/// Called when an access is given the file at the URL as it is, because a save that follows is then based on that file. Changes nothing if the item's entry describes another file, or while the file may hold an edit that was never reported, because that edit can be older than this access.
	func forgetReplacedVersion(for id: Int64, at url: URL) throws
	/// Throws `fileHasUnsyncedEdits` and removes nothing when the item has an upload task record or its file may hold an edit that was never reported.
	func removeCachedFile(for id: Int64) throws
	/// Like `removeCachedFile(for:)`, but also refuses an item that never reached the cloud, because its cached file can be the only copy the user has left.
	func evictCachedFile(for id: Int64) throws
	/**
	 Removes everything below the folder together with the cached files, but leaves the folder's own row in place. The folder has a cached file of its own if an earlier version turned a file into it, and that one is removed as well.

	 Throws `fileHasUnsyncedEdits` when the folder or any item below the folder has an upload task record or its file may hold an edit that was never reported. No row is removed then, but if a file was saved only during the removal, the files before it can be gone already.
	 */
	func removeContents(ofFolderWithID id: Int64) throws
	/**
	 Removes an item that the cloud no longer lists, but keeps everything of it that exists on this device alone: items with an upload task record, files that may hold an edit that was never reported, and imported files that never reached the cloud.

	 A folder with such a file below it stays, together with the folders that lead to the file. They are marked as gone from the cloud, except the folders of an import and those that a pending move has yet to bring there. Every other row below the folder goes. An unreported edit of a file below the folder gets a failed upload, so that it can be opened and retried.

	 When only folders hold content of their own, which earlier versions could make out of files, nothing is removed and no folder stays marked.

	 Throws `fileHasUnsyncedEdits` when a file was saved only during the removal. No row is changed then, but the files before it can be gone already.
	 */
	func removeVanishedItem(withID id: Int64) throws -> VanishedItemRemoval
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

	func evictCachedFile(for itemIdentifier: NSFileProviderItemIdentifier) throws {
		guard let itemID = itemIdentifier.databaseValue else {
			return
		}
		try evictCachedFile(for: itemID)
	}
}

struct VanishedItemRemoval {
	/// The ids of the removed rows. The item itself was kept if its id is not among them.
	var removedIDs = [Int64]()
	/// The kept folders that were marked or unmarked as gone from the cloud or that lost a child. Leaves out the folders of an import.
	var changedFolderIDs = [Int64]()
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

	static func cacheDownloadedFileInfo(of taskRecord: DownloadTaskRecord, lastModifiedDate: Date?, contentHash: String?, in db: Database) throws {
		let id = taskRecord.correspondingItem
		var contentHash = contentHash
		let replacedAnotherVersion: Bool
		if let entry = try LocalCachedFileInfo.fetchOne(db, key: id), !taskRecord.replaceExisting || entry.describesFile(at: taskRecord.localURL) {
			// The entry's own mark doesn't count, because this download is itself another access that is given the file.
			replacedAnotherVersion = entry.contentHash == nil || entry.contentHash != contentHash
		} else if taskRecord.replaceExisting {
			// Nothing tells which version the file held.
			replacedAnotherVersion = true
		} else if let evictedVersion = try EvictedVersion.fetchOne(db, key: id) {
			replacedAnotherVersion = !evictedVersion.lastModifiedDate.isSameCloudVersion(as: lastModifiedDate)
			if !replacedAnotherVersion {
				// A provider can read the date before a change and the contents after it. With the hash of those contents, an edit of the evicted version would replace them.
				contentHash = nil
			}
		} else {
			replacedAnotherVersion = false
		}
		try LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: id, localLastModifiedDate: Date(), localURL: taskRecord.localURL, contentHash: contentHash, replacedAnotherVersion: replacedAnotherVersion).save(db)
		try EvictedVersion.deleteOne(db, key: id)
	}

	func forgetReplacedVersion(for id: Int64, at url: URL) throws {
		try database.write { db in
			guard var entry = try LocalCachedFileInfo.fetchOne(db, key: id), entry.replacedAnotherVersion, entry.describesFile(at: url), try !entry.mayHoldUnreportedEdit(at: entry.localURL) else {
				return
			}
			entry.replacedAnotherVersion = false
			try entry.update(db)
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
			try evict(entry, db)
		}
	}

	func evictCachedFile(for id: Int64) throws {
		try database.write { db in
			guard try LocalCachedFileInfo.exists(db, key: id) else {
				return
			}
			guard let entry = try fetchEntriesStoredInTheCloud(db, itemID: id).first else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			try evict(entry, db)
		}
	}

	private func evict(_ entry: LocalCachedFileInfo, _ db: Database) throws {
		// Between two versions, nothing tells which one an app still holds.
		try EvictedVersion(correspondingItem: entry.correspondingItem, lastModifiedDate: entry.replacedAnotherVersion ? nil : entry.lastModifiedDate).save(db)
		try entry.delete(db)
		try removeFile(of: entry)
	}

	/// The files go last, so that a refused row removal costs none of them. When a file cannot be removed, the rows stay, and the next call skips the files that are already gone.
	func removeContents(ofFolderWithID id: Int64) throws {
		try database.write { db in
			let hasUnsyncedEdits = try Bool.fetchOne(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT EXISTS (SELECT 1 FROM uploadTasks WHERE correspondingItem IN (SELECT id FROM subtree))
			""", arguments: [id]) ?? false
			guard !hasUnsyncedEdits else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			let entries = try LocalCachedFileInfo.fetchAll(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT * FROM cachedFiles WHERE correspondingItem IN (SELECT id FROM subtree)
			""", arguments: [id])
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
		}
	}

	/// Every entry goes before the first row, because the `parentID` cascade of a row reaches rows of later chunks, and `cachedFiles` refuses the removal of a row it references. The files go last, as in `removeContents(ofFolderWithID:)`.
	func removeVanishedItem(withID id: Int64) throws -> VanishedItemRemoval {
		return try database.write { db in
			let subtree = try VanishedSubtree(rootID: id, db)
			if subtree.holdsLocalContentOnlyInFolders {
				// As a lost folder it would look empty, and deleting it would discard an edit that nobody saw.
				return try VanishedItemRemoval(changedFolderIDs: Self.unmarkFolders(of: subtree, db))
			}
			let removedIDs = subtree.items.map(\.id).filter { !subtree.keptIDs.contains($0) }
			try Self.forEachChunk(of: removedIDs) { try LocalCachedFileInfo.filter(keys: $0).deleteAll(db) }
			try Self.forEachChunk(of: removedIDs) { try ItemMetadata.filter(keys: $0).deleteAll(db) }
			let changedFolderIDs = try Self.markFolders(of: subtree, db)
			if subtree.isFolder {
				try Self.showKeptFilesAsUnsent(of: subtree, db)
			}
			for entry in subtree.entries where !subtree.keptIDs.contains(entry.correspondingItem) {
				try removeFile(of: entry)
			}
			return VanishedItemRemoval(removedIDs: removedIDs, changedFolderIDs: changedFolderIDs)
		}
	}

	private static func unmarkFolders(of subtree: VanishedSubtree, _ db: Database) throws -> [Int64] {
		let markedFolderIDs = subtree.items.filter(\.isGoneFromTheCloud).map(\.id)
		try setIsGoneFromTheCloud(false, forItemsWithIDs: markedFolderIDs, db)
		return markedFolderIDs
	}

	/// Leaves out the folders of an import, because only the import can tell whether they reached the cloud, and arriving ones, because they aren't gone.
	private static func markFolders(of subtree: VanishedSubtree, _ db: Database) throws -> [Int64] {
		let keptFolders = subtree.items.filter { $0.type == .folder && !$0.isPlaceholderItem && subtree.keptIDs.contains($0.id) }
		let newlyLostIDs = Set(keptFolders.filter { !$0.isGoneFromTheCloud && !subtree.arrivingIDs.contains($0.id) }.map(\.id))
		try setIsGoneFromTheCloud(true, forItemsWithIDs: Array(newlyLostIDs), db)
		let idsOfFoldersThatLostChildren = Set(subtree.items.filter { !subtree.keptIDs.contains($0.id) }.map(\.parentID))
		return keptFolders.map(\.id).filter { newlyLostIDs.contains($0) || idsOfFoldersThatLostChildren.contains($0) }
	}

	private static func setIsGoneFromTheCloud(_ isGoneFromTheCloud: Bool, forItemsWithIDs ids: [Int64], _ db: Database) throws {
		try forEachChunk(of: ids) { try ItemMetadata.filter(keys: $0).updateAll(db, ItemMetadata.Columns.isGoneFromTheCloud.set(to: isGoneFromTheCloud)) }
	}

	/// Leaves placeholders as they are, because their own import or upload sets their status.
	private static func showKeptFilesAsUnsent(of subtree: VanishedSubtree, _ db: Database) throws {
		let entries = Dictionary(uniqueKeysWithValues: subtree.entries.map { ($0.correspondingItem, $0) })
		for item in subtree.items where item.type != .folder && !item.isPlaceholderItem && subtree.keptIDs.contains(item.id) {
			if let status = subtree.uploadStatuses[item.id] {
				_ = try ItemMetadata
					.filter(key: item.id)
					.filter(ItemMetadata.Columns.statusCode != status)
					.updateAll(db, ItemMetadata.Columns.statusCode.set(to: status))
			} else {
				try UploadTaskDBManager.recordFailure(forItemWithID: item.id, savedFileURL: entries[item.id]?.localURL, error: NSFileProviderError(.noSuchItem) as NSError, in: db)
			}
		}
	}

	/// SQLite limits how many parameters one statement binds.
	private static func forEachChunk(of ids: [Int64], _ body: ([Int64]) throws -> Int) throws {
		let chunkSize = 500
		for start in stride(from: 0, to: ids.count, by: chunkSize) {
			_ = try body(Array(ids[start ..< min(start + chunkSize, ids.count)]))
		}
	}

	func clearCache() throws {
		try database.write { db in
			let entries = try fetchEvictableEntries(db)
			for entry in entries {
				try? db.inSavepoint({
					try evict(entry, db)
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

	/// Leaves out a file that may hold an unreported edit, such as one that was saved while the vault was locked.
	private func fetchEvictableEntries(_ db: Database) throws -> [LocalCachedFileInfo] {
		return try fetchEntriesStoredInTheCloud(db).filter { !$0.mayHoldUnreportedEdit }
	}

	/// Leaves out items that never reached the cloud as well as pending uploads, because a package file gets no upload task until its folder exists in the cloud, and its cached bytes can be the only copy the user has left.
	private func fetchEntriesStoredInTheCloud(_ db: Database, itemID: Int64? = nil) throws -> [LocalCachedFileInfo] {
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
			  AND (:itemID IS NULL OR \(LocalCachedFileInfo.databaseTableName).correspondingItem = :itemID)
		""", arguments: ["itemID": itemID])
	}
}

/// An item that the cloud no longer lists, with everything below it. Empty if the item has no row.
private struct VanishedSubtree {
	/// Only the columns that the removal needs, because the extension's memory doesn't hold the full rows of a big folder.
	struct Item: Decodable, FetchableRecord {
		let id: Int64
		let parentID: Int64
		let type: CloudItemType
		let isPlaceholderItem: Bool
		let isGoneFromTheCloud: Bool
	}

	let items: [Item]
	let entries: [LocalCachedFileInfo]
	let uploadStatuses: [Int64: ItemStatus]
	/// The items that exist on this device alone, with the folders that lead to them.
	let keptIDs: Set<Int64>
	/// The items that a pending move has yet to bring here, with everything below them. The cloud still holds them where they came from.
	let arrivingIDs: Set<Int64>
	let isFolder: Bool
	let holdsLocalContentOnlyInFolders: Bool

	init(rootID: Int64, _ db: Database) throws {
		let items = try Item.fetchAll(db, sql: """
		\(ItemMetadata.withSubtree)
		SELECT id, parentID, type, isPlaceholderItem, isGoneFromTheCloud FROM itemMetadata WHERE id IN (SELECT id FROM subtree)
		""", arguments: [rootID])
		let entries = try LocalCachedFileInfo.fetchAll(db, sql: """
		\(ItemMetadata.withSubtree)
		SELECT * FROM cachedFiles WHERE correspondingItem IN (SELECT id FROM subtree)
		""", arguments: [rootID])
		let taskRecords = try UploadTaskRecord.fetchAll(db, sql: """
		\(ItemMetadata.withSubtree)
		SELECT * FROM uploadTasks WHERE correspondingItem IN (SELECT id FROM subtree)
		""", arguments: [rootID])
		let arrivingIDs = try Int64.fetchSet(db, sql: """
		\(ItemMetadata.withSubtree),
		arriving(id) AS (
			SELECT correspondingItem FROM reparentTasks WHERE correspondingItem IN (SELECT id FROM subtree) AND oldParentID NOT IN (SELECT id FROM subtree)
			UNION
			SELECT m.id FROM itemMetadata m JOIN arriving a ON m.parentID = a.id
			UNION
			SELECT r.correspondingItem FROM reparentTasks r JOIN arriving a ON r.oldParentID = a.id WHERE r.correspondingItem IN (SELECT id FROM subtree)
		)
		SELECT id FROM arriving
		""", arguments: [rootID])
		let uploadStatuses = Dictionary(uniqueKeysWithValues: taskRecords.map { ($0.correspondingItem, $0.itemStatus) })
		let importedFileIDs = Set(items.filter { $0.type != .folder && $0.isPlaceholderItem }.map(\.id))
		let localOnlyIDs = Set(uploadStatuses.keys).union(entries.filter { importedFileIDs.contains($0.correspondingItem) || $0.mayHoldUnreportedEdit }.map(\.correspondingItem))
		self.items = items
		self.entries = entries
		self.uploadStatuses = uploadStatuses
		self.keptIDs = Self.addingAncestors(to: localOnlyIDs, in: items, upTo: rootID)
		self.arrivingIDs = arrivingIDs
		self.isFolder = items.contains { $0.id == rootID && $0.type == .folder }
		self.holdsLocalContentOnlyInFolders = !localOnlyIDs.isEmpty && !items.contains { $0.type != .folder && localOnlyIDs.contains($0.id) }
	}

	private static func addingAncestors(to ids: Set<Int64>, in items: [Item], upTo rootID: Int64) -> Set<Int64> {
		let parentIDs = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.parentID) })
		var result = Set<Int64>()
		for id in ids {
			var currentID: Int64? = id
			while let itemID = currentID, result.insert(itemID).inserted, itemID != rootID {
				currentID = parentIDs[itemID]
			}
		}
		return result
	}
}
