//
//  CachedFileDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 01.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import CryptomatorCryptoLib
import FileProvider
import Foundation
import GRDB

protocol CachedFileManager: Sendable {
	func getLocalCachedFileInfo(for id: Int64) throws -> LocalCachedFileInfo?
	func getLocalCachedFileInfo(forIds ids: [Int64]) throws -> [LocalCachedFileInfo?]
	/// Unlike `getLocalCachedFileInfo(for:)`, which returns the entry of the item's main file, this one also finds a file under another name.
	func getLocalCachedFileInfo(for id: Int64, at url: URL) throws -> LocalCachedFileInfo?
	/**
	 Called before an access is given the file at the URL. If the item's latest version on this device lies under another name, the URL gets a clone of it. An edit under another name is registered first, because the edit is the latest version then. It has to wait if the item has an upload task record whose file still exists, or if the file at the URL holds an edit that was saved earlier.

	 Never replaces an edited file. Doesn't coordinate the URL, because that is forbidden inside `startProvidingItem`.
	 */
	func prepareFile(for id: Int64, at url: URL) throws -> FilePreparation
	/// Whether the file at the URL is the item's main file, a clone of that file as it is now, or an edit. Any other file is an older version.
	func isLatestLocalVersion(for id: Int64, at url: URL) throws -> Bool
	func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws
	/// Called when an access to the file at the URL begins, before anything else happens to the file. If only accesses by identifier counted so far, a save is then protected even if this access never ends, unless another access counts in the meantime. Judges the item's unreported edits first, because they were saved before.
	func recordStartOfAccess(toFileOf id: Int64, at url: URL) throws
	/**
	 Called when an access is about to be given the file at the URL. Nothing that comes after it may fail.

	 Doesn't count for a file that holds an unreported edit, because that edit has to be judged by its own time. Throws if it has to look at the file and can't read it.
	 */
	func recordAccess(_ kind: FileAccessKind, toFileOf id: Int64, at url: URL, hasReplacedAnotherVersion: Bool, saveDelayLimit: TimeInterval) throws
	/// Called when an access to the file at the URL failed, because the app can save all the same, and another access can have been recorded since this one began. Works for a file that can't be read.
	func recordFailedAccess(toFileOf id: Int64, at url: URL) throws
	/// Stores whether a reported save of the file at the URL has to keep the cloud version as a copy. Changes nothing if an earlier save was already judged. Works in maintenance mode, and outlasts a registration that fails.
	func recordReportedSave(of id: Int64, at url: URL, savedAt: Date) throws
	/// Stores whether the unreported edits of the item's files have to keep the cloud version as a copy. Call it for edits that nothing registers for now, because they can lose the time of the save.
	func judgeUnreportedEdits(ofItemWithID id: Int64) throws
	/**
	 Gives each file in the items' folders that no entry describes an entry of its own, so that an edit gets uploaded and an older version is found by a clean-up. Leaves out items that never reached the cloud, because their only file is the import itself.

	 Brings the generation identifiers of the entries up to date, unless the file looks edited. An entry from an earlier app version has none, and an app can change the identifier of a file without changing the contents.

	 Covers the items that have an entry, an evicted version or an upload task record. Also removes the folders that no item leads to anymore. A folder that can't be read or removed is logged and left out, and so is a file without an entry that can't be read.

	 - Returns: The IDs of the items with a folder, or a file without an entry, that can't be read.
	 */
	@discardableResult
	func trackFilesOnDisk() throws -> Set<Int64>
	/// Like `trackFilesOnDisk()`, but removes nothing, and throws if a file or folder can't be read. Covers only those of the items that have an evicted version and no entry. A file of such an item counts as a save that was never reported, unless it was left by a save that never finished.
	func trackFilesOnDisk(ofEvictedItemsAmongIDs ids: [Int64]) throws
	/// Covers the files under every name, but only those with an entry.
	func getIDsOfItemsThatMayHoldUnreportedEdit(among ids: [Int64]) throws -> Set<Int64>
	/**
	 Removes the item's files under every name.

	 Throws `fileHasUnsyncedEdits` when the item has an upload task record or any of its files may hold an edit that was never reported. No entry is removed then, but if a file was saved only during the removal, others can be gone already.
	 */
	func removeCachedFile(for id: Int64) throws
	/// Like `removeCachedFile(for:)`, but also refuses an item that never reached the cloud, because its cached file can be the only copy the user has left.
	func evictCachedFile(for id: Int64) throws
	/**
	 Removes everything below the folder together with the local files, but leaves the folder's own row in place. The folder has local files of its own if an earlier version turned a file into it, and those are removed as well.

	 Throws `fileHasUnsyncedEdits` when the folder or any item below the folder has an upload task record or a file that may hold an edit that was never reported, and when their files can't be listed. No row is removed then, but if a file was saved only during the removal, the files before it can be gone already.
	 */
	func removeContents(ofFolderWithID id: Int64) throws
	/**
	 Removes an item that the cloud no longer lists, but keeps everything of it that exists on this device alone: items with an upload task record, files that may hold an edit that was never reported, and imported files that never reached the cloud.

	 A folder with such a file below it stays, together with the folders that lead to the file. They are marked as gone from the cloud, except the folders of an import and those that a pending move has yet to bring there. Every other row below the folder goes. An unreported edit of a file below the folder gets a failed upload, so that it can be opened and retried.

	 When only folders hold content of their own, which earlier versions could make out of files, nothing is removed and no folder stays marked.

	 Throws `fileHasUnsyncedEdits` when the files can't be listed or one was saved only during the removal. No row is changed then, but the files before it can be gone already.
	 */
	func removeVanishedItem(withID id: Int64) throws -> VanishedItemRemoval
	/// Removes the files of every item under every name, except those that may hold an edit that was never reported and the cached file of an item with an upload task record, which the upload sends. Leaves out items that never reached the cloud and items whose files can't all be listed. A file that can't be removed doesn't end the removal of the others.
	func clearCache() throws
	/// The size of the files with an entry that `clearCache()` would remove.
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

struct FilePreparation {
	/// Whether the URL got a clone of the main file.
	var wasCloned = false
	/// Whether that clone took the place of another version, which an app can still hold. `false` for a clone of the version that was there before or that the item had under its former name, even if the clone's row stays protected.
	var replacedAnotherVersion = false
	/// The record of an edit under another name. Nothing has scheduled its upload yet.
	var registeredUpload: UploadTaskRecord?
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

	/// - Parameter check: Runs once no other coordinated access can change the item anymore. The item stays when it throws.
	func removeItem(at url: URL, check: (URL) throws -> Void) throws {
		try coordinateDeletion(of: url) { url in
			try check(url)
			try url.removeWithImmutableFiles()
		}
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
	private let storageFolder: StorageFolder

	init(database: DatabaseWriter, fileManagerHelper: CachedFileManagerHelper, storageFolder: StorageFolder) {
		self.database = database
		self.fileManagerHelper = fileManagerHelper
		self.storageFolder = storageFolder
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

	func getLocalCachedFileInfo(for id: Int64, at url: URL) throws -> LocalCachedFileInfo? {
		return try database.read { db in
			try Self.fetchCachedFile(for: id, at: url, in: db)
		}
	}

	static func fetchCachedFile(for id: Int64, at url: URL, in db: Database) throws -> LocalCachedFileInfo? {
		if let mainFile = try LocalCachedFileInfo.fetchOne(db, key: id), mainFile.describesFile(at: url) {
			return mainFile
		}
		return try OtherLocalFile.fetchOne(db, key: url.localFileKey(forItemWithID: id))?.cachedFile
	}

	func prepareFile(for id: Int64, at url: URL) throws -> FilePreparation {
		return try database.write { db in
			// Before the registration, because that sees only the edit of a file with an entry. The main file's new entry would also make a file without one look outdated.
			if try Self.fetchCachedFile(for: id, at: url, in: db) == nil, try Self.untrackedFileHoldsEdit(at: url, ofItemWithID: id, in: db) {
				try Self.trackWaitingEdit(at: url, ofItemWithID: id, db)
			}
			let registeredUpload = try UploadTaskDBManager.registerWaitingEdit(forItemWithID: id, besides: url, in: db)?.taskRecord
			var preparation = try Self.cloneMainFile(ofItemWithID: id, to: url, db)
			preparation.registeredUpload = registeredUpload
			return preparation
		}
	}

	/// Clones nothing if there is no main file, or if the file at the URL has to stay or already is the latest version.
	private static func cloneMainFile(ofItemWithID id: Int64, to url: URL, _ db: Database) throws -> FilePreparation {
		guard var mainFile = try LocalCachedFileInfo.fetchOne(db, key: id), !mainFile.describesFile(at: url), FileManager.default.fileExists(atPath: mainFile.localURL.path) else {
			return FilePreparation()
		}
		// Before the copy, so that a save in between makes the clone outdated.
		let mainGeneration = try mainFile.localURL.generationIdentifier()
		let key = url.localFileKey(forItemWithID: id)
		let otherFile = try OtherLocalFile.fetchOne(db, key: key)
		let fileExists = FileManager.default.fileExists(atPath: url.path)
		if fileExists {
			if let mainGeneration = mainGeneration, try url.generationIdentifier() == mainGeneration {
				// On a volume that ignores case, both spellings lead to the same file.
				mainFile.localURL = url
				// The start of the access didn't find the entry under this spelling.
				mainFile.protection = mainFile.protection.assumingUnrecordedAccess()
				try mainFile.update(db)
				try OtherLocalFile.deleteOne(db, key: key)
				return FilePreparation()
			}
			guard try !holdsEdit(at: url, describedBy: otherFile, ofItemWithID: id, db), otherFile?.isClone(of: mainGeneration) != true else {
				return FilePreparation()
			}
		}
		var clonedFile = mainFile
		if try UploadTaskRecord.exists(db, key: id) || mainFile.holdsUnreportedEdit(at: mainFile.localURL) {
			// The main file can hold an edit that isn't in the cloud yet. The clone gets the version once the upload finished.
			clonedFile.lastModifiedDate = nil
			clonedFile.contentHash = nil
			clonedFile.downloadedContentHash = nil
		}
		clonedFile.localURL = url
		clonedFile.localLastModifiedDate = Date()
		let replacedAnotherVersion: Bool
		var keptProtection = mainFile.protectionUnderNewName
		if let otherFile = otherFile {
			// Compares only the entries. `OtherLocalFile.holdsSameCloudVersion(as:)` also goes by `copiedGeneration`, but the main file can have changed since an existing clone was made.
			replacedAnotherVersion = !otherFile.cachedFile.holdsSameCloudVersion(as: clonedFile)
			// The accesses to the main file say nothing about the apps that hold the file under this name.
			keptProtection = otherFile.cachedFile.protection
		} else if let evictedVersion = try EvictedVersion.fetchOne(db, key: key) {
			let isSameVersion = evictedVersion.lastModifiedDate.isSameCloudVersion(as: clonedFile.lastModifiedDate)
			replacedAnotherVersion = !isSameVersion
			if isSameVersion {
				// The hash can belong to later contents than the date, see `cacheDownloadedFileInfo`. With it, an edit of the evicted version would replace them.
				clonedFile.downloadedContentHash = clonedFile.contentHash ?? clonedFile.downloadedContentHash
				clonedFile.contentHash = nil
			}
		} else {
			// Nothing tells which version a file without an entry held.
			replacedAnotherVersion = fileExists
		}
		clonedFile.protection = replacedAnotherVersion ? .full : keptProtection
		try publishClone(of: mainFile.localURL, as: clonedFile, copiedGeneration: mainGeneration, db)
		return FilePreparation(wasCloned: true, replacedAnotherVersion: replacedAnotherVersion)
	}

	private static func publishClone(of sourceURL: URL, as clonedFile: LocalCachedFileInfo, copiedGeneration: Data?, _ db: Database) throws {
		let scratchFolder = try AppTemporaryDirectory.makeScratchFolder()
		defer { AppTemporaryDirectory.removeScratchFolder(scratchFolder) }
		let cloneURL = scratchFolder.appendingPathComponent(clonedFile.localURL.lastPathComponent)
		try FileManager.default.copyItem(at: sourceURL, to: cloneURL)
		// Without the full version, the source is immutable. An immutable copy could not be moved.
		try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: cloneURL.path)
		var clonedFile = clonedFile
		// The published file keeps the identifier that it has here.
		clonedFile.generationIdentifier = try cloneURL.generationIdentifier()
		if clonedFile.contentHash == nil, clonedFile.downloadedContentHash == nil {
			clonedFile.downloadedContentHash = try cloneURL.computeContentHash()
		}
		try OtherLocalFile(cachedFile: clonedFile, copiedGeneration: copiedGeneration).save(db)
		try EvictedVersion.deleteOne(db, key: clonedFile.localURL.localFileKey(forItemWithID: clonedFile.correspondingItem))
		// Last, so that a failure rolls the rows back.
		try publish(cloneURL, at: clonedFile.localURL)
	}

	/// Moves the file to the URL. It takes the place of the file there, also of an immutable one.
	static func publish(_ fileURL: URL, at url: URL) throws {
		guard FileManager.default.fileExists(atPath: url.path) else {
			try url.createItemFolder()
			return try FileManager.default.moveItem(at: fileURL, to: url)
		}
		let isImmutable = try FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool ?? false
		try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
		do {
			_ = try FileManager.default.replaceItemAt(url, withItemAt: fileURL, options: .usingNewMetadataOnly)
		} catch {
			if isImmutable {
				try? FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
			}
			throw error
		}
	}

	/// - Parameter otherFile: The file's row in `otherLocalFiles`. `nil` if the file has no row in either table.
	private static func holdsEdit(at url: URL, describedBy otherFile: OtherLocalFile?, ofItemWithID id: Int64, _ db: Database) throws -> Bool {
		guard let otherFile = otherFile else {
			return try untrackedFileHoldsEdit(at: url, ofItemWithID: id, in: db)
		}
		return try otherFile.cachedFile.holdsUnreportedEdit(at: url)
	}

	func isLatestLocalVersion(for id: Int64, at url: URL) throws -> Bool {
		return try database.read { db in
			let mainFile = try LocalCachedFileInfo.fetchOne(db, key: id)
			if let mainFile = mainFile, mainFile.describesFile(at: url) {
				return true
			}
			let otherFile = try OtherLocalFile.fetchOne(db, key: url.localFileKey(forItemWithID: id))
			if try Self.holdsEdit(at: url, describedBy: otherFile, ofItemWithID: id, db) {
				return true
			}
			return try otherFile?.isClone(of: mainFile?.localURL.generationIdentifier()) ?? false
		}
	}

	func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws {
		try database.write { db in
			try Self.makeMain(Self.makeLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate), in: db)
		}
	}

	/// Makes the file the one that the item's `cachedFiles` row describes. The entry of the file that the row described before moves to `otherLocalFiles`, so an edit of that file stays recognizable.
	static func makeMain(_ cachedFile: LocalCachedFileInfo, in db: Database) throws {
		let id = cachedFile.correspondingItem
		if let previousFile = try LocalCachedFileInfo.fetchOne(db, key: id), !previousFile.describesFile(at: cachedFile.localURL) {
			try OtherLocalFile(cachedFile: previousFile).save(db)
		}
		try OtherLocalFile.deleteOne(db, key: cachedFile.localURL.localFileKey(forItemWithID: id))
		try cachedFile.save(db)
	}

	/// Marks the file's row, because nothing else tells that the edit waits. The row can already hold the identifier of the save, and the file would then look unedited. The row keeps its `protection`, which has to be judged before, because the file can lose the time of the save while it waits.
	static func trackWaitingEdit(at localURL: URL, ofItemWithID id: Int64, _ db: Database) throws {
		if var otherFile = try OtherLocalFile.fetchOne(db, key: localURL.localFileKey(forItemWithID: id)) {
			guard try otherFile.cachedFile.unreportedEditDate(ofFileAt: localURL) == nil else {
				return
			}
			otherFile.cachedFile.generationIdentifier = LocalCachedFileInfo.unknownGeneration
			try otherFile.update(db)
		} else {
			let cachedFile = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: id, localLastModifiedDate: Date(), localURL: localURL, generationIdentifier: LocalCachedFileInfo.unknownGeneration)
			try OtherLocalFile(cachedFile: cachedFile).insert(db)
		}
	}

	static func cachedFileExists(forItemWithID id: Int64, _ db: Database) throws -> Bool {
		guard let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id) else {
			return false
		}
		return FileManager.default.fileExists(atPath: cachedFile.localURL.path)
	}

	/// The file's current contents become those that a later change is measured against.
	static func makeLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> LocalCachedFileInfo {
		// First, so that a save in between still counts as an edit.
		let generationIdentifier = try localURL.generationIdentifier()
		return LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: id, localLastModifiedDate: Date(), localURL: localURL, generationIdentifier: generationIdentifier)
	}

	/// Like `makeLocalFileInfo(for:localURL:lastModifiedDate:)`, for a file whose upload is being recorded.
	static func makeEditedFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> LocalCachedFileInfo {
		var cachedFile = try makeLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate)
		cachedFile.markAsMappedEditIfNeeded()
		return cachedFile
	}

	/// Makes the downloaded file the item's cached file. Call it before the file is published, because it looks at the file that the download replaces. The published file keeps the generation identifier that it has at `downloadedFileURL`.
	///
	/// - Returns: Whether the file takes the place of another version, which an app can still hold.
	static func cacheDownloadedFileInfo(of taskRecord: DownloadTaskRecord, downloadedFileURL: URL, lastModifiedDate: Date?, contentHash: String?, in db: Database) throws -> Bool {
		let generationIdentifier = try downloadedFileURL.generationIdentifier()
		let id = taskRecord.correspondingItem
		let localFileKey = taskRecord.localURL.localFileKey(forItemWithID: id)
		let mainFile = try LocalCachedFileInfo.fetchOne(db, key: id)
		let replacedAnotherVersion: Bool
		var keptProtection = mainFile?.protectionUnderNewName ?? .none
		var isVersionUnknown = false
		if let previousFile = try fetchCachedFile(for: id, at: taskRecord.localURL, in: db) {
			isVersionUnknown = previousFile.holdsUnknownVersion(withHash: contentHash, lastModifiedDate: lastModifiedDate)
			replacedAnotherVersion = !isVersionUnknown && !previousFile.holdsContents(withHash: contentHash)
			// A download of the same contents changes nothing for an app that still holds an older version.
			keptProtection = previousFile.protection
		} else if FileManager.default.fileExists(atPath: taskRecord.localURL.path) {
			// Nothing tells which version the file held.
			replacedAnotherVersion = true
		} else if let evictedVersion = try EvictedVersion.fetchOne(db, key: localFileKey) {
			// A provider can read the date before a change and the contents after it. With the hash of those contents, an edit of the evicted version would replace them.
			isVersionUnknown = evictedVersion.lastModifiedDate.isSameCloudVersion(as: lastModifiedDate)
			replacedAnotherVersion = !isVersionUnknown
		} else if let mainFile = mainFile {
			replacedAnotherVersion = !mainFile.holdsContents(withHash: contentHash)
		} else {
			replacedAnotherVersion = false
		}
		var cachedFile = LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: id, localLastModifiedDate: Date(), localURL: taskRecord.localURL, contentHash: isVersionUnknown ? nil : contentHash, downloadedContentHash: isVersionUnknown ? contentHash : nil, generationIdentifier: generationIdentifier)
		cachedFile.protection = replacedAnotherVersion ? .full : keptProtection
		try makeMain(cachedFile, in: db)
		try EvictedVersion.deleteOne(db, key: localFileKey)
		return replacedAnotherVersion
	}

	/// Whether the item's file at `url` holds an edit, although no row of `cachedFiles` or `otherLocalFiles` describes it. Any other file is an older version or was left by a save that never finished, and may be replaced or removed.
	static func untrackedFileHoldsEdit(at url: URL, ofItemWithID id: Int64, in db: Database) throws -> Bool {
		guard let modificationDate = try LocalCachedFileInfo.modificationDate(ofFileAt: url) else {
			return false
		}
		// After an eviction, a file is back because an app saved it, or because the extension ended between publishing a file and storing its entry. Nothing tells the two apart, so it counts as a save.
		if try EvictedVersion.exists(db, key: url.localFileKey(forItemWithID: id)) {
			return true
		}
		// The contents of a save that never finished can be incomplete.
		guard try !isUnfinishedSave(at: url, ofItemWithID: id, db) else {
			return false
		}
		guard let cachedFile = try LocalCachedFileInfo.fetchOne(db, key: id) else {
			// Version 3.3.0 stored the record of a save before the entry of its file, so with a record and no entry, any of the files can be that save.
			return try UploadTaskRecord.exists(db, key: id) || !EvictedVersion.filter(EvictedVersion.Columns.correspondingItem == id).isEmpty(db)
		}
		return cachedFile.wasCached(before: modificationDate)
	}

	/// A document can have such a name as well.
	private static func isUnfinishedSave(at url: URL, ofItemWithID id: Int64, _ db: Database) throws -> Bool {
		guard url.isTemporaryFileOfASave else {
			return false
		}
		return try ItemMetadata.fetchOne(db, key: id)?.name.nfcNormalized() != url.nfcFileName
	}

	func recordStartOfAccess(toFileOf id: Int64, at url: URL) throws {
		try database.write { db in
			try Self.judgeUnreportedEdits(ofItemsWithIDs: [id], in: db)
			try Self.assumeUnrecordedAccess(toFileOf: id, at: url, db)
		}
	}

	func recordAccess(_ kind: FileAccessKind, toFileOf id: Int64, at url: URL, hasReplacedAnotherVersion: Bool, saveDelayLimit: TimeInterval) throws {
		try database.write { db in
			try Self.updateCachedFile(for: id, at: url, db) { try $0.recordAccess(kind, at: url, hasReplacedAnotherVersion: hasReplacedAnotherVersion, saveDelayLimit: saveDelayLimit) }
		}
	}

	func recordFailedAccess(toFileOf id: Int64, at url: URL) throws {
		try database.write { db in
			try Self.assumeUnrecordedAccess(toFileOf: id, at: url, db)
		}
	}

	private static func assumeUnrecordedAccess(toFileOf id: Int64, at url: URL, _ db: Database) throws {
		try updateCachedFile(for: id, at: url, db) { $0.protection = $0.protection.assumingUnrecordedAccess() }
	}

	func recordReportedSave(of id: Int64, at url: URL, savedAt: Date) throws {
		try database.write { db in
			try Self.updateCachedFile(for: id, at: url, db) { $0.judgeSave(at: savedAt) }
		}
	}

	func judgeUnreportedEdits(ofItemWithID id: Int64) throws {
		try database.write { db in
			try Self.judgeUnreportedEdits(ofItemsWithIDs: [id], in: db)
		}
	}

	/// Leaves out a file that can't be read. Call it before anything that registers an edit or lets it wait, because the file can lose the time of the save.
	static func judgeUnreportedEdits(ofItemsWithIDs ids: [Int64], in db: Database) throws {
		try forEachChunk(of: ids) { ids in
			for entry in try fetchEntries(ofItemsWithIDs: ids, db) where entry.protectSavesBefore != nil {
				// Before the look for the edit, because a save in between would make the edit that it finds count as later than it was.
				let savedAt = entry.localURL.getSaveDate()
				guard UploadTaskDBManager.unreportedEditDate(of: entry) != nil else {
					continue
				}
				try updateCachedFile(for: entry.correspondingItem, at: entry.localURL, db) { $0.judgeSave(at: savedAt) }
			}
		}
	}

	/// Writes nothing if there is no such entry or `modify` leaves it as it is.
	private static func updateCachedFile(for id: Int64, at url: URL, _ db: Database, _ modify: (inout LocalCachedFileInfo) throws -> Void) throws {
		if var mainFile = try LocalCachedFileInfo.fetchOne(db, key: id), mainFile.describesFile(at: url) {
			_ = try mainFile.updateChanges(db, modify: modify)
		} else if var otherFile = try OtherLocalFile.fetchOne(db, key: url.localFileKey(forItemWithID: id)) {
			_ = try otherFile.updateChanges(db) { try modify(&$0.cachedFile) }
		}
	}

	func getIDsOfItemsThatMayHoldUnreportedEdit(among ids: [Int64]) throws -> Set<Int64> {
		let entries = try database.read { try Self.fetchEntries(ofItemsWithIDs: ids, $0) }
		return Set(entries.filter(\.mayHoldUnreportedEdit).map(\.correspondingItem))
	}

	func removeCachedFile(for id: Int64) throws {
		try trackFilesOnDisk(ofItemsWithIDs: [id])
		try database.write { db in
			guard try UploadTaskRecord.fetchOne(db, key: id) == nil else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			try evictAllFiles(ofItemWithID: id, db)
		}
	}

	func evictCachedFile(for id: Int64) throws {
		try trackFilesOnDisk(ofItemsWithIDs: [id])
		try database.write { db in
			guard try !Self.fetchEntries(ofItemsWithIDs: [id], db).isEmpty else {
				return
			}
			// A package file gets no upload task until its folder exists in the cloud.
			guard try !UploadTaskRecord.exists(db, key: id), try ItemMetadata.fetchOne(db, key: id)?.isPlaceholderItem == false else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			try evictAllFiles(ofItemWithID: id, db)
		}
	}

	private func evictAllFiles(ofItemWithID id: Int64, _ db: Database) throws {
		let entries = try Self.fetchEntries(ofItemsWithIDs: [id], db)
		guard !entries.contains(where: \.mayHoldUnreportedEdit) else {
			throw CachedFileManagerError.fileHasUnsyncedEdits
		}
		for entry in entries {
			try evict(entry, db)
		}
	}

	private func evict(_ entry: LocalCachedFileInfo, _ db: Database) throws {
		let id = entry.correspondingItem
		if entry.generationIdentifier != LocalCachedFileInfo.unfinishedSave {
			// Between two versions, nothing tells which one an app still holds.
			try EvictedVersion(correspondingItem: id, name: entry.localURL.nfcFileName, lastModifiedDate: entry.replacedAnotherVersion ? nil : entry.lastModifiedDate).save(db)
		}
		if let mainFile = try LocalCachedFileInfo.fetchOne(db, key: id), mainFile.describesFile(at: entry.localURL) {
			try mainFile.delete(db)
		} else {
			try OtherLocalFile.deleteOne(db, key: entry.localURL.localFileKey(forItemWithID: id))
		}
		try removeFile(of: entry)
	}

	/// Returns the items' files under every name. The main files come last, so that a removal that is interrupted leaves no item without its latest version while older ones remain.
	static func fetchEntries(ofItemsWithIDs ids: [Int64], _ db: Database) throws -> [LocalCachedFileInfo] {
		return try OtherLocalFile.filter(ids.contains(OtherLocalFile.Columns.correspondingItem)).fetchAll(db).map(\.cachedFile) + LocalCachedFileInfo.filter(keys: ids).fetchAll(db)
	}

	/// Like `fetchEntries(ofItemsWithIDs:_:)`, for the item and everything below it. Binds only one parameter, because a subtree can exceed SQLite's limit.
	fileprivate static func fetchEntries(ofSubtreeWithRootID rootID: Int64, _ db: Database) throws -> [LocalCachedFileInfo] {
		return try [OtherLocalFile.databaseTableName, LocalCachedFileInfo.databaseTableName].flatMap { table in
			try LocalCachedFileInfo.fetchAll(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT * FROM \(table) WHERE correspondingItem IN (SELECT id FROM subtree)
			""", arguments: [rootID])
		}
	}

	/// Without a look at the disk, an edit that has no entry yet would go with its item.
	private func trackFilesOnDisk(ofSubtreeWithRootID rootID: Int64) throws {
		let ids = try database.read { db in
			try Int64.fetchAll(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT correspondingItem FROM (\(Self.itemsWithLocalFiles)) WHERE correspondingItem IN (SELECT id FROM subtree)
			""", arguments: [rootID])
		}
		do {
			try trackFilesOnDisk(ofItemsWithIDs: ids)
		} catch let error where !(error is DatabaseError) {
			DDLogError("Looking for unsent edits in and below item \(rootID) failed with \(error)")
			throw CachedFileManagerError.fileHasUnsyncedEdits
		}
	}

	/// The files go last, so that a refused row removal costs none of them. When a file cannot be removed, the rows stay, and the next call skips the files that are already gone.
	func removeContents(ofFolderWithID id: Int64) throws {
		try trackFilesOnDisk(ofSubtreeWithRootID: id)
		try database.write { db in
			let hasUnsyncedEdits = try Bool.fetchOne(db, sql: """
			\(ItemMetadata.withSubtree)
			SELECT EXISTS (SELECT 1 FROM uploadTasks WHERE correspondingItem IN (SELECT id FROM subtree))
			""", arguments: [id]) ?? false
			guard !hasUnsyncedEdits else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			let entries = try Self.fetchEntries(ofSubtreeWithRootID: id, db)
			guard try !entries.contains(where: { try $0.mayHoldUnreportedEdit(at: $0.localURL) }) else {
				throw CachedFileManagerError.fileHasUnsyncedEdits
			}
			// Before the item rows, because `cachedFiles` has no cascade and refuses the removal of a row it references. The folder's own rows in `otherLocalFiles` have to go here as well, because the folder's item row stays and no cascade takes them along.
			for table in [LocalCachedFileInfo.databaseTableName, OtherLocalFile.databaseTableName] {
				try db.execute(sql: """
				\(ItemMetadata.withSubtree)
				DELETE FROM \(table) WHERE correspondingItem IN (SELECT id FROM subtree)
				""", arguments: [id])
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

	/// Every row of `cachedFiles` goes before the first item row, because the `parentID` cascade of an item row reaches those of later chunks, and `cachedFiles` refuses the removal of a row it references. The files go last, as in `removeContents(ofFolderWithID:)`.
	func removeVanishedItem(withID id: Int64) throws -> VanishedItemRemoval {
		try trackFilesOnDisk(ofSubtreeWithRootID: id)
		return try database.write { db in
			let subtree = try VanishedSubtree(rootID: id, db)
			try Self.judgeUnreportedEdits(ofItemsWithIDs: Array(subtree.keptIDs), in: db)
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
		for item in subtree.items where item.type != .folder && !item.isPlaceholderItem && subtree.keptIDs.contains(item.id) {
			if let status = subtree.uploadStatuses[item.id] {
				_ = try ItemMetadata
					.filter(key: item.id)
					.filter(ItemMetadata.Columns.statusCode != status)
					.updateAll(db, ItemMetadata.Columns.statusCode.set(to: status))
			} else {
				// Without a `savedFileURL`, the record goes to the edit that was saved first, whatever the name of its file.
				try UploadTaskDBManager.recordFailure(forItemWithID: item.id, savedFileURL: nil, error: NSFileProviderError(.noSuchItem) as NSError, in: db)
			}
		}
	}

	/// SQLite limits how many parameters one statement binds.
	static func forEachChunk(of ids: [Int64], _ body: ([Int64]) throws -> Void) throws {
		let chunkSize = 500
		for start in stride(from: 0, to: ids.count, by: chunkSize) {
			try body(Array(ids[start ..< min(start + chunkSize, ids.count)]))
		}
	}

	func clearCache() throws {
		let unreadableIDs = try trackFilesOnDiskOfAllItems()
		try database.write { db in
			// Leaves out an item whose files can't all be listed. Once its main file is evicted, an older version without an entry would count as an edit.
			let entries = try fetchEvictableEntries(db).filter { !unreadableIDs.contains($0.correspondingItem) }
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

	/// Leaves out the main files of pending uploads and every file of an item that never reached the cloud. Such an item can lack an upload task, because a package file gets none until its folder exists in the cloud, and its cached bytes can be the only copy the user has left. The main files come last, as in `fetchEntries(ofItemsWithIDs:_:)`.
	private func fetchEntriesStoredInTheCloud(_ db: Database) throws -> [LocalCachedFileInfo] {
		let isStoredInTheCloud = "correspondingItem NOT IN (SELECT id FROM \(ItemMetadata.databaseTableName) WHERE isPlaceholderItem)"
		return try LocalCachedFileInfo.fetchAll(db, sql: """
		SELECT * FROM \(OtherLocalFile.databaseTableName) WHERE \(isStoredInTheCloud)
		""") + LocalCachedFileInfo.fetchAll(db, sql: """
		SELECT * FROM \(LocalCachedFileInfo.databaseTableName) WHERE \(isStoredInTheCloud)
		AND correspondingItem NOT IN (SELECT correspondingItem FROM \(UploadTaskRecord.databaseTableName))
		""")
	}
}

// MARK: - Files on Disk

extension CachedFileDBManager {
	/// Includes the items with an upload task record, because version 3.3.0 could be ended between storing the record of a save and the entry of its file.
	private static let itemsWithLocalFiles = """
	SELECT correspondingItem FROM \(LocalCachedFileInfo.databaseTableName)
	UNION SELECT correspondingItem FROM \(OtherLocalFile.databaseTableName)
	UNION SELECT correspondingItem FROM \(EvictedVersion.databaseTableName)
	UNION SELECT correspondingItem FROM \(UploadTaskRecord.databaseTableName)
	"""

	@discardableResult
	func trackFilesOnDisk() throws -> Set<Int64> {
		let ids = try removeFoldersWithoutItem()
		let idsWithLocalFiles = try database.read { try Int64.fetchSet($0, sql: Self.itemsWithLocalFiles) }
		return try trackReadableFiles(ofItemsWithIDs: ids.filter(idsWithLocalFiles.contains))
	}

	/// Unlike `trackFilesOnDisk()`, this also finds a file whose first download was interrupted before anything recorded it. Reads the folder of every item that the system ever showed.
	@discardableResult
	func trackFilesOnDiskOfAllItems() throws -> Set<Int64> {
		return try trackReadableFiles(ofItemsWithIDs: removeFoldersWithoutItem())
	}

	/// Like `trackFilesOnDisk()`, but covers exactly the given items, removes nothing, and throws if a folder of theirs, or a file without an entry, can't be read.
	func trackFilesOnDisk(ofItemsWithIDs ids: [Int64]) throws {
		try trackFiles(ofItemsWithIDs: ids) { _, error in throw error }
	}

	func trackFilesOnDisk(ofEvictedItemsAmongIDs ids: [Int64]) throws {
		let evictedIDs = try database.read { db in
			let evictedIDs = try EvictedVersion.filter(ids.contains(EvictedVersion.Columns.correspondingItem)).select(EvictedVersion.Columns.correspondingItem, as: Int64.self).fetchSet(db)
			return try evictedIDs.subtracting(Self.fetchEntries(ofItemsWithIDs: Array(evictedIDs), db).map(\.correspondingItem))
		}
		try trackFilesOnDisk(ofItemsWithIDs: Array(evictedIDs))
	}

	private func trackReadableFiles(ofItemsWithIDs ids: [Int64]) throws -> Set<Int64> {
		var unreadableIDs = Set<Int64>()
		try trackFiles(ofItemsWithIDs: ids) { id, error in
			DDLogError("Tracking the local files of item \(id) failed with \(error)")
			unreadableIDs.insert(id)
		}
		return unreadableIDs
	}

	/// Returns the IDs of the folders that belong to an item.
	private func removeFoldersWithoutItem() throws -> [Int64] {
		// Before the items, because a new item gets its row before its folder.
		let ids = try storageFolder.getIDsOfItemFolders()
		let existingIDs = try database.read { db in
			var existingIDs = Set<Int64>()
			try Self.forEachChunk(of: ids) { try existingIDs.formUnion(ItemMetadata.filter(keys: $0).selectPrimaryKey(as: Int64.self).fetchSet(db)) }
			return existingIDs
		}
		for id in ids where !existingIDs.contains(id) {
			do {
				try storageFolder.removeFolder(ofItemWithID: id, coordinatedBy: nil)
			} catch {
				DDLogError("Removing the folder of the former item \(id) failed with \(error)")
			}
		}
		return ids.filter(existingIDs.contains)
	}

	/// - Parameter onFailure: Receives each error of a file or folder with the item's ID. An error that it throws ends the call.
	private func trackFiles(ofItemsWithIDs ids: [Int64], onFailure: (Int64, Error) throws -> Void) throws {
		try Self.forEachChunk(of: ids) { ids in
			let entries = try database.read { db in
				try Self.fetchEntries(ofItemsWithIDs: ids, db)
			}
			// Outside of the write, because it can take a while.
			let untrackedFiles = try findUntrackedFiles(ofItemsWithIDs: ids, besides: entries, onFailure: onFailure)
			// Skips a file that can't be read. Its entry stays as it is, and no clean-up takes the file, because each one checks it again.
			let newIdentifiers = entries.compactMap { entry in
				(try? entry.findNewGenerationIdentifier()).map { (entry: entry, generationIdentifier: $0) }
			}
			guard !untrackedFiles.isEmpty || !newIdentifiers.isEmpty else {
				return
			}
			try database.write { db in
				for (id, url) in untrackedFiles {
					try Self.reportFileErrors(ofItemWithID: id, to: onFailure) { try Self.trackFile(at: url, ofItemWithID: id, db) }
				}
				for (entry, generationIdentifier) in newIdentifiers {
					try Self.store(generationIdentifier, in: entry, db)
				}
			}
		}
	}

	/// Leaves out an entry that changed since it was read, because the identifier can belong to other contents than the entry describes now.
	private static func store(_ generationIdentifier: Data, in entry: LocalCachedFileInfo, _ db: Database) throws {
		let id = entry.correspondingItem
		if var mainFile = try LocalCachedFileInfo.fetchOne(db, key: id), mainFile.databaseEquals(entry) {
			mainFile.generationIdentifier = generationIdentifier
			try mainFile.update(db)
		} else if var otherFile = try OtherLocalFile.fetchOne(db, key: entry.localURL.localFileKey(forItemWithID: id)), otherFile.cachedFile.databaseEquals(entry) {
			otherFile.cachedFile.generationIdentifier = generationIdentifier
			try otherFile.update(db)
		}
	}

	private func findUntrackedFiles(ofItemsWithIDs ids: [Int64], besides entries: [LocalCachedFileInfo], onFailure: (Int64, Error) throws -> Void) throws -> [(id: Int64, url: URL)] {
		let namesByID = Dictionary(grouping: entries, by: \.correspondingItem).mapValues { Set($0.map(\.localURL.nfcFileName)) }
		var untrackedFiles = [(id: Int64, url: URL)]()
		for id in ids {
			try autoreleasepool {
				do {
					untrackedFiles += try storageFolder.getFileURLs(ofItemWithID: id, besides: namesByID[id] ?? []).map { (id, $0) }
				} catch {
					try onFailure(id, error)
				}
			}
		}
		return untrackedFiles
	}

	/// An error of the database still ends the write.
	private static func reportFileErrors(ofItemWithID id: Int64, to onFailure: (Int64, Error) throws -> Void, _ body: () throws -> Void) throws {
		do {
			try body()
		} catch let error where !(error is DatabaseError) {
			try onFailure(id, error)
		}
	}

	/// Checks everything again, because the file was found before the write.
	private static func trackFile(at url: URL, ofItemWithID id: Int64, _ db: Database) throws {
		var cachedFile = try makeLocalFileInfo(for: id, localURL: url, lastModifiedDate: nil)
		guard try LocalCachedFileInfo.modificationDate(ofFileAt: url) != nil,
		      try !ItemMetadata.filter(key: id).filter(!ItemMetadata.Columns.isPlaceholderItem).isEmpty(db),
		      try !OtherLocalFile.exists(db, key: url.localFileKey(forItemWithID: id)),
		      try LocalCachedFileInfo.fetchOne(db, key: id)?.leadsToFile(of: cachedFile) != true
		else {
			return
		}
		if try untrackedFileHoldsEdit(at: url, ofItemWithID: id, in: db) {
			try trackWaitingEdit(at: url, ofItemWithID: id, db)
		} else {
			if try isUnfinishedSave(at: url, ofItemWithID: id, db) {
				cachedFile.generationIdentifier = LocalCachedFileInfo.unfinishedSave
			}
			try OtherLocalFile(cachedFile: cachedFile).insert(db)
		}
	}
}

private extension LocalCachedFileInfo {
	/// `false` if the hash of the file is unknown.
	func holdsContents(withHash contentHash: String?) -> Bool {
		return self.contentHash != nil && self.contentHash == contentHash
	}

	/// Whether the file holds the contents and date of a download, although nothing tells which cloud version they are.
	func holdsUnknownVersion(withHash contentHash: String?, lastModifiedDate: Date?) -> Bool {
		return self.contentHash == nil && contentHash != nil && downloadedContentHash == contentHash && isCurrentVersion(lastModifiedDateInCloud: lastModifiedDate)
	}

	/// Also `true` for another spelling of the entry's name on a volume that ignores case.
	func leadsToFile(of other: LocalCachedFileInfo) throws -> Bool {
		if describesFile(at: other.localURL) {
			return true
		}
		return try other.generationIdentifier != nil && localURL.generationIdentifier() == other.generationIdentifier
	}

	/// Returns `nil` if the entry's identifier is up to date or `unfinishedSave`, if the file may hold an edit, or if the file has no identifier.
	func findNewGenerationIdentifier() throws -> Data? {
		// First, so that a save in between still counts as an edit.
		guard generationIdentifier != Self.unfinishedSave, let currentGeneration = try localURL.generationIdentifier(), currentGeneration != generationIdentifier, try state(ofFileAt: localURL) == .unedited else {
			return nil
		}
		return currentGeneration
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
	/// The files under every name.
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
		let entries = try CachedFileDBManager.fetchEntries(ofSubtreeWithRootID: rootID, db)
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
