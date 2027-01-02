//
//  ReparentTask.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 22.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore

struct ReparentTask: CloudTask {
	let taskRecord: ReparentTaskRecord
	let itemMetadata: ItemMetadata
	let cloudPath: CloudPath
	/// Whether an earlier process or a failed write left the record behind, so that the cloud has to tell whether the move ran.
	var isInterrupted = false
}
