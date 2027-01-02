//
//  ReparentTaskRecord.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 01.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
import GRDB

struct ReparentTaskRecord: Decodable, Equatable, FetchableRecord, TableRecord {
	static let databaseTableName = "reparentTasks"

	let correspondingItem: Int64
	var sourceCloudPath: CloudPath
	var targetCloudPath: CloudPath
	let oldParentID: Int64
	let newParentID: Int64
	/// Grows with each admitted move, as long as records exist. `nil` if an earlier version admitted the move.
	var admissionOrder: Int64?

	enum Columns: String, ColumnExpression {
		case correspondingItem, sourceCloudPath, targetCloudPath, oldParentID, newParentID, admissionOrder
	}
}

extension ReparentTaskRecord: PersistableRecord {
	func encode(to container: inout PersistenceContainer) throws {
		container[Columns.correspondingItem] = correspondingItem
		container[Columns.sourceCloudPath] = sourceCloudPath
		container[Columns.targetCloudPath] = targetCloudPath
		container[Columns.oldParentID] = oldParentID
		container[Columns.newParentID] = newParentID
		container[Columns.admissionOrder] = admissionOrder
	}
}

extension ReparentTaskRecord {
	/// Where the cloud holds the item until the move ran.
	var sourcePlace: ItemPlace {
		return ItemPlace(parentID: oldParentID, name: sourceCloudPath.lastPathComponent)
	}

	var targetPlace: ItemPlace {
		return ItemPlace(parentID: newParentID, name: targetCloudPath.lastPathComponent)
	}

	mutating func setSourceName(to name: String) {
		sourceCloudPath = sourceCloudPath.deletingLastPathComponent().appendingPathComponent(name)
	}

	mutating func setTargetName(to name: String) {
		targetCloudPath = targetCloudPath.deletingLastPathComponent().appendingPathComponent(name)
	}
}

extension ReparentTaskRecord {
	static let itemMetadata = belongsTo(ItemMetadata.self)
	var itemMetadata: QueryInterfaceRequest<ItemMetadata> {
		request(for: ReparentTaskRecord.itemMetadata)
	}
}
