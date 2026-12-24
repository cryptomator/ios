//
//  LocalCachedFileInfo.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 10.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Foundation
import GRDB

struct LocalCachedFileInfo: Decodable, FetchableRecord, TableRecord {
	static let databaseTableName = "cachedFiles"

	var lastModifiedDate: Date?
	let correspondingItem: Int64
	var localLastModifiedDate: Date
	let localURL: URL

	enum Columns: String, ColumnExpression {
		case lastModifiedDate, correspondingItem, localLastModifiedDate, localURL
	}
}

extension LocalCachedFileInfo: PersistableRecord {
	func encode(to container: inout PersistenceContainer) throws {
		container[Columns.lastModifiedDate] = lastModifiedDate
		container[Columns.correspondingItem] = correspondingItem
		container[Columns.localLastModifiedDate] = localLastModifiedDate
		container[Columns.localURL] = localURL
	}
}

extension LocalCachedFileInfo {
	/**
	 Returns the modification date of the item's file at `url` if the file changed after `localLastModifiedDate` without a save having been reported.

	 A date in the future does not count, because it would make the file look edited again after every caching.

	 Reads the file without coordination, because this also runs inside `startProvidingItem`, where coordinating the item's URL is forbidden.
	 */
	func unreportedEditDate(ofFileAt url: URL) throws -> Date? {
		guard let editDate = try editDate(ofFileAt: url), editDate <= Date() else {
			return nil
		}
		return editDate
	}

	/// Unlike `unreportedEditDate(ofFileAt:)`, a date in the future counts, because a removal can't be undone.
	func mayHoldUnreportedEdit(at url: URL) throws -> Bool {
		return try editDate(ofFileAt: url) != nil
	}

	private func editDate(ofFileAt url: URL) throws -> Date? {
		let attributes: [FileAttributeKey: Any]
		do {
			attributes = try FileManager.default.attributesOfItem(atPath: url.path)
		} catch CocoaError.fileReadNoSuchFile {
			return nil
		}
		// `localLastModifiedDate` went through the database, which rounds it to a millisecond, so the file's date is converted the same way.
		guard let modificationDate = attributes[.modificationDate] as? Date, let comparableDate = Date.fromDatabaseValue(modificationDate.databaseValue), comparableDate > localLastModifiedDate else {
			return nil
		}
		return modificationDate
	}

	func isCurrentVersion(lastModifiedDateInCloud: Date?) -> Bool {
		return lastModifiedDate.isSameCloudVersion(as: lastModifiedDateInCloud)
	}
}

extension Date? {
	/// Compares to the second. A missing date tells nothing about the version, so it matches none.
	func isSameCloudVersion(as other: Date?) -> Bool {
		guard let date = self, let other = other else {
			return false
		}
		return Calendar(identifier: .gregorian).isDate(date, equalTo: other, toGranularity: .second)
	}
}
