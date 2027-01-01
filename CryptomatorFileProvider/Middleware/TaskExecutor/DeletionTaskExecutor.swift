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
	private let reparentTaskManager: ReparentTaskManager
	private let uploadTaskManager: UploadTaskManager
	private let moveLeftoverLock: MoveLeftoverLockGeneration?
	private let getIDsOfItemsMovedEarlier: @MainActor () -> Set<Int64>
	private let onItemsRemoved: (@Sendable ([Int64]) -> Void)?

	/// - Parameter getIDsOfItemsMovedEarlier: Returns the items with a move that was requested before the deletion and hasn't ended.
	init(provider: CloudProvider, itemMetadataManager: ItemMetadataManager, deletionTaskManager: DeletionTaskManager, reparentTaskManager: ReparentTaskManager, uploadTaskManager: UploadTaskManager, moveLeftoverLock: MoveLeftoverLockGeneration?, getIDsOfItemsMovedEarlier: @escaping @MainActor () -> Set<Int64>, onItemsRemoved: (@Sendable ([Int64]) -> Void)? = nil) {
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.deletionTaskManager = deletionTaskManager
		self.reparentTaskManager = reparentTaskManager
		self.uploadTaskManager = uploadTaskManager
		self.moveLeftoverLock = moveLeftoverLock
		self.getIDsOfItemsMovedEarlier = getIDsOfItemsMovedEarlier
		self.onItemsRemoved = onItemsRemoved
	}

	/// Decides from the row and the pending moves as they stand once the deletion holds its locks, because an upload, folder creation or move that ran before the deletion can have changed them. Only an item that was lost when Files asked for the deletion counts as lost whatever its row says now.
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
		} else {
			let cloudPath = try getProvenCloudPath(ofItemWithID: itemMetadata.id!)
			if deletionTask.confirmsAbsenceOnly {
				try await confirmAbsence(at: cloudPath)
			} else {
				try await deleteItemInCloud(itemMetadata, at: cloudPath)
			}
		}
		removeLocalCopies(of: deletionTask)
	}

	/**
	 A deletion queued behind the item's move, upload or folder creation can find the item at another place than the one it was deleted at. A refused move puts the item back at its source, and a name collision renames it. Files then shows the item again instead of deleting it there.

	 Only the item's own parent and name count, because a move of a folder above it doesn't change which item was deleted. Returns `nil` when an ancestor's deletion already removed the row.

	 A failed move can have canceled the deletion, because the cloud can still hold the moved item in the folder, see `ReparentTaskManager.restoreItem(afterFailedMove:cancellingDeletions:)`. The record is missing then, and the function throws.

	 It also throws while a move record exists for the item, or for anything that left the item or a folder below it, because the cloud can still hold the moved item there. The deletion waits for the moves that were admitted before it, so such a record usually comes from a failed write or an interruption.

	 The same goes for an item below the folder that is still to leave with a move requested before the deletion. The deletion doesn't wait for that move if it was requested before the item came into the folder.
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
		guard try reparentTaskManager.getTaskRecord(for: deletionTask.taskRecord.correspondingItem) == nil, try !reparentTaskManager.hasMoveRecord(leavingFolderWithID: deletionTask.taskRecord.correspondingItem), try !isLeftByAWaitingMove(currentMetadata) else {
			throw FileProviderAdapterError.unsettledMove
		}
		return currentMetadata
	}

	private func isLeftByAWaitingMove(_ itemMetadata: ItemMetadata) throws -> Bool {
		let movedItemIDs = getIDsOfItemsMovedEarlier()
		guard itemMetadata.type == .folder, !movedItemIDs.isEmpty else {
			return false
		}
		return try !movedItemIDs.isDisjoint(with: itemMetadataManager.getIDsOfDescendants(ofFolderWithID: itemMetadata.id!))
	}

	/// Throws if an earlier version admitted the pending move of a folder above the item, because it could record a wrong source. Another item can be at the path then.
	private func getProvenCloudPath(ofItemWithID id: Int64) throws -> CloudPath {
		let position = try itemMetadataManager.getCloudPosition(ofItemWithID: id)
		let moveRecords = try position.itemIDs.compactMap(reparentTaskManager.getTaskRecord(for:))
		guard moveRecords.allSatisfy({ $0.admissionOrder != nil }) else {
			throw FileProviderAdapterError.unsettledMove
		}
		return position.cloudPath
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

	/// For a cloud delete that didn't find its item, and for a record that an earlier process or adapter left behind, whose cloud delete may not have run. Only the item's absence finishes the deletion then.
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
			DDLogError("Removing the local copies of deleted item \(itemID) failed with \(error)")
		}
	}

	private func deleteItemInCloud(_ itemMetadata: ItemMetadata, at cloudPath: CloudPath) async throws {
		switch itemMetadata.type {
		case .file:
			try await confirmingAbsence(of: itemMetadata, at: cloudPath) {
				try await provider.deleteFile(at: cloudPath)
			}
		case .folder:
			if let moveLeftoverLock = moveLeftoverLock {
				try await moveLeftoverLock.lock.withFolderMutation(token: moveLeftoverLock.token, refusal: .folderDeletionLocked(name: itemMetadata.name)) { _ in
					try await deleteFolder(itemMetadata, at: cloudPath)
				}
			} else {
				try await deleteFolder(itemMetadata, at: cloudPath)
			}
		default:
			throw FileProviderAdapterError.unsupportedItemType
		}
	}

	private func deleteFolder(_ itemMetadata: ItemMetadata, at cloudPath: CloudPath) async throws {
		try await confirmingAbsence(of: itemMetadata, at: cloudPath) {
			try await provider.deleteFolder(at: cloudPath)
		}
	}

	/**
	 `itemNotFound` counts as deleted only once a metadata read confirms it. The item can be gone already, because another device deleted it, or because the move leftover cleanup before a folder's deletion removed its reference.

	 But a vault provider also throws it for a folder that exists but can't be listed, and for a file whose folder another device replaced, although the new folder can hold a file of that name.
	 */
	private func confirmingAbsence(of itemMetadata: ItemMetadata, at cloudPath: CloudPath, _ delete: () async throws -> Void) async throws {
		do {
			try await delete()
		} catch CloudProviderError.itemNotFound {
			try await confirmAbsence(at: cloudPath)
			DDLogInfo("Deleted item \(itemMetadata.id ?? -1) was already gone in the cloud")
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
