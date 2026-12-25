//
//  FolderScans.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation
import os

/**
 Which scan flagged the rows of a folder as maybe outdated last, across every adapter of a vault.

 Listings of one folder can overlap. Only the scan that flagged the rows last has seen every page since, so only that scan may remove those still flagged, or give one to an item that matches it by case alone. For any other scan, such a row can belong to an item that it already listed on an earlier page. A force lock leaves the old adapter's listing running, so this outlives an adapter.
 */
final class FolderScans: Sendable {
	static let shared = FolderScans()

	private struct Folder: Hashable {
		let domainIdentifier: NSFileProviderDomainIdentifier
		let folderID: Int64
	}

	private let owners = OSAllocatedUnfairLock(initialState: [Folder: String]())

	func owner(ofFolderWithID folderID: Int64, in domainIdentifier: NSFileProviderDomainIdentifier) -> String? {
		owners.withLock { $0[Folder(domainIdentifier: domainIdentifier, folderID: folderID)] }
	}

	/// Returns `false` and changes nothing when the owner is no longer `previousOwner`, because another scan flagged the rows since that was read.
	func takeOwnership(ofFolderWithID folderID: Int64, in domainIdentifier: NSFileProviderDomainIdentifier, for scanID: String, from previousOwner: String?) -> Bool {
		let folder = Folder(domainIdentifier: domainIdentifier, folderID: folderID)
		return owners.withLock { owners in
			guard owners[folder] == previousOwner else {
				return false
			}
			owners[folder] = scanID
			return true
		}
	}
}
