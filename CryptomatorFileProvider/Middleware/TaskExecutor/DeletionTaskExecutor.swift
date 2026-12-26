//
//  DeletionTaskExecutor.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import Foundation

class DeletionTaskExecutor: WorkflowMiddleware {
	private var next: AnyWorkflowMiddleware<Void>?
	private let provider: CloudProvider
	private let itemMetadataManager: ItemMetadataManager
	private let deletionTaskManager: DeletionTaskManager
	private let uploadTaskManager: UploadTaskManager
	private let moveLeftoverLock: MoveLeftoverLockGeneration?
	private let onItemsRemoved: (@Sendable ([Int64]) -> Void)?

	init(provider: CloudProvider, itemMetadataManager: ItemMetadataManager, deletionTaskManager: DeletionTaskManager, uploadTaskManager: UploadTaskManager, moveLeftoverLock: MoveLeftoverLockGeneration?, onItemsRemoved: (@Sendable ([Int64]) -> Void)? = nil) {
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.deletionTaskManager = deletionTaskManager
		self.uploadTaskManager = uploadTaskManager
		self.moveLeftoverLock = moveLeftoverLock
		self.onItemsRemoved = onItemsRemoved
	}

	/// Decides from the row as it stands once the deletion holds its path, because an upload, folder creation or move that ran before it can have changed it. Only an item that was lost when Files asked for the deletion counts as lost whatever its row says now.
	func execute(task: CloudTask) async throws {
		guard let deletionTask = task as? DeletionTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		guard let itemMetadata = try getItemStillWhereItWasDeleted(deletionTask) else {
			// Another item can hold the path in the cloud by now, so nothing is deleted there.
			DDLogInfo("Deleted item \(deletionTask.taskRecord.correspondingItem) was already removed locally")
			return
		}
		if deletionTask.wasLostWhenRequested {
			DDLogInfo("Deleted item \(itemMetadata.id ?? -1) was lost when it was deleted, so only its local copy is removed")
		} else if try hasNothingInTheCloud(itemMetadata) {
			DDLogInfo("Deleted item \(itemMetadata.id ?? -1) has nothing in the cloud, so only its local copy is removed")
		} else if deletionTask.confirmsAbsenceOnly {
			try await confirmAbsence(at: deletionTask.cloudPath)
		} else {
			do {
				try await deleteItemInCloud(itemMetadata, at: deletionTask.cloudPath)
			} catch CloudProviderError.itemNotFound where itemMetadata.type == .file {
				// Only for a file: a vault provider also throws it for a folder that exists but can't be listed.
				DDLogInfo("Deleted item \(itemMetadata.id ?? -1) was already gone in the cloud")
			}
		}
		removeLocalCopies(of: deletionTask)
	}

	/**
	 A deletion queued behind the item's move, upload or folder creation can find the item gone from the task's path, and another item can hold that path then. A refused move puts the item back at its source, and a name collision renames it.

	 Only the item's own parent and name count, because moving an ancestor changes the item's path in the database before that move reaches the cloud. Returns `nil` when an ancestor's deletion already removed the row.

	 A failed move can have canceled the deletion, because the cloud can still hold the moved item in the folder, see `ReparentTaskManager.cancelDeletion(ofFolderLeftBy:)`. The record is missing then, and the function throws.
	 */
	private func getItemStillWhereItWasDeleted(_ deletionTask: DeletionTask) throws -> ItemMetadata? {
		guard let currentMetadata = try itemMetadataManager.getCachedMetadata(for: deletionTask.taskRecord.correspondingItem) else {
			return nil
		}
		if !deletionTask.taskRecord.matchesPosition(of: currentMetadata) {
			throw FileProviderAdapterError.itemMovedSinceDeletion
		}
		guard try deletionTaskManager.getTaskRecord(for: deletionTask.taskRecord.correspondingItem) == deletionTask.taskRecord else {
			throw FileProviderAdapterError.deletionCanceled
		}
		return currentMetadata
	}

	/**
	 While the placeholder flag is set, a cloud object at the path can belong to another item, because only the item's own upload or folder creation clears the flag.

	 A recorded name collision counts too. It covers a failed import that an earlier version turned into a folder's row, which has no flag.

	 A lost item is gone from the cloud, and a delete at its old path could hit the original in a folder that another device renamed, see `ItemMetadata.isGoneFromTheCloud`.
	 */
	private func hasNothingInTheCloud(_ itemMetadata: ItemMetadata) throws -> Bool {
		if try itemMetadata.isPlaceholderItem || itemMetadataManager.isLost(itemWithID: itemMetadata.id!) {
			return true
		}
		return try uploadTaskManager.getTaskRecord(for: itemMetadata)?.failed(with: .filenameCollision) ?? false
	}

	/// For a record that an earlier process or adapter left behind: the cloud delete may or may not have run, so only the item's absence finishes it.
	private func confirmAbsence(at cloudPath: CloudPath) async throws {
		do {
			_ = try await provider.fetchItemMetadata(at: cloudPath)
		} catch CloudProviderError.itemNotFound {
			return
		}
		throw FileProviderAdapterError.deletionNotConfirmed
	}

	/// Does not throw, because the deletion has nothing left to do in the cloud and restoring the item would show it again. The record keeps it hidden until the next adapter creation checks the deletion.
	private func removeLocalCopies(of deletionTask: DeletionTask) {
		let itemID = deletionTask.taskRecord.correspondingItem
		do {
			guard let removedItemIDs = try deletionTaskManager.finishDeletion(deletionTask.taskRecord) else {
				DDLogInfo("Deleted item \(itemID) had its record replaced or removed meanwhile")
				return
			}
			onItemsRemoved?(removedItemIDs)
		} catch {
			DDLogError("Removing the local copies of deleted item \(itemID) failed with \(error.domainAndCode)")
		}
	}

	private func deleteItemInCloud(_ itemMetadata: ItemMetadata, at cloudPath: CloudPath) async throws {
		switch itemMetadata.type {
		case .file:
			try await provider.deleteFile(at: cloudPath)
		case .folder:
			if let moveLeftoverLock = moveLeftoverLock {
				try await moveLeftoverLock.lock.withFolderMutation(token: moveLeftoverLock.token, refusal: .folderDeletionLocked(name: itemMetadata.name)) { _ in
					try await deleteFolderConfirmingAbsence(itemMetadata, at: cloudPath)
				}
			} else {
				try await deleteFolderConfirmingAbsence(itemMetadata, at: cloudPath)
			}
		default:
			throw FileProviderAdapterError.unsupportedItemType
		}
	}

	/// `itemNotFound` counts as deleted, because the folder can be gone already: the cloud never created a folder whose creation failed, and the cleanup that runs before a delete in a locked vault can remove its reference. A metadata read has to confirm it, because `deleteFolder` also throws `itemNotFound` for a folder that exists but can't be listed.
	private func deleteFolderConfirmingAbsence(_ itemMetadata: ItemMetadata, at cloudPath: CloudPath) async throws {
		do {
			try await provider.deleteFolder(at: cloudPath)
		} catch CloudProviderError.itemNotFound {
			do {
				_ = try await provider.fetchItemMetadata(at: cloudPath)
			} catch CloudProviderError.itemNotFound {
				DDLogInfo("Deleted folder \(itemMetadata.id ?? -1) was already gone in the cloud")
				return
			}
			throw CloudProviderError.itemNotFound
		}
	}

	func setNext(_ next: AnyWorkflowMiddleware<Void>) {
		self.next = next
	}

	func getNext() throws -> AnyWorkflowMiddleware<Void> {
		guard let nextMiddleware = next else {
			throw WorkflowMiddlewareError.missingMiddleware
		}
		return nextMiddleware
	}
}
