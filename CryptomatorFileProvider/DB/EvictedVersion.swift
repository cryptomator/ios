//
//  EvictedVersion.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import GRDB

/// The version of a file that was on the device until its cached file was evicted, because an app can still hold it. Keeps the date rather than a hash, so that nothing derived from the contents outlives the file.
struct EvictedVersion: Codable, FetchableRecord, PersistableRecord {
	static let databaseTableName = "evictedVersions"

	let correspondingItem: Int64
	/// The date in the cloud. `nil` if it is unknown.
	let lastModifiedDate: Date?
}
