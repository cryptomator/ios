//
//  EvictedVersion.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import GRDB

/// The version that a local file held until it was evicted, because an app can still hold it. Keeps the date rather than a hash, so that nothing derived from the contents outlives the file.
struct EvictedVersion: Codable, FetchableRecord, PersistableRecord {
	static let databaseTableName = "evictedVersions"

	let correspondingItem: Int64
	/// In NFC, see `URL.nfcFileName`. An app can still hold the version of one name while the item goes on under another one.
	let name: String
	/// The date in the cloud. `nil` if it is unknown.
	let lastModifiedDate: Date?

	enum Columns: String, ColumnExpression {
		case correspondingItem, name, lastModifiedDate
	}
}
