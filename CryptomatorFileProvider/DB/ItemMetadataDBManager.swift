//
//  ItemMetadataDBManager.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 24.06.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import FileProvider
import Foundation
import GRDB

protocol ItemMetadataManager: Sendable {
	/// Never takes over a row by case.
	func cacheMetadata(_ metadata: ItemMetadata) throws
	/// - Parameter mayReturnLostFolders: Whether a listed folder stops being lost. An older listing can still contain a folder that a newer one no longer found, so only the scan that owns the folder may do that, see `FolderScans`.
	func cacheListedMetadata(_ metadataList: [ItemMetadata], caseMatching: CaseMatching, mayReturnLostFolders: Bool) throws -> ListingCacheResult
	/// Resolves the cloud path by walking the `parentID` chain to root.
	func getCloudPath(for id: Int64) throws -> CloudPath
	/// Reads the rows and the pending moves in one transaction. Throws `itemNotFound` for a missing row, and `unresolvableParentChain` for a cycle or a missing parent, unless a pending move starts in that parent.
	func getCloudPosition(ofItemWithID id: Int64) throws -> CloudPosition
	/// - Parameter targetPlace: Where a new move takes the item. Its folder counts as a folder above the item, together with every folder above it.
	func getLockScope(ofItemWithID id: Int64, movingTo targetPlace: ItemPlace?) throws -> LockScope
	/// Whether the cloud holds another item under the name in the folder. An item whose move is pending counts where the move starts and not where it goes. A placeholder doesn't count, and a pending deletion makes no difference.
	func isNameHeld(_ name: String, inFolder parentID: Int64, byItemOtherThan id: Int64) throws -> Bool
	/**
	 Returns the item metadata that has the same path.

	 An exactly matching item wins; otherwise the path is case-insensitively checked for equality. A row whose deletion is pending is skipped, and an item that reached the cloud wins over a placeholder of the same name.

	 However, it is stored and returned case-preserving in the database, because this is important for the `VaultDecorator` since the two cleartext paths "/foo" and "/Foo" lead to different ciphertext paths.
	 */
	func getCachedMetadata(for cloudPath: CloudPath) throws -> ItemMetadata?
	/// Looks up the path like `getCachedMetadata(for:)`, but passes over a file of the same name.
	func getCachedFolderMetadata(for cloudPath: CloudPath) throws -> ItemMetadata?
	func getCachedMetadata(for id: Int64) throws -> ItemMetadata?
	/// Returns `nil` for a missing row and for one whose deletion is pending on it or on an ancestor. Reads both in one transaction, so that a deletion finishing in between cannot pass a removed row as visible.
	func getVisibleCachedMetadata(for id: Int64) throws -> ItemMetadata?
	func getPlaceholderMetadata(withParentID parentID: Int64) throws -> [ItemMetadata]
	/// Returns the placeholders that count as being created but have no upload task record, which is why no stuck upload recovery resumes them.
	func getUnfinishedPlaceholdersWithoutUploadTask() throws -> [ItemMetadata]
	/// Returns the folder's children ordered by id, without those whose deletion is pending. `afterID` goes on after a row that an earlier call returned.
	func getVisibleCachedMetadata(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata]
	/// Returns the folder's files that have an upload task record or the entry of a local file under any name, ordered by id, without those whose deletion is pending.
	func getFilesWithLocalContent(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata]
	/// Returns the folder's lost folders ordered by id, without those whose deletion is pending.
	func getFoldersGoneFromTheCloud(withParentID parentID: Int64) throws -> [ItemMetadata]
	/// Whether the item or one of its ancestors is gone from the cloud, see `ItemMetadata.isGoneFromTheCloud`. A missing row is not lost.
	func isLost(itemWithID id: Int64) throws -> Bool
	/// A missing row counts as gone, because the clean-up removes a vanished folder instead of marking it when nothing below it exists on this device alone.
	func isAnyGoneFromTheCloud(itemIDs: [Int64]) throws -> Bool
	/// Returns the children whose name equals one of the names, also by case alone, except those whose own deletion is pending.
	func getCachedMetadata(withParentID parentID: Int64, matching names: [String]) throws -> [ItemMetadata]
	/// Leaves out an item whose move is pending, because the cloud lists it under its new name only once the move ran, and another item must not take over its row by case meanwhile.
	func flagAllItemsAsMaybeOutdated(withParentID parentID: Int64) throws
	/// Returns the flagged children ordered by id. Those that a clean-up leaves in place stay flagged, so a caller goes on after the last id rather than reading from the start again.
	func getMaybeOutdatedItems(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata]
	func removeItemMetadata(with id: Int64) throws
	/// Removes, in one write, those of the files that have neither an upload task record nor the entry of a local file under any name. Doesn't look at the disk. Returns the ids of the removed rows.
	func removeFilesWithoutLocalContent(withIDs ids: [Int64]) throws -> [Int64]
	func getCachedMetadata(forIDs ids: [Int64]) throws -> [ItemMetadata]
	func getIDsOfDescendants(ofFolderWithID id: Int64) throws -> [Int64]
	/// Returns the items that have a `favoriteRank` or `tagData`, except those that a pending deletion hides.
	func getAllCachedMetadataInsideWorkingSet() throws -> [ItemMetadata]
	func setFavoriteRank(to favoriteRank: Int64?, forItemWithID id: Int64) throws
	func setTagData(to tagData: Data?, forItemWithID id: Int64) throws
	func setLastEnumeratedAt(_ date: Date, forItemWithID id: Int64) throws
	/// Changes the name that the item has in the cloud. With a pending move, that is the name at the start of the move, and the row keeps the name that the move gives the item.
	func setCloudName(to name: String, forItemWithID id: Int64) throws
	func clearMaybeOutdatedFlag(forItemWithID id: Int64) throws
	/// Leaves the other columns as they are in the database, because a caller's copy of the row can predate a write that finished meanwhile.
	@discardableResult
	func setStatusCode(to statusCode: ItemStatus, forItemWithID id: Int64, clearingPlaceholderFlag: Bool) throws -> ItemMetadata
}

extension ItemMetadataManager {
	func getLockScope(ofItemWithID id: Int64) throws -> LockScope {
		return try getLockScope(ofItemWithID: id, movingTo: nil)
	}

	@discardableResult
	func setStatusCode(to statusCode: ItemStatus, forItemWithID id: Int64) throws -> ItemMetadata {
		return try setStatusCode(to: statusCode, forItemWithID: id, clearingPlaceholderFlag: false)
	}
}

/// What happens to a listed item when no row matches its name exactly, but an outdated row of its type matches it by case.
enum CaseMatching: Equatable {
	/// Leaves the item uncached, because a later page can still list the row's own item.
	case wait
	/// Lets the item take over the row, unless another row or listed name shares the name by case too. If the listing lacked an item whose lookup failed, a row that can belong to that item is left alone as well.
	case claim(hasItemLookupFailures: Bool)
	/// Gives the item a row of its own.
	case insert

	func allowsClaiming(_ row: ItemMetadata) -> Bool {
		guard case let .claim(hasItemLookupFailures) = self else {
			return false
		}
		return !(hasItemLookupFailures && row.canHaveShortenedName)
	}
}

/// A listed item that waits for a placeholder's creation or for the listing's last page, or that can be an item whose move is pending, is left uncached with a `nil` id.
struct ListingCacheResult {
	/// The placeholders whose creation runs and whose name a listed item shares, also by case alone. Until the creation ends, that item can be the placeholder's own.
	var deferringPlaceholderIDs = Set<Int64>()
	/// The listed items that `CaseMatching.wait` left uncached.
	var waitingMetadata = [ItemMetadata]()
	/// The folders that were lost until this listing.
	var returnedFolderIDs = Set<Int64>()

	mutating func formUnion(_ other: ListingCacheResult) {
		deferringPlaceholderIDs.formUnion(other.deferringPlaceholderIDs)
		waitingMetadata.append(contentsOf: other.waitingMetadata)
		returnedFolderIDs.formUnion(other.returnedFolderIDs)
	}
}

final class ItemMetadataDBManager: ItemMetadataManager {
	private let database: DatabaseWriter

	init(database: DatabaseWriter) {
		self.database = database
	}

	func cacheMetadata(_ metadata: ItemMetadata) throws {
		_ = try cacheListedMetadata([metadata], caseMatching: .insert, mayReturnLostFolders: false)
	}

	func cacheListedMetadata(_ itemMetadataList: [ItemMetadata], caseMatching: CaseMatching, mayReturnLostFolders: Bool) throws -> ListingCacheResult {
		// Sorted because `Dictionary` iteration order is unspecified, and it decides which folder's rows get the lower ids.
		let itemMetadataListByParentID = Dictionary(grouping: itemMetadataList, by: { $0.parentID }).sorted { $0.key < $1.key }
		return try database.write { db in
			var result = ListingCacheResult()
			for (parentID, siblings) in itemMetadataListByParentID {
				try result.formUnion(reconcile(siblings, inFolder: parentID, caseMatching: caseMatching, mayReturnLostFolders: mayReturnLostFolders, database: db))
			}
			return result
		}
	}

	func getCloudPath(for id: Int64) throws -> CloudPath {
		return try database.read { db in
			try resolveCloudPath(for: id, database: db)
		}
	}

	func getCloudPosition(ofItemWithID id: Int64) throws -> CloudPosition {
		return try database.read { db in
			guard let itemMetadata = try getCachedMetadata(for: id, database: db) else {
				throw FileProviderAdapterError.itemNotFound
			}
			let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
			var itemIDs = [id]
			var names = [String]()
			var isBelowPlaceholder = false
			var current = itemMetadata
			while current.id != rootID {
				let moveRecord = try ReparentTaskRecord.fetchOne(db, key: current.id)
				if let sourcePlace = moveRecord?.sourcePlace {
					current.name = sourcePlace.name
					current.parentID = sourcePlace.parentID
				}
				guard !itemIDs.contains(current.parentID) else {
					throw FileProviderAdapterError.unresolvableParentChain
				}
				itemIDs.append(current.parentID)
				guard let parent = try getCachedMetadata(for: current.parentID, database: db) else {
					// The row of a pending move's old parent can be gone, because the moved item's row no longer lies below it.
					guard let moveRecord = moveRecord else {
						throw FileProviderAdapterError.unresolvableParentChain
					}
					return CloudPosition(cloudPath: moveRecord.sourceCloudPath.appendingPathComponents(names.reversed()), itemMetadata: itemMetadata, itemIDs: itemIDs, isBelowPlaceholder: isBelowPlaceholder)
				}
				names.append(current.name)
				isBelowPlaceholder = isBelowPlaceholder || parent.wasNeverCreatedInTheCloud
				current = parent
			}
			return CloudPosition(cloudPath: CloudPath("/").appendingPathComponents(names.reversed()), itemMetadata: itemMetadata, itemIDs: itemIDs, isBelowPlaceholder: isBelowPlaceholder)
		}
	}

	func getLockScope(ofItemWithID id: Int64, movingTo targetPlace: ItemPlace?) throws -> LockScope {
		return try database.read { db in
			// `UNION` drops what was already found, so a cycle ends.
			var folderIDs = try Int64.fetchSet(db, sql: """
			WITH RECURSIVE scope(id) AS (
				SELECT ?
				UNION
				SELECT ?
				UNION
				SELECT m.parentID FROM itemMetadata m JOIN scope s ON m.id = s.id
				UNION
				SELECT r.oldParentID FROM reparentTasks r JOIN scope s ON r.correspondingItem = s.id
			)
			SELECT id FROM scope
			""", arguments: [id, targetPlace?.parentID ?? id])
			folderIDs.remove(id)
			let itemPlaces = try id == NSFileProviderItemIdentifier.rootContainerDatabaseValue ? [] : [
				getCachedMetadata(for: id, database: db)?.place,
				ReparentTaskRecord.fetchOne(db, key: id)?.sourcePlace,
				targetPlace
			].compactMap { $0 }
			return LockScope(itemID: id, itemPlaces: Set(itemPlaces), folderIDs: folderIDs)
		}
	}

	func isNameHeld(_ name: String, inFolder parentID: Int64, byItemOtherThan id: Int64) throws -> Bool {
		return try database.read { db in
			try Self.isNameHeld(name, inFolder: parentID, byItemOtherThan: id, database: db)
		}
	}

	static func isNameHeld(_ name: String, inFolder parentID: Int64, byItemOtherThan id: Int64, database: Database) throws -> Bool {
		let namesakes = try childrenOfFolder(parentID: parentID, matching: [name], includingPendingDeletions: true, database: database)
		if try namesakes.contains(where: { try $0.id != id && !$0.isPlaceholderItem && $0.name == name && !ReparentTaskRecord.exists(database, key: $0.id!) }) {
			return true
		}
		// The cloud still holds an item under its old name until its move ran.
		return try ReparentTaskRecord
			.filter(ReparentTaskRecord.Columns.oldParentID == parentID)
			.fetchAll(database)
			.contains { try $0.correspondingItem != id && $0.sourcePlace.name == name && $0.itemMetadata.fetchOne(database)?.isPlaceholderItem == false }
	}

	func getCachedMetadata(for cloudPath: CloudPath) throws -> ItemMetadata? {
		return try database.read { db in
			try resolveMetadata(for: cloudPath, foldersOnly: false, database: db)
		}
	}

	func getCachedFolderMetadata(for cloudPath: CloudPath) throws -> ItemMetadata? {
		return try database.read { db in
			try resolveMetadata(for: cloudPath, foldersOnly: true, database: db)
		}
	}

	func getCachedMetadata(for identifier: Int64) throws -> ItemMetadata? {
		return try database.read { db in
			return try getCachedMetadata(for: identifier, database: db)
		}
	}

	func getVisibleCachedMetadata(for id: Int64) throws -> ItemMetadata? {
		return try database.read { db in
			guard try !DeletionTaskDBManager.hasPendingDeletion(onItemOrAncestorOf: id, in: db) else {
				return nil
			}
			return try getCachedMetadata(for: id, database: db)
		}
	}

	func getPlaceholderMetadata(withParentID parentID: Int64) throws -> [ItemMetadata] {
		return try database.read { db in
			return try ItemMetadata
				.filter(ItemMetadata.Columns.parentID == parentID && ItemMetadata.Columns.isPlaceholderItem && ItemMetadata.Columns.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue)
				.fetchAll(db)
		}
	}

	func getUnfinishedPlaceholdersWithoutUploadTask() throws -> [ItemMetadata] {
		return try database.read { db in
			return try Self.unfinishedPlaceholdersWithoutUploadTask()
				.fetchAll(db)
		}
	}

	func getVisibleCachedMetadata(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata] {
		return try database.read { db in
			return try Self.visibleChildren(ofFolderWithID: parentID)
				.fetchPage(db, afterID: afterID, limit: limit)
		}
	}

	func getFilesWithLocalContent(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata] {
		return try database.read { db in
			return try Self.visibleChildren(ofFolderWithID: parentID)
				.filter(ItemMetadata.Columns.type == CloudItemType.file)
				.filter(sql: Self.hasLocalContent)
				.fetchPage(db, afterID: afterID, limit: limit)
		}
	}

	private static let hasLocalContent = """
	(EXISTS (SELECT 1 FROM uploadTasks WHERE uploadTasks.correspondingItem = itemMetadata.id)
	OR EXISTS (SELECT 1 FROM cachedFiles WHERE cachedFiles.correspondingItem = itemMetadata.id)
	OR EXISTS (SELECT 1 FROM otherLocalFiles WHERE otherLocalFiles.correspondingItem = itemMetadata.id))
	"""

	func getFoldersGoneFromTheCloud(withParentID parentID: Int64) throws -> [ItemMetadata] {
		return try database.read { db in
			return try Self.visibleChildren(ofFolderWithID: parentID)
				.filter(ItemMetadata.Columns.isGoneFromTheCloud)
				.order(ItemMetadata.Columns.id)
				.fetchAll(db)
		}
	}

	func isLost(itemWithID id: Int64) throws -> Bool {
		return try database.read { db in
			return try Bool.fetchOne(db, sql: """
			\(ItemMetadata.withAncestors)
			SELECT EXISTS (SELECT 1 FROM itemMetadata WHERE isGoneFromTheCloud AND id IN (SELECT id FROM ancestors))
			""", arguments: [id]) ?? false
		}
	}

	func isAnyGoneFromTheCloud(itemIDs: [Int64]) throws -> Bool {
		return try database.read { db in
			let presentItemCount = try ItemMetadata
				.filter(keys: itemIDs)
				.filter(!ItemMetadata.Columns.isGoneFromTheCloud)
				.fetchCount(db)
			return presentItemCount < Set(itemIDs).count
		}
	}

	func getCachedMetadata(withParentID parentID: Int64, matching names: [String]) throws -> [ItemMetadata] {
		return try database.read { db in
			return try Self.childrenOfFolder(parentID: parentID, matching: names, database: db)
		}
	}

	func flagAllItemsAsMaybeOutdated(withParentID parentId: Int64) throws {
		_ = try database.write { db in
			try ItemMetadata
				.filter(ItemMetadata.Columns.parentID == parentId && !ItemMetadata.Columns.isPlaceholderItem)
				.filter(sql: "NOT EXISTS (SELECT 1 FROM reparentTasks WHERE reparentTasks.correspondingItem = itemMetadata.id)")
				.updateAll(db, ItemMetadata.Columns.isMaybeOutdated.set(to: true))
		}
	}

	func getMaybeOutdatedItems(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata] {
		try database.read { db in
			return try ItemMetadata
				.filter(ItemMetadata.Columns.parentID == parentID && ItemMetadata.Columns.isMaybeOutdated)
				.fetchPage(db, afterID: afterID, limit: limit)
		}
	}

	func removeItemMetadata(with identifier: Int64) throws {
		_ = try database.write { db in
			try ItemMetadata.deleteOne(db, key: identifier)
		}
	}

	/// The conditions are checked inside the write, because a save or a retry can register an upload from any thread.
	func removeFilesWithoutLocalContent(withIDs ids: [Int64]) throws -> [Int64] {
		return try database.write { db in
			let removedIDs = try ItemMetadata
				.filter(keys: ids)
				.filter(sql: "NOT \(Self.hasLocalContent)")
				.selectPrimaryKey(as: Int64.self)
				.fetchAll(db)
			try ItemMetadata.filter(keys: removedIDs).deleteAll(db)
			return removedIDs
		}
	}

	func getCachedMetadata(forIDs ids: [Int64]) throws -> [ItemMetadata] {
		try database.read { db in
			return try ItemMetadata.fetchAll(db, keys: ids)
		}
	}

	func getIDsOfDescendants(ofFolderWithID id: Int64) throws -> [Int64] {
		return try database.read { db in
			return try Int64.fetchAll(db, sql: """
			WITH RECURSIVE descendants(id, depth) AS (
				SELECT id, 1 FROM itemMetadata WHERE parentID = ? AND id != parentID
				UNION ALL
				SELECT m.id, d.depth + 1
				FROM itemMetadata m
				JOIN descendants d ON m.parentID = d.id
				WHERE d.depth < \(ItemMetadata.maxSubtreeDepth)
			)
			SELECT DISTINCT id FROM descendants
			""", arguments: [id])
		}
	}

	func getAllCachedMetadataInsideWorkingSet() throws -> [ItemMetadata] {
		return try database.read { db in
			try ItemMetadata.filterWorkingSet().fetchAll(db)
		}
	}

	func setFavoriteRank(to favoriteRank: Int64?, forItemWithID id: Int64) throws {
		try database.write { db in
			try refuseHiddenItem(withID: id, database: db)
			let cachedMetadata = try getCachedMetadata(for: id, database: db)
			cachedMetadata?.favoriteRank = favoriteRank
			try cachedMetadata?.update(db)
		}
	}

	func setTagData(to tagData: Data?, forItemWithID id: Int64) throws {
		try database.write { db in
			try refuseHiddenItem(withID: id, database: db)
			let cachedMetadata = try getCachedMetadata(for: id, database: db)
			cachedMetadata?.tagData = tagData
			try cachedMetadata?.update(db)
		}
	}

	func setLastEnumeratedAt(_ date: Date, forItemWithID id: Int64) throws {
		try database.write { db in
			let cachedMetadata = try getCachedMetadata(for: id, database: db)
			cachedMetadata?.lastEnumeratedAt = date
			try cachedMetadata?.update(db)
		}
	}

	func setCloudName(to name: String, forItemWithID id: Int64) throws {
		try database.write { db in
			guard let cachedMetadata = try getCachedMetadata(for: id, database: db) else {
				throw DBManagerError.missingItemMetadata
			}
			if var moveRecord = try ReparentTaskRecord.fetchOne(db, key: id) {
				moveRecord.setSourceName(to: name)
				try moveRecord.update(db)
			} else {
				cachedMetadata.name = name
				try cachedMetadata.update(db)
			}
		}
	}

	func clearMaybeOutdatedFlag(forItemWithID id: Int64) throws {
		try updateRow(withID: id) { $0.isMaybeOutdated = false }
	}

	@discardableResult
	func setStatusCode(to statusCode: ItemStatus, forItemWithID id: Int64, clearingPlaceholderFlag: Bool) throws -> ItemMetadata {
		try updateRow(withID: id) { cachedMetadata in
			cachedMetadata.statusCode = statusCode
			if clearingPlaceholderFlag {
				cachedMetadata.isPlaceholderItem = false
			}
		}
	}

	@discardableResult
	private func updateRow(withID id: Int64, _ update: (ItemMetadata) -> Void) throws -> ItemMetadata {
		try database.write { db in
			guard let cachedMetadata = try getCachedMetadata(for: id, database: db) else {
				throw DBManagerError.missingItemMetadata
			}
			update(cachedMetadata)
			try cachedMetadata.update(db)
			return cachedMetadata
		}
	}

	private func getCachedMetadata(for id: Int64, database: Database) throws -> ItemMetadata? {
		return try ItemMetadata.fetchOne(database, key: id)
	}

	/// Inside the write, so that a deletion admitted after the caller looked the item up still refuses the change.
	private func refuseHiddenItem(withID id: Int64, database: Database) throws {
		if try DeletionTaskDBManager.hasPendingDeletion(onItemOrAncestorOf: id, in: database) {
			throw NSFileProviderError(.noSuchItem)
		}
	}

	/**
	 Returns the folder's children whose name is one of `names`, exactly or by case alone, ordered by id so that case-only duplicate siblings resolve to a stable row.

	 By default, a row whose deletion is pending is left out, so that neither a path lookup nor the reconciler hands its id to a new item of the same name.

	 Names are matched in Swift rather than SQL: `==` on `String` treats canonically equivalent (NFC/NFD) spellings as equal, whereas SQLite compares bytes and its `NOCASE` collation folds ASCII only. Narrowing this to a `WHERE name = ?` would break that equivalence. Only the matching rows are loaded in full, because the extension's memory doesn't hold all rows of a big folder.
	 */
	static func childrenOfFolder(parentID: Int64, matching names: [String], includingPendingDeletions: Bool = false, database: Database) throws -> [ItemMetadata] {
		let exactNames = Set(names)
		let lowercasedNames = Set(names.map { $0.lowercased() })
		let children = includingPendingDeletions ? children(ofFolderWithID: parentID) : visibleChildren(ofFolderWithID: parentID)
		var matchingIDs = [Int64]()
		let rows = try Row.fetchCursor(database, children.select(ItemMetadata.Columns.id, ItemMetadata.Columns.name))
		while let row = try rows.next() {
			let name: String = row[1]
			if exactNames.contains(name) || lowercasedNames.contains(name.lowercased()) {
				matchingIDs.append(row[0])
			}
		}
		return try ItemMetadata
			.filter(keys: matchingIDs)
			.order(ItemMetadata.Columns.id)
			.fetchAll(database)
	}

	private static func children(ofFolderWithID parentID: Int64) -> QueryInterfaceRequest<ItemMetadata> {
		return ItemMetadata.filter(ItemMetadata.Columns.parentID == parentID && ItemMetadata.Columns.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue)
	}

	static func unfinishedPlaceholdersWithoutUploadTask() -> QueryInterfaceRequest<ItemMetadata> {
		return ItemMetadata
			.filter(ItemMetadata.Columns.isPlaceholderItem && ItemMetadata.Columns.statusCode != ItemStatus.uploadError && ItemMetadata.Columns.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			.filter(sql: "NOT EXISTS (SELECT 1 FROM uploadTasks WHERE uploadTasks.correspondingItem = itemMetadata.id)")
	}

	private static func visibleChildren(ofFolderWithID parentID: Int64) -> QueryInterfaceRequest<ItemMetadata> {
		return children(ofFolderWithID: parentID)
			.filter(sql: "NOT EXISTS (SELECT 1 FROM deletionTasks WHERE deletionTasks.correspondingItem = itemMetadata.id)")
	}

	private func childOfFolder(parentID: Int64, name: String, foldersOnly: Bool, database: Database) throws -> ItemMetadata? {
		let allChildren = try Self.childrenOfFolder(parentID: parentID, matching: [name], database: database).filter { !foldersOnly || $0.type == .folder }
		// An item that reached the cloud wins over a placeholder of the same name, which a listing never claims.
		let children = allChildren.filter { !$0.isPlaceholderItem } + allChildren.filter { $0.isPlaceholderItem }
		// Exact spelling wins, so both case-only siblings stay reachable.
		if let exactMatch = children.first(where: { $0.name == name }) {
			return exactMatch
		}
		// Unlike the reconciler's fallback, this one is not gated on `isMaybeOutdated`: lookups resolve any case, they do not decide identity.
		let lowercasedName = name.lowercased()
		return children.first { $0.name.lowercased() == lowercasedName }
	}

	private func resolveMetadata(for cloudPath: CloudPath, foldersOnly: Bool, database db: Database) throws -> ItemMetadata? {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		if cloudPath == CloudPath("/") {
			return try ItemMetadata.fetchOne(db, key: rootID)
		}
		let components = cloudPath.pathComponents.dropFirst()
		var currentID = rootID
		var current: ItemMetadata?
		for (index, component) in components.enumerated() {
			// A file can have a row beside the folder of its name, but nothing lies below it.
			guard let child = try childOfFolder(parentID: currentID, name: String(component), foldersOnly: foldersOnly || index < components.count - 1, database: db) else {
				return nil
			}
			currentID = child.id!
			current = child
		}
		return current
	}

	private func resolveCloudPath(for id: Int64, database db: Database) throws -> CloudPath {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		if id == rootID {
			return CloudPath("/")
		}
		let rows = try Row.fetchAll(db, sql: """
		WITH RECURSIVE ancestors(id, parentID, name, depth) AS (
			SELECT id, parentID, name, 0 FROM itemMetadata WHERE id = ?
			UNION ALL
			SELECT m.id, m.parentID, m.name, a.depth + 1
			FROM itemMetadata m
			JOIN ancestors a ON m.id = a.parentID
			WHERE a.id != ? AND a.depth < 1024
		)
		SELECT id, name, depth FROM ancestors ORDER BY depth DESC
		""", arguments: [id, rootID])
		guard !rows.isEmpty else {
			throw FileProviderAdapterError.itemNotFound
		}
		// Chain must terminate at root; otherwise it's a cycle or orphan.
		let topRow = rows.first!
		let topID: Int64 = topRow["id"]
		if topID != rootID {
			throw FileProviderAdapterError.unresolvableParentChain
		}
		return CloudPath("/").appendingPathComponents(rows.dropFirst().map { $0["name"] })
	}

	/**
	 Reconciles freshly reported items against the folder's cached rows.

	 Names are compared case-sensitively: `Cryptor.encryptFileName(_:dirId:encoding:)` derives a different ciphertext name per case, so case-only siblings are two distinct cloud items. It precomposes to NFC first, so canonically equivalent (NFC/NFD) spellings share one ciphertext name and must resolve to a single item — including two spellings carried by the same listing, which is why freshly inserted rows join the pool.

	 An item that no row matches exactly can match a row by case instead, but only while that row is still flagged as maybe outdated. That flag separates a case-only rename, where the old spelling is gone and the row should keep its id, tag data and favorite rank, from two case variants coexisting, where each is its own item. The flag alone doesn't prove that the old spelling is gone as long as the listing has more pages, so `caseMatching` tells whether the item waits, claims the row or gets a row of its own.

	 A row is claimed by case only if no other child and no other unmatched name in the list shares its type and its name by case. Among several spellings, nothing tells which one the row's item has now, and a save would replace another file if the wrong one took the row. Each of them therefore gets a row of its own.

	 A row is only claimed by an item of its type, because a file that holds an unsent edit must not become the folder that took its name. The row stays flagged as maybe outdated, and the listed item gets a row of its own.

	 A placeholder row is never claimed, neither by name nor by case, because only its own upload or folder creation can tell that it reached the cloud. While that creation runs, a listed item whose name matches the placeholder's, exactly or by case alone, is left uncached. The creation becomes visible in the cloud before it clears the placeholder flag, so the item can be the placeholder's own, and a row of its own would leave two rows for one cloud item. A placeholder whose creation failed lets the listed item have a row of its own.

	 A row whose move is pending is never claimed either, because the row's item and another item that holds the target name look the same in a listing. A listed item of the row's type and exact name that no other row takes is left uncached. If the move ends as requested, it was the row's own item, and otherwise the folder is listed again. An item of the other type gets a row of its own, because it can't be the moved one.

	 Every exact match resolves before any match by case, so which row a given spelling ends up on never depends on its position in the list.
	 */
	private func reconcile(_ itemMetadataList: [ItemMetadata], inFolder parentID: Int64, caseMatching: CaseMatching, mayReturnLostFolders: Bool, database: Database) throws -> ListingCacheResult {
		assert(itemMetadataList.allSatisfy { $0.parentID == parentID })
		let cachedChildren = try Self.childrenOfFolder(parentID: parentID, matching: itemMetadataList.map { $0.name }, database: database)
		let placeholdersBeingCreated = try placeholdersBeingCreated(among: cachedChildren, inFolder: parentID, database: database)
		let movingItemIDs = try ReparentTaskRecord.filter(ReparentTaskRecord.Columns.newParentID == parentID).select(ReparentTaskRecord.Columns.correspondingItem, as: Int64.self).fetchSet(database)
		// Canonically equivalent names stay equal when lowercased, so a row that matches exactly is among the case siblings too.
		var caseSiblings = Dictionary(grouping: cachedChildren, by: CaseInsensitiveName.init)
		var result = ListingCacheResult()

		func overwrite(_ cached: ItemMetadata, with metadata: ItemMetadata) throws {
			metadata.takeOverLocalColumns(from: cached)
			if metadata.isGoneFromTheCloud, mayReturnLostFolders {
				metadata.isGoneFromTheCloud = false
				result.returnedFolderIDs.insert(cached.id!)
			}
			// Tells the rest of the listing that the row's item was listed, so that no case variant takes the row and the clean-up keeps it.
			metadata.isMaybeOutdated = false
			try metadata.update(database)
			let caseInsensitiveName = CaseInsensitiveName(metadata)
			caseSiblings[caseInsensitiveName] = caseSiblings[caseInsensitiveName]?.map { $0 === cached ? metadata : $0 }
		}

		var unmatchedMetadata = [ItemMetadata]()
		for metadata in itemMetadataList {
			if let sameName = firstClaimableByName(for: metadata, in: caseSiblings[CaseInsensitiveName(metadata), default: []], movingItemIDs: movingItemIDs) {
				try overwrite(sameName, with: metadata)
			} else {
				unmatchedMetadata.append(metadata)
			}
		}
		let unmatchedNames = Dictionary(grouping: unmatchedMetadata, by: CaseInsensitiveName.init).mapValues { Set($0.map(\.name)) }

		for metadata in unmatchedMetadata {
			let caseInsensitiveName = CaseInsensitiveName(metadata)
			let siblings = caseSiblings[caseInsensitiveName, default: []]
			let outdatedSibling = siblings.first { $0.isMaybeOutdated && !$0.isPlaceholderItem && !movingItemIDs.contains($0.id!) }
			let deferringPlaceholders = metadata.isPlaceholderItem ? [] : placeholdersBeingCreated.filter { $0.name.lowercased() == caseInsensitiveName.lowercasedName }
			// Rows inserted earlier in this pass are in the pool, so a canonically equivalent spelling later in the same listing merges instead of duplicating.
			if let sameName = firstClaimableByName(for: metadata, in: siblings, movingItemIDs: movingItemIDs) {
				try overwrite(sameName, with: metadata)
			} else if !deferringPlaceholders.isEmpty {
				result.deferringPlaceholderIDs.formUnion(deferringPlaceholders.compactMap { $0.id })
				// The listed item can also be this row renamed by case, so the row is kept for the listing that follows the creation.
				if let outdatedSibling = outdatedSibling {
					outdatedSibling.isMaybeOutdated = false
					try outdatedSibling.update(database)
				}
			} else if caseMatching == .wait, outdatedSibling != nil {
				result.waitingMetadata.append(metadata)
			} else if let outdatedSibling = outdatedSibling, caseMatching.allowsClaiming(outdatedSibling), siblings.count == 1, unmatchedNames[caseInsensitiveName]?.count == 1 {
				try overwrite(outdatedSibling, with: metadata)
			} else if !siblings.contains(where: { movingItemIDs.contains($0.id!) && !$0.isPlaceholderItem && $0.name == metadata.name }) {
				try metadata.insert(database)
				caseSiblings[caseInsensitiveName, default: []].append(metadata)
			}
		}
		return result
	}

	/// A recorded upload error ends the creation as well as the status does, because a file's status can lag behind its upload task record.
	private func placeholdersBeingCreated(among cachedChildren: [ItemMetadata], inFolder parentID: Int64, database: Database) throws -> [ItemMetadata] {
		let placeholders = cachedChildren.filter { $0.isPlaceholderItem && $0.statusCode != .uploadError }
		guard !placeholders.isEmpty else {
			return []
		}
		// Scoped to the folder in SQL rather than bound per placeholder, because SQLite limits how many parameters one statement binds.
		let failedUploadItemIDs = try Int64.fetchSet(database, sql: """
		SELECT u.correspondingItem FROM uploadTasks u JOIN itemMetadata m ON m.id = u.correspondingItem
		WHERE m.parentID = ? AND u.uploadErrorCode IS NOT NULL
		""", arguments: [parentID])
		return placeholders.filter { !failedUploadItemIDs.contains($0.id!) }
	}

	private func firstClaimableByName(for metadata: ItemMetadata, in cachedChildren: [ItemMetadata], movingItemIDs: Set<Int64>) -> ItemMetadata? {
		return cachedChildren.first { !$0.isPlaceholderItem && !movingItemIDs.contains($0.id!) && $0.type == metadata.type && $0.name == metadata.name }
	}
}

extension ItemMetadata {
	/// Takes over what a listing doesn't report.
	func takeOverLocalColumns(from cached: ItemMetadata) {
		id = cached.id
		statusCode = cached.statusCode
		tagData = cached.tagData
		favoriteRank = cached.favoriteRank
		lastEnumeratedAt = cached.lastEnumeratedAt
		isGoneFromTheCloud = cached.isGoneFromTheCloud
	}
}

private extension CloudPath {
	func appendingPathComponents(_ components: [String]) -> CloudPath {
		return components.reduce(self) { $0.appendingPathComponent($1) }
	}
}

private struct CaseInsensitiveName: Hashable {
	let type: CloudItemType
	let lowercasedName: String

	init(_ metadata: ItemMetadata) {
		self.type = metadata.type
		self.lowercasedName = metadata.name.lowercased()
	}
}

private extension QueryInterfaceRequest<ItemMetadata> {
	func fetchPage(_ database: Database, afterID: Int64?, limit: Int) throws -> [ItemMetadata] {
		let request = afterID.map { filter(ItemMetadata.Columns.id > $0) } ?? self
		return try request
			.order(ItemMetadata.Columns.id)
			.limit(limit)
			.fetchAll(database)
	}
}
