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
	/// The hash of the cloud version that the file was downloaded from or uploaded as. `nil` if it is unknown.
	var contentHash: String?
	/**
	 Whether the download of the file may have taken the place of another version that an app can still hold. `false` again once another access was given the downloaded file, or once an edit of it was uploaded.

	 The system provides the file before an app writes a save, so the download that this triggers can replace the version that the save is based on.
	 */
	var replacedAnotherVersion = false

	enum Columns: String, ColumnExpression {
		case lastModifiedDate, correspondingItem, localLastModifiedDate, localURL, contentHash, replacedAnotherVersion
	}
}

extension LocalCachedFileInfo: PersistableRecord {
	func encode(to container: inout PersistenceContainer) throws {
		container[Columns.lastModifiedDate] = lastModifiedDate
		container[Columns.correspondingItem] = correspondingItem
		container[Columns.localLastModifiedDate] = localLastModifiedDate
		container[Columns.localURL] = localURL
		container[Columns.contentHash] = contentHash
		container[Columns.replacedAnotherVersion] = replacedAnotherVersion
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

	/// Also `true` if the cached file exists but its date can't be read.
	var mayHoldUnreportedEdit: Bool {
		return (try? mayHoldUnreportedEdit(at: localURL)) ?? true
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

	/**
	 A rename leaves the item's file under its old name, while the entry can describe a later one under the new name. The entry says nothing about the version of the other file.

	 Compares the names rather than the URLs, because a URL comparison tells the NFD spelling of an iOS file URL apart from the NFC one. The folder is always the item's own.
	 */
	func describesFile(at url: URL) -> Bool {
		return localURL.lastPathComponent == url.lastPathComponent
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
