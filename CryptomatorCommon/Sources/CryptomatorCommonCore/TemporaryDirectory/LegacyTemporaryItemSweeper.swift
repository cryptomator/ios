//
//  LegacyTemporaryItemSweeper.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Foundation

/**
 Reclaims the items that cloud-access-swift up to 4.0.0 and earlier app versions left directly in the temporary directory.

 Only shapes those versions created are deleted: a file named by a UUID, a folder named by a UUID that holds nothing but such files, `db.sqlite` and `db.sqlite-journal`, and a folder named by a UUID that holds only `Logs.zip`. A folder holding anything else, e.g., a conflict copy with the user's edits, stays.
 */
enum LegacyTemporaryItemSweeper {
	enum Verdict: Equatable {
		/// `children` is `nil` for a file.
		case candidate(newest: Date, children: [URL]?)
		case ignore
		case unreadable
	}

	static let sweepVersionKey = "legacyTemporaryItemSweepVersion"
	private static let sweepVersion = 1
	private static let databaseFileNames: Set<String> = ["db.sqlite", "db.sqlite-journal"]
	private static let logArchiveFileName = "Logs.zip"

	static func runIfNeeded(root: URL, now: Date, defaults: UserDefaults) {
		guard defaults.integer(forKey: sweepVersionKey) < sweepVersion else {
			return
		}
		if !sweep(root: root, now: now) {
			defaults.set(sweepVersion, forKey: sweepVersionKey)
		}
	}

	/// - Returns: Whether an item that may still need to be reclaimed was left behind.
	static func sweep(root: URL, now: Date) -> Bool {
		let entries: [URL]
		do {
			entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
		} catch CocoaError.fileReadNoSuchFile {
			return false
		} catch {
			DDLogError("LegacyTemporaryItemSweeper: Listing the temporary directory failed with error: \(error)")
			return true
		}
		let cutoff = now.addingTimeInterval(-AppTemporaryDirectory.maxItemAge)
		var leftBehind = false
		for entry in entries {
			switch classify(entry) {
			case .ignore:
				continue
			case .unreadable:
				leftBehind = true
			case let .candidate(newest, children):
				if newest < cutoff, delete(entry, children: children) {
					continue
				}
				leftBehind = true
			}
		}
		return leftBehind
	}

	static func classify(_ url: URL) -> Verdict {
		guard isCanonicalUUID(url.lastPathComponent) else {
			return .ignore
		}
		guard let values = try? url.resourceValues(forKeys: URLResourceValues.newestDateKeys.union([.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])), let newestDate = values.newestDate else {
			return .unreadable
		}
		if values.isSymbolicLink == true {
			return .ignore
		}
		if values.isRegularFile == true {
			return .candidate(newest: newestDate, children: nil)
		}
		guard values.isDirectory == true else {
			return .ignore
		}
		let children: [URL]
		do {
			children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
		} catch {
			return .unreadable
		}
		let isLogArchiveFolder = children.map(\.lastPathComponent) == [logArchiveFileName]
		guard isLogArchiveFolder || children.allSatisfy({ isCanonicalUUID($0.lastPathComponent) || databaseFileNames.contains($0.lastPathComponent) }) else {
			return .ignore
		}
		var newest = newestDate
		for child in children {
			guard let childValues = try? child.resourceValues(forKeys: URLResourceValues.newestDateKeys.union([.isSymbolicLinkKey, .isRegularFileKey])), let childNewestDate = childValues.newestDate else {
				return .unreadable
			}
			guard childValues.isSymbolicLink != true, childValues.isRegularFile == true else {
				return .ignore
			}
			newest = max(newest, childNewestDate)
		}
		return .candidate(newest: newest, children: children)
	}

	/**
	 Deletes a file, or exactly the given children of a folder and then the folder itself if it is empty, so that an item added after the classification stays.

	 - Returns: Whether everything was deleted.
	 */
	static func delete(_ url: URL, children: [URL]?) -> Bool {
		guard let children else {
			return removeEntry(at: url, using: unlink, description: "file")
		}
		var deletedAllChildren = true
		for child in children where !removeEntry(at: child, using: unlink, description: "file") {
			deletedAllChildren = false
		}
		return removeEntry(at: url, using: rmdir, description: "folder") && deletedAllChildren
	}

	private static func removeEntry(at url: URL, using remove: (UnsafePointer<CChar>) -> Int32, description: String) -> Bool {
		// `.path` drops a directory URL's trailing slash, with which `rmdir` would follow a symbolic link and remove its target.
		guard remove(url.path) == 0 else {
			let error = errno
			DDLogError("LegacyTemporaryItemSweeper: Deleting \(description) \(url.lastPathComponent) failed with errno \(error)")
			return false
		}
		return true
	}

	private static func isCanonicalUUID(_ name: String) -> Bool {
		return UUID(uuidString: name)?.uuidString == name
	}
}
