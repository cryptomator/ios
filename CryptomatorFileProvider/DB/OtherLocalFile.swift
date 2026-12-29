//
//  OtherLocalFile.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCryptoLib
import Foundation
import GRDB

/// A file of an item under another name than the item's main file, which is the one that its row in `cachedFiles` describes. A rename changes only the database, so the file stays on the device under its old name.
struct OtherLocalFile {
	static let databaseTableName = "otherLocalFiles"

	var cachedFile: LocalCachedFileInfo
	/// The generation identifier that the item's cached file had when this file was cloned from it. `nil` if this file is no clone, or if the cached file had no identifier.
	var copiedGeneration: Data?

	enum Columns: String, ColumnExpression {
		case correspondingItem, name, copiedGeneration
	}
}

extension OtherLocalFile: FetchableRecord {
	init(row: Row) throws {
		self.cachedFile = try LocalCachedFileInfo(row: row)
		self.copiedGeneration = row[Columns.copiedGeneration]
	}
}

extension OtherLocalFile: PersistableRecord {
	func encode(to container: inout PersistenceContainer) throws {
		try cachedFile.encode(to: &container)
		container[Columns.name] = cachedFile.localURL.nfcFileName
		container[Columns.copiedGeneration] = copiedGeneration
	}
}

extension OtherLocalFile {
	/// A missing identifier equals nothing, not even another missing one.
	func isClone(of generationIdentifier: Data?) -> Bool {
		return copiedGeneration != nil && copiedGeneration == generationIdentifier
	}

	func holdsSameCloudVersion(as mainFile: LocalCachedFileInfo) -> Bool {
		return isClone(of: mainFile.generationIdentifier) || cachedFile.holdsSameCloudVersion(as: mainFile)
	}
}

extension URL {
	/// The spelling in the `name` columns. iOS file URLs use NFD, and SQLite compares bytes, not Unicode equivalence.
	var nfcFileName: String {
		return lastPathComponent.nfcNormalized()
	}

	/// The primary key of an item's file in `otherLocalFiles` and `evictedVersions`. GRDB stops the app if only the item's ID is given for such a key.
	func localFileKey(forItemWithID id: Int64) -> [String: (any DatabaseValueConvertible)?] {
		return [OtherLocalFile.Columns.correspondingItem.name: id, OtherLocalFile.Columns.name.name: nfcFileName]
	}
}
