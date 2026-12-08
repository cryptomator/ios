//
//  DeleteItemHelper.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 31.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Foundation

final class DeleteItemHelper: Sendable {
	private let itemMetadataManager: ItemMetadataManager
	private let cachedFileManager: CachedFileManager

	init(itemMetadataManager: ItemMetadataManager, cachedFileManager: CachedFileManager) {
		self.itemMetadataManager = itemMetadataManager
		self.cachedFileManager = cachedFileManager
	}

	/// Leaves the item's own row in place.
	/// - Returns: The ids of the descendants whose rows were removed.
	func removeItemFromCache(_ item: ItemMetadata) throws -> [Int64] {
		if item.type == .folder {
			return try removeFolderFromCache(item)
		} else if item.type == .file {
			try removeFileFromCache(item)
		}
		return []
	}

	/**
	 Deletes all items contained in the folder from the cache.

	 This includes in particular all subfolders and their contents. Locally cached files contained in this folder are also removed from the device.

	 - Precondition: The passed item is a folder
	 */
	private func removeFolderFromCache(_ folder: ItemMetadata) throws -> [Int64] {
		assert(folder.type == .folder)
		let innerItems = try itemMetadataManager.getAllCachedMetadata(inside: folder)
		for item in innerItems where item.type == .file {
			try removeFileFromCache(item)
		}
		let identifiers = innerItems.map({ $0.id! })
		try itemMetadataManager.removeItemMetadata(identifiers)
		return identifiers
	}

	private func removeFileFromCache(_ file: ItemMetadata) throws {
		assert(file.type == .file)
		try cachedFileManager.removeCachedFile(for: file.id!)
	}
}
