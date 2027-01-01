//
//  CloudPosition.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 01.01.27.
//  Copyright © 2027 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

struct ItemPlace: Hashable {
	let parentID: Int64
	let name: String
}

/// Where the cloud holds an item. An item whose move is pending is still where that move starts, and so is every folder above it.
struct CloudPosition {
	let cloudPath: CloudPath
	/// Has the name and the parent of the item in the cloud, so it must not be written to the database.
	let itemMetadata: ItemMetadata
	/// The item and the folders above it up to the root, in this order. Ends with the old parent of a pending move if that one has no row anymore.
	let itemIDs: [Int64]
	/// Whether a folder above the item was never created in the cloud.
	let isBelowPlaceholder: Bool
}

/// What a task has to lock, so that neither the item nor a folder above it moves while the task runs, whatever the outcome of the admitted moves. Leaves out the target of another move that still waits for its admission, because the database doesn't know that move yet.
struct LockScope: Equatable {
	let itemID: Int64
	/// Where the item's row is, where its pending move starts, and where a new move takes it, as far as they exist. Always empty for the root.
	let itemPlaces: Set<ItemPlace>
	/// Every folder above the item, also above the start of each pending move on the way. Never contains the item, not even in a cycle.
	let folderIDs: Set<Int64>
}
