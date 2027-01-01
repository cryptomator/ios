//
//  ItemMetadata.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 24.06.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import FileProvider
import Foundation
import GRDB

public class ItemMetadata: Record, Codable {
	override public class var databaseTableName: String {
		"itemMetadata"
	}

	override public static var databaseSelection: [SQLSelectable] {
		[AllColumns(), Column.rowID]
	}

	var id: Int64?
	var name: String
	let type: CloudItemType
	var size: Int?
	var parentID: Int64
	var lastModifiedDate: Date?
	var statusCode: ItemStatus
	var isPlaceholderItem: Bool
	var isMaybeOutdated: Bool
	var favoriteRank: Int64?
	var tagData: Data?
	var lastEnumeratedAt: Date?
	/**
	 Whether the folder is gone from the cloud and kept only for the files below it that exist on this device alone. No request is made for anything at or below such a folder, because until the next unlock, the vault provider can resolve its old path to a folder that another device renamed. Only a move out of it that was admitted earlier still runs.

	 Only `CachedFileManager.removeVanishedItem(withID:)` sets it. It is cleared there as well, or by a listing of the parent that contains the folder again, see `ItemMetadataManager.cacheListedMetadata(_:caseMatching:mayReturnLostFolders:)`. The items below the folder don't all carry it, see `ItemMetadataManager.isLost(itemWithID:)`.
	 */
	var isGoneFromTheCloud: Bool

	required init(row: Row) throws {
		self.id = row[Columns.id]
		self.name = row[Columns.name]
		self.type = row[Columns.type]
		self.size = row[Columns.size]
		self.parentID = row[Columns.parentID]
		self.lastModifiedDate = row[Columns.lastModifiedDate]
		self.statusCode = row[Columns.statusCode]
		self.isPlaceholderItem = row[Columns.isPlaceholderItem]
		self.isMaybeOutdated = row[Columns.isMaybeOutdated]
		self.favoriteRank = row[Columns.favoriteRank]
		self.tagData = row[Columns.tagData]
		self.lastEnumeratedAt = row[Columns.lastEnumeratedAt]
		self.isGoneFromTheCloud = row[Columns.isGoneFromTheCloud]
		try super.init(row: row)
	}

	convenience init(item: CloudItemMetadata, withParentID parentID: Int64, isPlaceholderItem: Bool = false) {
		self.init(name: item.name, type: item.itemType, size: item.size, parentID: parentID, lastModifiedDate: item.lastModifiedDate, statusCode: .isUploaded, isPlaceholderItem: isPlaceholderItem)
	}

	init(id: Int64? = nil, name: String, type: CloudItemType, size: Int?, parentID: Int64, lastModifiedDate: Date?, statusCode: ItemStatus, isPlaceholderItem: Bool, isCandidateForCacheCleanup: Bool = false, favoriteRank: Int64? = nil, tagData: Data? = nil, lastEnumeratedAt: Date? = nil, isGoneFromTheCloud: Bool = false) {
		self.id = id
		self.name = name
		self.type = type
		self.size = size
		self.parentID = parentID
		self.lastModifiedDate = lastModifiedDate
		self.statusCode = statusCode
		self.isPlaceholderItem = isPlaceholderItem
		self.isMaybeOutdated = isCandidateForCacheCleanup
		self.favoriteRank = favoriteRank
		self.tagData = tagData
		self.lastEnumeratedAt = lastEnumeratedAt
		self.isGoneFromTheCloud = isGoneFromTheCloud
		super.init()
	}

	override public func didInsert(_ inserted: InsertionSuccess) {
		id = inserted.rowID
	}

	override public func encode(to container: inout PersistenceContainer) throws {
		container[Columns.id] = id
		container[Columns.name] = name
		container[Columns.type] = type
		container[Columns.size] = size
		container[Columns.parentID] = parentID
		container[Columns.lastModifiedDate] = lastModifiedDate
		container[Columns.statusCode] = statusCode
		container[Columns.isPlaceholderItem] = isPlaceholderItem
		container[Columns.isMaybeOutdated] = isMaybeOutdated
		container[Columns.favoriteRank] = favoriteRank
		container[Columns.tagData] = tagData
		container[Columns.lastEnumeratedAt] = lastEnumeratedAt
		container[Columns.isGoneFromTheCloud] = isGoneFromTheCloud
	}

	enum Columns: String, ColumnExpression {
		case id, name, type, size, parentID, lastModifiedDate, statusCode, isPlaceholderItem, isMaybeOutdated, favoriteRank, tagData, lastEnumeratedAt, isGoneFromTheCloud
	}

	/// The root always exists, although its row carries the placeholder flag from the initial migration.
	var wasNeverCreatedInTheCloud: Bool {
		return isPlaceholderItem && id != NSFileProviderItemIdentifier.rootContainerDatabaseValue
	}

	/**
	 Whether the vault can store the item under a shortened name, whose lookup can fail on its own.

	 The shortest such name has 60 bytes, e.g., that of a folder in vault format 6 as old Cryptomator versions stored it. A vault with a lower `shorteningThreshold` than the default also shortens names below that, for which this is `false`.
	 */
	var canHaveShortenedName: Bool {
		return name.nfcNormalized().utf8.count >= 60
	}

	/// The depth shared by the queries that decide what a pending deletion hides or what is lost, so that they agree. `DeletionTaskDBManager.finishDeletion` has no limit, because it has to match the `parentID` cascade.
	static let maxSubtreeDepth = 1025

	/// Defines `subtree(id)`, the item whose id is bound as the first argument with everything below it. Unbounded and deduplicated by `UNION`, like the `parentID` cascade it has to match.
	static let withSubtree = """
	WITH RECURSIVE subtree(id) AS (
		SELECT ?
		UNION
		SELECT m.id FROM itemMetadata m JOIN subtree s ON m.parentID = s.id WHERE m.id != m.parentID
	)
	"""

	/// Defines `ancestors(id, parentID, depth)`, the item whose id is bound as the first argument with its ancestors up to `maxSubtreeDepth` levels above it.
	static let withAncestors = """
	WITH RECURSIVE ancestors(id, parentID, depth) AS (
		SELECT id, parentID, 0 FROM itemMetadata WHERE id = ?
		UNION ALL
		SELECT m.id, m.parentID, a.depth + 1
		FROM itemMetadata m
		JOIN ancestors a ON m.id = a.parentID
		WHERE a.id != a.parentID AND a.depth < \(maxSubtreeDepth)
	)
	"""

	/// Leaves out every item whose deletion is pending on it or on an ancestor up to `maxSubtreeDepth` levels above it.
	static func filterWorkingSet() -> QueryInterfaceRequest<ItemMetadata> {
		return ItemMetadata
			.filter(ItemMetadata.Columns.tagData != nil || ItemMetadata.Columns.favoriteRank != nil)
			.filter(sql: """
			id NOT IN (
				WITH RECURSIVE hidden(id, depth) AS (
					SELECT correspondingItem, 0 FROM deletionTasks
					UNION ALL
					SELECT m.id, h.depth + 1
					FROM itemMetadata m
					JOIN hidden h ON m.parentID = h.id
					WHERE m.id != m.parentID AND h.depth < \(maxSubtreeDepth)
				)
				SELECT id FROM hidden
			)
			""")
	}
}

extension ItemMetadata {
	var place: ItemPlace {
		return ItemPlace(parentID: parentID, name: name)
	}
}

extension ItemStatus: DatabaseValueConvertible {}
extension ItemMetadata: Equatable {
	public static func == (lhs: ItemMetadata, rhs: ItemMetadata) -> Bool {
		lhs.id == rhs.id && lhs.name == rhs.name && lhs.type == rhs.type && lhs.size == rhs.size && lhs.parentID == rhs.parentID && lhs.lastModifiedDate == rhs.lastModifiedDate && lhs.statusCode == rhs.statusCode && lhs.isPlaceholderItem == rhs.isPlaceholderItem && lhs.isMaybeOutdated == rhs.isMaybeOutdated && lhs.favoriteRank == rhs.favoriteRank && lhs.tagData == rhs.tagData && lhs.lastEnumeratedAt == rhs.lastEnumeratedAt && lhs.isGoneFromTheCloud == rhs.isGoneFromTheCloud
	}
}
