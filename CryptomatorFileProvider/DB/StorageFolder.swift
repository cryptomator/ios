//
//  StorageFolder.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import FileProvider
import Foundation

/**
 The folder that holds a vault's files on this device: one folder per item, named after the item's ID, see `LocalURLProviderType`.

 The vault's database lies directly in it, so nothing but the folders of items may be read or removed.
 */
struct StorageFolder: Sendable {
	let url: URL

	/// Goes by the names alone, because the extension can't wait for a look at each of many folders. A name such as "007" stands for no item, although it can be read as a number. IDs start at 1.
	func getIDsOfItemFolders() throws -> [Int64] {
		return try FileManager.default.contentsOfDirectory(atPath: url.path).compactMap { name in
			guard let id = Int64(name), id > 0, String(id) == name else {
				return nil
			}
			return id
		}
	}

	/**
	 Leaves out folders, symbolic links and iOS's placeholder files. Empty if the item has no folder.

	 - Parameter knownNames: The files to leave out, in the spelling of `URL.nfcFileName`.
	 */
	func getFileURLs(ofItemWithID id: Int64, besides knownNames: Set<String>) throws -> [URL] {
		guard let folderURL = try itemFolderURL(forItemWithID: id) else {
			return []
		}
		let names: [String]
		do {
			names = try FileManager.default.contentsOfDirectory(atPath: folderURL.path)
		} catch CocoaError.fileReadNoSuchFile {
			return []
		}
		return try names.map { folderURL.appendingPathComponent($0, isDirectory: false) }.filter { fileURL in
			try !knownNames.contains(fileURL.nfcFileName) && fileURL.getFileType() == .regular && !fileURL.isPlaceholderOfTheSystem
		}
	}

	/**
	 Removes the item's folder with everything in it, if there is one.

	 - Parameter fileManagerHelper: Coordinates the removal. `nil` where an access can wait for the caller, e.g., at an unlock inside `startProvidingItem`, because the coordination would wait for that access in turn.
	 */
	func removeFolder(ofItemWithID id: Int64, coordinatedBy fileManagerHelper: CachedFileManagerHelper?) throws {
		guard let folderURL = try itemFolderURL(forItemWithID: id) else {
			return
		}
		do {
			if let fileManagerHelper = fileManagerHelper {
				try fileManagerHelper.removeItem(at: folderURL) { _ in }
			} else {
				try folderURL.removeWithImmutableFiles()
			}
		} catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
			// Already gone, which counts as removed.
		}
	}

	private func itemFolderURL(forItemWithID id: Int64) throws -> URL? {
		let folderURL = url.appendingPathComponent(String(id), isDirectory: true)
		return try folderURL.getFileType() == .directory ? folderURL : nil
	}
}

extension StorageFolder {
	init(databaseURL: URL) {
		self.init(url: databaseURL.deletingLastPathComponent())
	}
}

public extension URL {
	/// Creates the folder of the item that the file belongs to. Fails without the vault's folder, because the vault was removed then, and nothing would ever remove a file from a folder that comes back.
	func createItemFolder() throws {
		do {
			try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: false)
		} catch CocoaError.fileWriteFileExists {
			// The item usually has its folder already, and another access can create it at any time.
		}
	}
}

extension URL {
	/// Whether the file has a name that Foundation gives the temporary file of an atomic write. Such a file lies beside the one that it is about to replace, and stays there if the app is ended before that.
	var isTemporaryFileOfASave: Bool {
		let name = lastPathComponent
		// The first form comes from `_amkrtemp`. The second one is the fallback, e.g., for a name that would become too long.
		return name.wholeMatch(of: #/.+\.sb-[0-9a-f]{8}-[0-9A-Za-z]{6}/#) != nil || name.wholeMatch(of: #/\.dat\.nosync[0-9A-F]+\.[0-9A-Za-z]{6}/#) != nil
	}
}

private extension URL {
	/// Doesn't follow a symbolic link. `nil` if nothing is there.
	func getFileType() throws -> URLFileResourceType? {
		do {
			return try resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType
		} catch CocoaError.fileReadNoSuchFile {
			return nil
		}
	}

	/// iOS writes such a file for an item whose contents aren't on the device. Its name can only be derived from the file that it stands for.
	var isPlaceholderOfTheSystem: Bool {
		let (prefix, suffix) = (".", ".icloud")
		let name = lastPathComponent
		guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else {
			return false
		}
		let fileURL = deletingLastPathComponent().appendingPathComponent(String(name.dropFirst(prefix.count).dropLast(suffix.count)), isDirectory: false)
		return NSFileProviderManager.placeholderURL(for: fileURL).lastPathComponent == name
	}
}
