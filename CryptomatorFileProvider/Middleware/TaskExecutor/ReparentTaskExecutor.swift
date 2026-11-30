//
//  ReparentTaskExecutor.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import Foundation

class ReparentTaskExecutor: WorkflowMiddleware {
	private var next: AnyWorkflowMiddleware<FileProviderItem>?

	func setNext(_ next: AnyWorkflowMiddleware<FileProviderItem>) {
		self.next = next
	}

	func getNext() throws -> AnyWorkflowMiddleware<FileProviderItem> {
		guard let nextMiddleware = next else {
			throw WorkflowMiddlewareError.missingMiddleware
		}
		return nextMiddleware
	}

	private let provider: CloudProvider
	private let reparentTaskManager: ReparentTaskManager
	private let itemMetadataManager: ItemMetadataManager
	private let cachedFileManager: CachedFileManager
	private let domainIdentifier: NSFileProviderDomainIdentifier
	private let moveLeftoverLock: VaultMoveLeftoverLock?
	@Dependency(\.permissionProvider) private var permissionProvider

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     reparentTaskManager: ReparentTaskManager,
	     itemMetadataManager: ItemMetadataManager,
	     cachedFileManager: CachedFileManager,
	     moveLeftoverLock: VaultMoveLeftoverLock?) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.reparentTaskManager = reparentTaskManager
		self.itemMetadataManager = itemMetadataManager
		self.cachedFileManager = cachedFileManager
		self.moveLeftoverLock = moveLeftoverLock
	}

	/**
	 Moves the item in the cloud.

	 - Precondition: The passed task is a `ReparentTask`.
	 - Precondition: The `ItemMetadata` associated with the `identifier` exists in the database.
	 - Precondition: The `ReparentTask` associated with the `identifier` exists in the database.
	 - Postcondition: The item in the cloud has the same parent folder and name as in the database.
	 - Postcondition: The `ItemMetadata` entry associated with the `identifier` has the `statusCode == .isUploaded`.
	 - Postcondition: The `ItemMetadata` entry associated with the `identifier` has the `statusCode == .isUploaded`.
	 */
	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let reparentTask = task as? ReparentTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		try await moveItemInCloud(reparentTask: reparentTask)
		let itemMetadata = reparentTask.itemMetadata
		itemMetadata.statusCode = .isUploaded
		try itemMetadataManager.updateMetadata(itemMetadata)
		let localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: itemMetadata)
		try reparentTaskManager.removeTaskRecord(reparentTask.taskRecord)
		return FileProviderItem(metadata: itemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo)
	}

	/// A move that completed with leftovers at its source counts as done, because its target is complete and usable.
	private func moveItemInCloud(reparentTask: ReparentTask) async throws {
		let sourceCloudPath = reparentTask.taskRecord.sourceCloudPath
		let targetCloudPath = reparentTask.taskRecord.targetCloudPath
		switch reparentTask.itemMetadata.type {
		case .file:
			do {
				try await provider.moveFile(from: sourceCloudPath, to: targetCloudPath)
			} catch CloudProviderError.moveCompletedWithSourceRemaining {
				moveLeftoverLock?.recordFileMoveLeftovers()
				logLeftovers(of: reparentTask)
			}
		case .folder:
			let operationID = try moveLeftoverLock?.beginFolderMove()
			var leftoversRemain = false
			defer {
				if let operationID = operationID {
					moveLeftoverLock?.endFolderMove(operationID, leftoversRemain: leftoversRemain)
				}
			}
			do {
				try await provider.moveFolder(from: sourceCloudPath, to: targetCloudPath)
			} catch CloudProviderError.moveCompletedWithSourceRemaining {
				leftoversRemain = true
				logLeftovers(of: reparentTask)
			}
		default:
			throw FileProviderAdapterError.unsupportedItemType
		}
	}

	private func logLeftovers(of reparentTask: ReparentTask) {
		DDLogInfo("Moved item \(reparentTask.taskRecord.correspondingItem), but leftovers remain at its source")
	}
}
