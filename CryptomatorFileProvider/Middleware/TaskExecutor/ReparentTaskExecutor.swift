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
		do {
			try await moveItemInCloud(reparentTask: reparentTask)
		} catch CloudProviderError.itemAlreadyExists {
			guard let restoredItemMetadata = try reparentTaskManager.restoreItem(afterRejectedMove: reparentTask.taskRecord) else {
				throw CloudProviderError.itemAlreadyExists
			}
			DDLogInfo("Moving item \(reparentTask.taskRecord.correspondingItem) was refused because its target is taken, so it was put back at its source")
			let localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: restoredItemMetadata)
			return FileProviderItem(metadata: restoredItemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo)
		}
		let itemMetadata = reparentTask.itemMetadata
		itemMetadata.statusCode = .isUploaded
		try itemMetadataManager.updateMetadata(itemMetadata)
		let localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: itemMetadata)
		try reparentTaskManager.removeTaskRecord(reparentTask.taskRecord)
		return FileProviderItem(metadata: itemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo)
	}

	/**
	 A move that completed with leftovers at its source counts as done, because its target is complete and usable.

	 File moves hold a lock entry as well, because an item cached as a file can be a folder in the cloud under the same shortened name.
	 */
	private func moveItemInCloud(reparentTask: ReparentTask) async throws {
		let sourceCloudPath = reparentTask.taskRecord.sourceCloudPath
		let targetCloudPath = reparentTask.taskRecord.targetCloudPath
		let itemType = reparentTask.itemMetadata.type
		guard itemType == .file || itemType == .folder else {
			throw FileProviderAdapterError.unsupportedItemType
		}
		let operationID = try moveLeftoverLock?.beginMove()
		var mayHaveLeftovers = true
		defer {
			if let operationID = operationID {
				moveLeftoverLock?.endMove(operationID, mayHaveLeftovers: mayHaveLeftovers)
			}
		}
		do {
			if itemType == .folder {
				try await provider.moveFolder(from: sourceCloudPath, to: targetCloudPath)
			} else {
				try await provider.moveFile(from: sourceCloudPath, to: targetCloudPath)
			}
			mayHaveLeftovers = false
		} catch CloudProviderError.moveCompletedWithSourceRemaining {
			DDLogInfo("Moved item \(reparentTask.taskRecord.correspondingItem), but leftovers remain at its source")
		} catch {
			// Only S3 vaults hold a lock, and S3 checks the target before it copies anything, so this error proves that the move copied nothing. Any other error can follow a partial copy. That includes `CancellationError`, which also reports a request the system cancelled mid-copy.
			mayHaveLeftovers = error as? CloudProviderError != .itemAlreadyExists
			throw error
		}
	}
}
