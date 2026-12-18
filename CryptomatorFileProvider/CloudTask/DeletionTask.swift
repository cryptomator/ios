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
	let confirmsAbsenceOnly: Bool

	init(taskRecord: DeletionTaskRecord, itemMetadata: ItemMetadata, cloudPath: CloudPath, confirmsAbsenceOnly: Bool = false) {
		self.taskRecord = taskRecord
		self.itemMetadata = itemMetadata
		self.cloudPath = cloudPath
		self.confirmsAbsenceOnly = confirmsAbsenceOnly
	}
}
