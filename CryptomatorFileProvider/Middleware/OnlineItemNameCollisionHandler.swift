//
//  OnlineItemNameCollisionHandler.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 25.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

class OnlineItemNameCollisionHandler<T>: WorkflowMiddleware {
	private let itemMetadataManager: ItemMetadataManager
	private var next: AnyWorkflowMiddleware<T>?

	init(itemMetadataManager: ItemMetadataManager) {
		self.itemMetadataManager = itemMetadataManager
	}

	func setNext(_ next: AnyWorkflowMiddleware<T>) {
		self.next = next
	}

	func getNext() throws -> AnyWorkflowMiddleware<T> {
		guard let nextMiddleware = next else {
			throw WorkflowMiddlewareError.missingMiddleware
		}
		return nextMiddleware
	}

	func execute(task: CloudTask) async throws -> T {
		let nextMiddleware = try getNext()
		do {
			return try await nextMiddleware.execute(task: task)
		} catch {
			guard case CloudProviderError.itemAlreadyExists = error else {
				throw error
			}
			// Must precede `cloudPathCollisionUpdate`, which already writes the renamed path onto the row.
			guard task.onlineCollisionDisposition == .renameAndRetry else {
				throw error
			}
			let refreshedTask = try cloudPathCollisionUpdate(for: task)
			return try await nextMiddleware.execute(task: refreshedTask)
		}
	}

	func cloudPathCollisionUpdate(for task: CloudTask) throws -> CloudTask {
		let collisionFreeCloudPath = task.cloudPath.createCollisionCloudPath()
		let refreshedTask: CloudTask
		switch task {
		case let uploadTask as UploadTask:
			refreshedTask = uploadTask.with(cloudPath: collisionFreeCloudPath)
		case let folderCreationTask as FolderCreationTask:
			refreshedTask = folderCreationTask.with(cloudPath: collisionFreeCloudPath)
		default:
			throw FileProviderAdapterError.unsupportedItemType
		}
		guard let itemID = task.itemMetadata.id else {
			throw DBManagerError.nonSavedItemMetadata
		}
		try itemMetadataManager.setName(to: collisionFreeCloudPath.lastPathComponent, forItemWithID: itemID)
		return refreshedTask
	}
}
