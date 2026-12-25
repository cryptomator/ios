//
//  AppTemporaryDirectory.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Foundation

public enum AppTemporaryDirectory {
	static let folderName = "CryptomatorScratch"
	static let maxItemAge: TimeInterval = 24 * 60 * 60

	static func url(in root: URL = FileManager.default.temporaryDirectory) -> URL {
		return root.appendingPathComponent(folderName, isDirectory: true)
	}

	/// Every scratch item goes into a folder of its own, which its producer removes as a whole. Names then never collide, and an interrupted operation leaves a single entry for the purge.
	public static func makeScratchFolder(in root: URL = FileManager.default.temporaryDirectory) throws -> URL {
		let folderURL = url(in: root).appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
		return folderURL
	}

	@concurrent
	public static func runAtStartup() async {
		purge(folder: url(), now: Date())
		// Each app and extension has its own temporary directory, so each records its own sweep rather than one for the App Group.
		LegacyTemporaryItemSweeper.runIfNeeded(root: FileManager.default.temporaryDirectory, now: Date(), defaults: .standard)
	}

	static func purge(folder: URL, now: Date) {
		let entries: [URL]
		do {
			entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
		} catch CocoaError.fileReadNoSuchFile {
			return
		} catch {
			DDLogError("AppTemporaryDirectory: Listing the scratch folder failed with error: \(error)")
			return
		}
		let cutoff = now.addingTimeInterval(-maxItemAge)
		for entry in entries {
			guard let newestDate = newestDate(of: entry), newestDate < cutoff else {
				continue
			}
			do {
				try clearImmutableFlags(of: entry)
				try FileManager.default.removeItem(at: entry)
			} catch {
				DDLogError("AppTemporaryDirectory: Deleting \(entry.lastPathComponent) from the scratch folder failed with error: \(error)")
			}
		}
	}

	/// A copy of a cached file can be immutable, and neither it nor its folder can be removed then.
	private static func clearImmutableFlags(of entry: URL) throws {
		try clearImmutableFlag(of: entry)
		guard let enumerator = FileManager.default.enumerator(at: entry, includingPropertiesForKeys: [.isUserImmutableKey]) else {
			return
		}
		for case let descendant as URL in enumerator {
			try clearImmutableFlag(of: descendant)
		}
	}

	private static func clearImmutableFlag(of url: URL) throws {
		guard try url.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable == true else {
			return
		}
		var url = url
		var values = URLResourceValues()
		values.isUserImmutable = false
		try url.setResourceValues(values)
	}

	/// Returns `nil` if the dates of the entry or of any descendant cannot be read, or the entry's contents cannot be listed.
	private static func newestDate(of url: URL) -> Date? {
		guard let values = try? url.resourceValues(forKeys: URLResourceValues.newestDateKeys.union([.isDirectoryKey, .isSymbolicLinkKey])), var newest = values.newestDate else {
			return nil
		}
		guard values.isDirectory == true, values.isSymbolicLink != true else {
			return newest
		}
		var enumerationFailed = false
		guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(URLResourceValues.newestDateKeys), errorHandler: { _, _ in
			enumerationFailed = true
			return false
		}) else {
			return nil
		}
		for case let descendant as URL in enumerator {
			guard let date = try? descendant.resourceValues(forKeys: URLResourceValues.newestDateKeys).newestDate else {
				return nil
			}
			newest = max(newest, date)
		}
		return enumerationFailed ? nil : newest
	}
}

extension URLResourceValues {
	static let newestDateKeys: Set<URLResourceKey> = [.contentModificationDateKey, .attributeModificationDateKey]

	/// The later of the modification and the change date. A copied or moved file keeps the modification date of its source, but its change date is set when it arrives.
	var newestDate: Date? {
		guard let contentModificationDate, let attributeModificationDate else {
			return nil
		}
		return max(contentModificationDate, attributeModificationDate)
	}
}
