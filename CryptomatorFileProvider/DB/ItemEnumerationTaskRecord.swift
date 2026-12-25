//
//  ItemEnumerationTaskRecord.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 19.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Foundation
import GRDB

struct ItemEnumerationTaskRecord: Decodable, FetchableRecord, TableRecord {
	static let databaseTableName = "itemEnumerationTasks"
	let correspondingItem: Int64
	/// Not written to the database, because the next `ItemEnumerationTaskDBManager` deletes the record unread, and a token can carry more than a thousand items.
	let pageToken: String?

	enum Columns: String, ColumnExpression {
		case correspondingItem
	}
}

extension ItemEnumerationTaskRecord: PersistableRecord {
	func encode(to container: inout PersistenceContainer) throws {
		container[Columns.correspondingItem] = correspondingItem
	}
}

extension ItemEnumerationTaskRecord {
	static let itemMetadata = belongsTo(ItemMetadata.self)
	var itemMetadata: QueryInterfaceRequest<ItemMetadata> {
		request(for: ItemEnumerationTaskRecord.itemMetadata)
	}
}
