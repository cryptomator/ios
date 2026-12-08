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
	private let uploadTaskManager: UploadTaskManager
	private let domainIdentifier: NSFileProviderDomainIdentifier
	private let moveLeftoverLock: MoveLeftoverLockGeneration?
	@Dependency(\.permissionProvider) private var permissionProvider

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     reparentTaskManager: ReparentTaskManager,
	     itemMetadataManager: ItemMetadataManager,
	     cachedFileManager: CachedFileManager,
	     uploadTaskManager: UploadTaskManager,
	     moveLeftoverLock: MoveLeftoverLockGeneration?) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.reparentTaskManager = reparentTaskManager
		self.itemMetadataManager = itemMetadataManager
		self.cachedFileManager = cachedFileManager
		self.uploadTaskManager = uploadTaskManager
		self.moveLeftoverLock = moveLeftoverLock
	}

	/**
	 Moves the item in the cloud.

	 - Precondition: The passed task is a `ReparentTask`.
	 - Precondition: The `ItemMetadata` associated with the `identifier` exists in the database.
	 - Precondition: The `ReparentTask` associated with the `identifier` exists in the database.
	 - Postcondition: Unless a later move of the item replaced the task record, the item in the cloud has the same parent folder and name as in the database.
	 - Postcondition: Unless a later move of the item replaced the task record, the `ItemMetadata` entry associated with the `identifier` has the `statusCode` its upload record implies: `.isUploaded` without one.
	 */
	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let reparentTask = task as? ReparentTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		do {
			try await moveItemInCloud(reparentTask: reparentTask)
		} catch let FolderMoveError.committed(underlying) {
			DDLogInfo("Moving item \(reparentTask.taskRecord.correspondingItem) failed after it began, so it stays at its target until a cleanup resolves its leftovers")
			throw underlying
		} catch {
			guard Self.isRefusedBeforeMoving(error), let restoredItemMetadata = try reparentTaskManager.restoreItem(afterRejectedMove: reparentTask.taskRecord) else {
				throw error
			}
			DDLogInfo("Moving item \(reparentTask.taskRecord.correspondingItem) was refused with \(error), so it was put back at its source")
			return makeItem(for: restoredItemMetadata)
		}
		// A later move that replaced the record owns the item now.
		guard let itemMetadata = try reparentTaskManager.finishMove(reparentTask.taskRecord) ?? itemMetadataManager.getCachedMetadata(for: reparentTask.taskRecord.correspondingItem) else {
			throw NSFileProviderError(.noSuchItem)
		}
		return makeItem(for: itemMetadata)
	}

	/// Leaves out what it cannot read instead of throwing, because the move's outcome is already saved.
	/// Carries a failed upload's error, because Files offers Retry on an `.uploadError` item only together with the error.
	private func makeItem(for itemMetadata: ItemMetadata) -> FileProviderItem {
		var localCachedFileInfo: LocalCachedFileInfo?
		do {
			localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: itemMetadata)
		} catch {
			DDLogError("Getting the cached file info of moved item \(itemMetadata.id ?? -1) failed with error: \(error)")
		}
		var uploadError: Error?
		do {
			uploadError = try uploadTaskManager.getTaskRecord(for: itemMetadata)?.failedWithError
		} catch {
			DDLogError("Getting the upload task of moved item \(itemMetadata.id ?? -1) failed with error: \(error)")
		}
		return FileProviderItem(metadata: itemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, error: uploadError)
	}

	/// A provider throws `invalidPath` before sending any request, and a bound folder move rethrows `itemAlreadyExists` unwrapped only before its commit point, so the move copied nothing.
	private static func isRefusedBeforeMoving(_ error: Error) -> Bool {
		switch error {
		case CloudProviderError.itemAlreadyExists, CloudProviderError.invalidPath, MoveLeftoverLockError.folderMoveLocked:
			return true
		default:
			return false
		}
	}

	/// A move that completed with leftovers at its source counts as done, because its target is complete and usable.
	private func moveItemInCloud(reparentTask: ReparentTask) async throws {
		let sourceCloudPath = reparentTask.taskRecord.sourceCloudPath
		let targetCloudPath = reparentTask.taskRecord.targetCloudPath
		do {
			switch reparentTask.itemMetadata.type {
			case .folder:
				if let moveLeftoverLock = moveLeftoverLock {
					try await moveLeftoverLock.lock.moveFolder(from: sourceCloudPath, to: targetCloudPath, name: reparentTask.itemMetadata.name, token: moveLeftoverLock.token)
				} else {
					try await provider.moveFolder(from: sourceCloudPath, to: targetCloudPath)
				}
			case .file:
				try await provider.moveFile(from: sourceCloudPath, to: targetCloudPath)
			default:
				throw FileProviderAdapterError.unsupportedItemType
			}
		} catch CloudProviderError.moveCompletedWithSourceRemaining {
			DDLogInfo("Moved item \(reparentTask.taskRecord.correspondingItem), but leftovers remain at its source")
		}
	}
}
