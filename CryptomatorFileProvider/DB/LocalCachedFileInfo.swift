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
	/// Marks a file whose edit nothing else shows, so the file counts as edited as long as it exists. No file has this identifier.
	static let unknownGeneration = Data()
	/// Marks what an app left of a save that never finished. Such a file never counts as edited, whatever is written to it. No file has this identifier.
	static let unfinishedSave = Data([0])
	/// Marks an edit that was recorded for its upload while its file had no identifier, usually because an app had the file mapped for writing. The file counts as edited until the upload finished. From then on, only the contents tell whether it changed. No file has this identifier.
	static let mappedEdit = Data([1])

	var lastModifiedDate: Date?
	let correspondingItem: Int64
	var localLastModifiedDate: Date
	var localURL: URL
	/// The hash of the cloud version that the file was downloaded from or uploaded as. `nil` if it is unknown.
	var contentHash: String?
	/// The hash of the file as it was provided, used only while `contentHash` is `nil`. The hash can belong to a later cloud version than `lastModifiedDate`, or to an edit that isn't in the cloud yet. It only tells whether the file changed, never which cloud version it holds.
	var downloadedContentHash: String?
	/**
	 Whether the file may have taken the place of another version that an app can still hold, as a download or as a clone. `false` again once another access was given the file, or once an edit of it was uploaded.

	 The system provides the file before an app writes a save, so the download or clone that this triggers can replace the version that the save is based on.
	 */
	var replacedAnotherVersion = false
	/// The file's `URL.generationIdentifier()` when the app last recorded its contents, or one of the marks `unknownGeneration`, `unfinishedSave` and `mappedEdit`. `nil` for an entry from an earlier app version, or if the file had none at that moment and wasn't recorded for an upload.
	var generationIdentifier: Data?

	enum Columns: String, ColumnExpression {
		case lastModifiedDate, correspondingItem, localLastModifiedDate, localURL, contentHash, downloadedContentHash, replacedAnotherVersion, generationIdentifier
	}
}

extension LocalCachedFileInfo: PersistableRecord {
	func encode(to container: inout PersistenceContainer) throws {
		container[Columns.lastModifiedDate] = lastModifiedDate
		container[Columns.correspondingItem] = correspondingItem
		container[Columns.localLastModifiedDate] = localLastModifiedDate
		container[Columns.localURL] = localURL
		container[Columns.contentHash] = contentHash
		container[Columns.downloadedContentHash] = downloadedContentHash
		container[Columns.replacedAnotherVersion] = replacedAnotherVersion
		container[Columns.generationIdentifier] = generationIdentifier
	}
}

extension LocalCachedFileInfo {
	/// Call it when the file's upload is recorded. Without the mark, only the date would tell a later save apart.
	mutating func markAsMappedEditIfNeeded() {
		if generationIdentifier == nil {
			generationIdentifier = Self.mappedEdit
		}
	}

	enum FileState: Equatable {
		case missing
		case unedited
		/// An app can write to the file through a mapping, but the file still holds the contents that the entry describes.
		case mapped
		case edited(modificationDate: Date)
	}

	/**
	 Compares the item's file at `url` with the entry. Everything that asks whether a file with an entry holds an edit goes through here, so that the answers agree.

	 A generation identifier that changed or is missing doesn't prove an edit, because an app that maps a file for writing causes both without changing the contents. If the date shows no edit either, the contents decide. With the mark `mappedEdit`, they decide whatever the date is. Going back to the version before an unsent edit still counts as an edit, because the file's entry doesn't keep the hash of that version once the edit is registered.

	 Reads the file without coordination, because this also runs inside `startProvidingItem`, where coordinating the item's URL is forbidden.
	 */
	func state(ofFileAt url: URL) throws -> FileState {
		switch generationIdentifier {
		case Self.unfinishedSave:
			return .unedited
		case Self.unknownGeneration:
			return try Self.modificationDate(ofFileAt: url).map { .edited(modificationDate: $0) } ?? .missing
		case let recordedGeneration?:
			// Before the look for the file, so that a file that is gone by now doesn't count as one without an identifier.
			let currentGeneration = try url.generationIdentifier()
			guard currentGeneration != recordedGeneration else {
				return .unedited
			}
			guard let modificationDate = try Self.modificationDate(ofFileAt: url) else {
				return .missing
			}
			// If the date counted for `mappedEdit`, a mapped file with a date in the future would look edited after every upload, and each upload would lead to another one.
			let mayBeUnedited = recordedGeneration == Self.mappedEdit || !wasCached(before: modificationDate)
			guard let contentHash = contentHash ?? downloadedContentHash, mayBeUnedited, try url.computeContentHash() == contentHash else {
				return .edited(modificationDate: modificationDate)
			}
			return currentGeneration == nil ? .mapped : .unedited
		case nil:
			guard let modificationDate = try Self.modificationDate(ofFileAt: url) else {
				return .missing
			}
			return wasCached(before: modificationDate) ? .edited(modificationDate: modificationDate) : .unedited
		}
	}

	/// Returns the modification date of the item's file at `url` if the file changed without a save having been reported. If only the dates can tell, a date in the future does not count, because it would make the file look edited again after every caching.
	func unreportedEditDate(ofFileAt url: URL) throws -> Date? {
		guard case let .edited(modificationDate) = try state(ofFileAt: url), generationIdentifier != nil || modificationDate <= Date() else {
			return nil
		}
		return modificationDate
	}

	/// Unlike `unreportedEditDate(ofFileAt:)`, a date in the future counts, because nothing uploads the file before another version takes its place.
	func holdsUnreportedEdit(at url: URL) throws -> Bool {
		if case .edited = try state(ofFileAt: url) {
			return true
		}
		return false
	}

	/// Unlike `holdsUnreportedEdit(at:)`, a file that an app has mapped for writing counts, because the app can still write to it and a removal can't be undone.
	func mayHoldUnreportedEdit(at url: URL) throws -> Bool {
		switch try state(ofFileAt: url) {
		case .missing, .unedited:
			return false
		case .mapped, .edited:
			return true
		}
	}

	/// Also `true` if the file can't be checked.
	var mayHoldUnreportedEdit: Bool {
		return (try? mayHoldUnreportedEdit(at: localURL)) ?? true
	}

	/// Returns `nil` if there is no file.
	static func modificationDate(ofFileAt url: URL) throws -> Date? {
		do {
			return try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
		} catch CocoaError.fileReadNoSuchFile {
			return nil
		}
	}

	func wasCached(before modificationDate: Date) -> Bool {
		// `localLastModifiedDate` went through the database, which rounds it to a millisecond, so the file's date is converted the same way.
		guard let comparableDate = Date.fromDatabaseValue(modificationDate.databaseValue) else {
			return false
		}
		return comparableDate > localLastModifiedDate
	}

	/**
	 A rename leaves the item's file under its old name, while the entry can describe a later one under the new name. The entry says nothing about the version of the other file.

	 Compares the names rather than the URLs, because a URL comparison tells the NFD spelling of an iOS file URL apart from the NFC one. The folder is always the item's own.
	 */
	func describesFile(at url: URL) -> Bool {
		return describesFile(named: url.lastPathComponent)
	}

	func describesFile(named name: String) -> Bool {
		return localURL.lastPathComponent == name
	}

	func isCurrentVersion(lastModifiedDateInCloud: Date?) -> Bool {
		return lastModifiedDate.isSameCloudVersion(as: lastModifiedDateInCloud)
	}

	/// If only one side has a hash, the versions count as different, because a file whose hash is unknown can hold any version.
	func holdsSameCloudVersion(as other: LocalCachedFileInfo) -> Bool {
		guard contentHash == nil, other.contentHash == nil else {
			return contentHash == other.contentHash
		}
		return lastModifiedDate.isSameCloudVersion(as: other.lastModifiedDate)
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
