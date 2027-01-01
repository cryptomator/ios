//
//  DownloadTask.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 27.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

struct DownloadTask: CloudTask {
	let taskRecord: DownloadTaskRecord
	let itemMetadata: ItemMetadata
	let cloudPath: CloudPath
	let onURLSessionTaskCreation: URLSessionDownloadTaskCreationHook?

	func resolved(at position: CloudPosition) -> DownloadTask {
		return DownloadTask(taskRecord: taskRecord, itemMetadata: position.itemMetadata, cloudPath: position.cloudPath, onURLSessionTaskCreation: onURLSessionTaskCreation)
	}
}

typealias URLSessionDownloadTaskCreationHook = @concurrent @Sendable (URLSessionDownloadTask) async -> Void
