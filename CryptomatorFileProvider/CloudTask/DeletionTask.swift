//
//  DeletionTask.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 12.09.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore

struct DeletionTask: CloudTask {
	let taskRecord: DeletionTaskRecord
	let itemMetadata: ItemMetadata
	let cloudPath: CloudPath
	/// Only checks that the cloud no longer holds the item, for a record that an earlier process or adapter left behind.
	var confirmsAbsenceOnly = false
	/// Whether the item was lost when Files asked for the deletion, which then leaves the cloud alone, even if a listing has brought the folder back since. Always `false` for a confirmation, because the record doesn't store it.
	var wasLostWhenRequested = false
}
