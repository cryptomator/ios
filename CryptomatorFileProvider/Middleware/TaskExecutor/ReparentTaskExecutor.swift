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

private enum MoveEndRetryDelaysKey: DependencyKey {
	static let liveValue: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]

	#if DEBUG
	static let testValue = liveValue.map { _ in Duration.zero }
	#endif
}

extension DependencyValues {
	/// How long to wait before each further try of the database write that ends a move.
	var moveEndRetryDelays: [Duration] {
		get { self[MoveEndRetryDelaysKey.self] }
		set { self[MoveEndRetryDelaysKey.self] = newValue }
	}
}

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
	private let dependency: WorkflowDependency
	private let onDeletionsCancelled: (@Sendable ([DeletionTaskRecord]) -> Void)?
	@Dependency(\.permissionProvider) private var permissionProvider
	@Dependency(\.moveEndRetryDelays) private var moveEndRetryDelays

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     reparentTaskManager: ReparentTaskManager,
	     itemMetadataManager: ItemMetadataManager,
	     cachedFileManager: CachedFileManager,
	     uploadTaskManager: UploadTaskManager,
	     moveLeftoverLock: MoveLeftoverLockGeneration?,
	     dependency: WorkflowDependency,
	     onDeletionsCancelled: (@Sendable ([DeletionTaskRecord]) -> Void)? = nil) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.reparentTaskManager = reparentTaskManager
		self.itemMetadataManager = itemMetadataManager
		self.cachedFileManager = cachedFileManager
		self.uploadTaskManager = uploadTaskManager
		self.moveLeftoverLock = moveLeftoverLock
		self.dependency = dependency
		self.onDeletionsCancelled = onDeletionsCancelled
	}

	private enum Outcome {
		case moved
		/// Only a lookup shows that the item is at its target, which doesn't prove whose item it is.
		case foundAtTarget
		case nameTaken
		case noRecord
	}

	/// Where the cloud holds the item, and the folder that the item goes to.
	private struct Route {
		let itemMetadata: ItemMetadata
		let sourceCloudPath: CloudPath
		let targetFolderCloudPath: CloudPath
		let provider: LostFolderGuard
		/// The folders on both paths.
		let folderIDs: Set<Int64>

		func targetCloudPath(of taskRecord: ReparentTaskRecord) -> CloudPath {
			return targetFolderCloudPath.appendingPathComponent(taskRecord.targetPlace.name)
		}
	}

	/// The move failed, and the cloud can hold the item at its target already, or another one at its source.
	private struct UnlocatedItemError: Error {
		let underlying: Error
	}

	/**
	 Moves the item in the cloud and ends its task record, whatever the outcome.

	 A move whose target name is taken is tried once more under a name with a collision suffix. Any other failed move puts the item back at its source, unless a lookup finds it at its target or its old folder has no row anymore.

	 - Precondition: The passed task is a `ReparentTask`, and its workflow holds the locks of the move. Only the current record counts, because a folder creation that the move waited for can have changed the source name, and another move can have put the item back.
	 - Postcondition: The task record is gone, unless the write that ends it failed. The item then counts as being at its source until the record is settled.
	 - Postcondition: Unless that write failed, the `ItemMetadata` entry has the `statusCode` its upload record implies: `.isUploaded` without one, or `.uploadError` for a folder whose creation failed.
	 - Throws: The error of a failed move, also if the item was put back. A refused move throws only if its item couldn't go back or is gone, and otherwise returns the item. Without a failed move, it throws `noSuchItem` if the item is gone, or the error of the write that ends the record.
	 */
	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let reparentTask = task as? ReparentTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		var taskRecord = reparentTask.taskRecord
		let outcome: Outcome
		do {
			outcome = try await moveItemInCloud(&taskRecord, isInterrupted: reparentTask.isInterrupted)
		} catch let FolderMoveError.committed(underlying) {
			_ = try await putBack(taskRecord, after: underlying, cancellingDeletions: true)
			throw underlying
		} catch let error as UnlocatedItemError {
			return try await putBack(taskRecord, after: error.underlying, cancellingDeletions: true)
		} catch {
			return try await putBack(taskRecord, after: error, cancellingDeletions: false)
		}
		switch outcome {
		case .moved:
			return try await finish(taskRecord, cancellingDeletions: false)
		case .foundAtTarget:
			DDLogInfo("Moved item \(taskRecord.correspondingItem) was found at its target")
			return try await finish(taskRecord, cancellingDeletions: true)
		case .nameTaken:
			return try await putBack(taskRecord, after: CloudProviderError.itemAlreadyExists, cancellingDeletions: false)
		case .noRecord:
			DDLogInfo("The move of item \(taskRecord.correspondingItem) was already settled")
			return try await getItemWithoutMove(taskRecord)
		}
	}

	// MARK: Outcome

	/// Tries again while the move still holds its locks, because the item counts as being at its source for as long as the record exists.
	private func writeWithRetries<T>(ofItemWithID itemID: Int64, _ write: () throws -> T) async throws -> T {
		for delay in moveEndRetryDelays {
			do {
				return try write()
			} catch {
				DDLogError("The write after the move of item \(itemID) failed with \(error), so it is tried again")
				try? await Task.sleep(for: delay)
			}
		}
		return try write()
	}

	private func finish(_ taskRecord: ReparentTaskRecord, cancellingDeletions: Bool) async throws -> FileProviderItem {
		let settledMove: SettledMove?
		do {
			settledMove = try await writeWithRetries(ofItemWithID: taskRecord.correspondingItem) {
				try reparentTaskManager.finishMove(taskRecord, cancellingDeletions: cancellingDeletions)
			}
		} catch {
			DDLogError("Ending the move of item \(taskRecord.correspondingItem) failed with \(error)")
			throw error
		}
		if let settledMove = settledMove {
			keep(settledMove.keptItems)
			return makeItem(for: settledMove.itemMetadata)
		}
		guard let itemMetadata = try itemMetadataManager.getCachedMetadata(for: taskRecord.correspondingItem) else {
			throw NSFileProviderError(.noSuchItem)
		}
		return makeItem(for: itemMetadata)
	}

	/// Returns the item only if the move was refused and the item is back at its source or was settled by another move. Otherwise it throws the error, which has to reach the error mapper.
	private func putBack(_ taskRecord: ReparentTaskRecord, after error: Error, cancellingDeletions: Bool) async throws -> FileProviderItem {
		let outcome: FailedMoveOutcome
		do {
			outcome = try await writeWithRetries(ofItemWithID: taskRecord.correspondingItem) {
				try reparentTaskManager.restoreItem(afterFailedMove: taskRecord, cancellingDeletions: cancellingDeletions)
			}
		} catch let databaseError {
			DDLogError("Putting item \(taskRecord.correspondingItem) back after its move had failed with \(error) failed with \(databaseError)")
			throw error
		}
		let item: FileProviderItem?
		switch outcome {
		case let .restored(settledMove):
			DDLogError("Moving item \(taskRecord.correspondingItem) failed with \(error), so it was put back at its source")
			keep(settledMove.keptItems)
			item = makeItem(for: settledMove.itemMetadata)
		case let .leftAtTarget(settledMove):
			DDLogError("Moving item \(taskRecord.correspondingItem) failed with \(error), but it can't go back to its source")
			keep(settledMove.keptItems)
			item = nil
		case .noRecord:
			item = try? await getItemWithoutMove(taskRecord)
		}
		guard Self.isRefusal(error), let item = item else {
			throw error
		}
		return item
	}

	/// If only the record is gone, the item is already settled. If its row is gone as well, the cloud can still hold the item in the folder that it had left, so the deletions of that folder and of those above it are cancelled.
	private func getItemWithoutMove(_ taskRecord: ReparentTaskRecord) async throws -> FileProviderItem {
		if let itemMetadata = try itemMetadataManager.getCachedMetadata(for: taskRecord.correspondingItem) {
			return makeItem(for: itemMetadata)
		}
		do {
			let keptItems = try await writeWithRetries(ofItemWithID: taskRecord.correspondingItem) {
				try reparentTaskManager.cancelDeletions(ofFolderWithID: taskRecord.oldParentID, leftFor: taskRecord.newParentID)
			}
			keep(keptItems)
		} catch {
			DDLogError("Canceling the deletion of the folder that item \(taskRecord.correspondingItem) had left failed with \(error)")
		}
		throw NSFileProviderError(.noSuchItem)
	}

	private func makeItem(for itemMetadata: ItemMetadata) -> FileProviderItem {
		return FileProviderItem.item(from: itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
	}

	private func keep(_ keptItems: KeptItems) {
		dependency.waitingDeletions.refuse(ofItemsWithIDs: keptItems.ids)
		if !keptItems.cancelledDeletions.isEmpty {
			onDeletionsCancelled?(keptItems.cancelledDeletions)
		}
	}

	private static func isRefusal(_ error: Error) -> Bool {
		switch error {
		case CloudProviderError.itemAlreadyExists, CloudProviderError.invalidPath, MoveLeftoverLockError.folderMoveLocked, FileProviderAdapterError.unsettledMove:
			return true
		default:
			return false
		}
	}

	// MARK: Move in the Cloud

	/// - Parameter taskRecord: Replaced by the record that the move works with.
	private func moveItemInCloud(_ taskRecord: inout ReparentTaskRecord, isInterrupted: Bool) async throws -> Outcome {
		let itemID = taskRecord.correspondingItem
		let route: Route
		do {
			guard let currentRecord = try reparentTaskManager.getTaskRecord(for: itemID), let itemMetadata = try itemMetadataManager.getCachedMetadata(for: itemID) else {
				return .noRecord
			}
			taskRecord = currentRecord
			guard !itemMetadata.isPlaceholderItem else {
				// Another item can hold the source path in the cloud.
				DDLogInfo("Moved item \(itemID) was never created in the cloud, so it is only moved locally")
				return .moved
			}
			route = try getRoute(of: itemMetadata, movedBy: taskRecord, isInterrupted: isInterrupted)
			if isInterrupted, try await hasMovedBeforeInterruption(taskRecord, along: route) {
				return .foundAtTarget
			}
		} catch where isInterrupted {
			throw UnlocatedItemError(underlying: error)
		}
		let outcome = try await attemptMove(taskRecord, along: route)
		guard case .nameTaken = outcome else {
			return outcome
		}
		DDLogInfo("The new name of item \(itemID) is taken, so it gets a collision suffix")
		let collisionFreeName = taskRecord.targetCloudPath.createCollisionCloudPath().lastPathComponent
		guard let renamedRecord = try reparentTaskManager.changeTargetName(of: taskRecord, to: collisionFreeName) else {
			return .noRecord
		}
		taskRecord = renamedRecord
		return try await attemptMove(taskRecord, along: route)
	}

	private func getRoute(of itemMetadata: ItemMetadata, movedBy taskRecord: ReparentTaskRecord, isInterrupted: Bool) throws -> Route {
		let itemID = taskRecord.correspondingItem
		let position = try itemMetadataManager.getCloudPosition(ofItemWithID: itemID)
		let targetFolderPosition = try itemMetadataManager.getCloudPosition(ofItemWithID: taskRecord.newParentID)
		// A move that this one waited for can have failed, so that the target folder is still below the item in the cloud.
		guard !targetFolderPosition.itemIDs.contains(itemID) else {
			throw CloudProviderError.invalidPath
		}
		// An interrupted move can be settled before those of the folders on both paths, whose records prove nothing until then. It looks those folders up instead before it is sent.
		let folderIDs = Set(position.itemIDs + targetFolderPosition.itemIDs).subtracting([itemID])
		guard try isInterrupted || dependency.provesMoveSources(ofItemsWithIDs: folderIDs, recordedIn: reparentTaskManager) else {
			throw UnlocatedItemError(underlying: FileProviderAdapterError.unsettledMove)
		}
		let provider = LostFolderGuard(provider: provider, itemMetadataManager: itemMetadataManager, itemID: itemID, targetFolderPosition: targetFolderPosition)
		return Route(itemMetadata: itemMetadata, sourceCloudPath: position.cloudPath, targetFolderCloudPath: targetFolderPosition.cloudPath, provider: provider, folderIDs: folderIDs)
	}

	/**
	 Looks up what became of a move that an earlier process left behind, or whose record a failed write left. Returns `false` if the move is still to be sent.

	 The leftover cleanup comes first, because it can remove the source of a folder move that landed.

	 - Throws: `FileProviderAdapterError.unsettledMove` if the lookup is inconclusive, or if the source or the target folder can be the wrong one. An earlier version could record a wrong source, so a move that it admitted isn't sent. Neither is a move through a folder that can already be at the target of its own move. A lookup that fails throws its own error.
	 */
	private func hasMovedBeforeInterruption(_ taskRecord: ReparentTaskRecord, along route: Route) async throws -> Bool {
		if route.itemMetadata.type == .folder, let moveLeftoverLock = moveLeftoverLock {
			_ = await moveLeftoverLock.lock.cleanUp()
		}
		let isAtSource = try await lookUpItem(at: route.sourceCloudPath, through: route.provider) != nil
		let itemAtTarget = try await lookUpItem(at: route.targetCloudPath(of: taskRecord), through: route.provider)
		if !isAtSource, let itemAtTarget = itemAtTarget, try matches(itemAtTarget, route.itemMetadata, movedBy: taskRecord) {
			return true
		}
		guard isAtSource, itemAtTarget == nil, taskRecord.admissionOrder != nil, try await !leadsThroughMovedFolder(route) else {
			throw FileProviderAdapterError.unsettledMove
		}
		return false
	}

	/// Whether a folder on either path can already be at the target of its own move. Another folder can then be at its old place, so this move would start or end in the wrong one. Anything at that target counts, because nothing tells which item it is, unless another item is known to hold the name there still.
	private func leadsThroughMovedFolder(_ route: Route) async throws -> Bool {
		for folderID in route.folderIDs {
			guard let folderRecord = try dependency.getUnprovenMove(ofItemWithID: folderID, recordedIn: reparentTaskManager), try !isTargetNameHeld(folderRecord) else {
				continue
			}
			let targetCloudPath = try itemMetadataManager.getCloudPosition(ofItemWithID: folderRecord.newParentID).cloudPath.appendingPathComponent(folderRecord.targetPlace.name)
			if try await lookUpItem(at: targetCloudPath, through: route.provider) != nil {
				return true
			}
		}
		return false
	}

	private func attemptMove(_ taskRecord: ReparentTaskRecord, along route: Route) async throws -> Outcome {
		guard try !isTargetNameHeld(taskRecord) else {
			return .nameTaken
		}
		do {
			try await sendMove(taskRecord, along: route)
			return .moved
		} catch let error as FolderMoveError {
			// The target can be incomplete, which only the cleanup of the move's entry tells. It also removes what the move left at the source.
			guard await moveLeftoverLock?.lock.cleanUp() == .noEntries, await isFoundAtTarget(taskRecord, along: route) else {
				throw error
			}
			return .foundAtTarget
		} catch CloudProviderError.invalidPath {
			// Thrown before any request that changes the cloud.
			throw CloudProviderError.invalidPath
		} catch let error as MoveLeftoverLockError {
			throw error
		} catch {
			// The answer can have got lost, and a provider may also throw `itemAlreadyExists` for a move that landed already.
			let isAtSource: Bool
			do {
				isAtSource = try await lookUpItem(at: route.sourceCloudPath, through: route.provider) != nil
			} catch let lookupError {
				DDLogError("Looking up the source of item \(taskRecord.correspondingItem) failed with \(lookupError)")
				throw UnlocatedItemError(underlying: error)
			}
			if isAtSource {
				if case CloudProviderError.itemAlreadyExists = error {
					return .nameTaken
				}
				throw error
			}
			guard await isFoundAtTarget(taskRecord, along: route) else {
				throw UnlocatedItemError(underlying: error)
			}
			return .foundAtTarget
		}
	}

	/// A move that completed with leftovers at its source counts as done, because its target is complete and usable.
	private func sendMove(_ taskRecord: ReparentTaskRecord, along route: Route) async throws {
		let sourceCloudPath = route.sourceCloudPath
		let targetCloudPath = route.targetCloudPath(of: taskRecord)
		do {
			switch route.itemMetadata.type {
			case .folder:
				if let moveLeftoverLock = moveLeftoverLock {
					try await moveLeftoverLock.lock.moveFolder(from: sourceCloudPath, to: targetCloudPath, name: taskRecord.targetPlace.name, token: moveLeftoverLock.token, checkBeforeMoving: route.provider.refuseGonePath)
				} else {
					try await route.provider.moveFolder(from: sourceCloudPath, to: targetCloudPath)
				}
			case .file:
				try await route.provider.moveFile(from: sourceCloudPath, to: targetCloudPath)
			default:
				throw FileProviderAdapterError.unsupportedItemType
			}
		} catch CloudProviderError.moveCompletedWithSourceRemaining {
			DDLogInfo("Moved item \(taskRecord.correspondingItem), but leftovers remain at its source")
		}
	}

	// MARK: Lookup

	private func isTargetNameHeld(_ taskRecord: ReparentTaskRecord) throws -> Bool {
		return try itemMetadataManager.isNameHeld(taskRecord.targetPlace.name, inFolder: taskRecord.newParentID, byItemOtherThan: taskRecord.correspondingItem)
	}

	/// A failed lookup counts as not found.
	private func isFoundAtTarget(_ taskRecord: ReparentTaskRecord, along route: Route) async -> Bool {
		do {
			guard let itemAtTarget = try await lookUpItem(at: route.targetCloudPath(of: taskRecord), through: route.provider) else {
				return false
			}
			return try matches(itemAtTarget, route.itemMetadata, movedBy: taskRecord)
		} catch {
			DDLogError("Looking up the target of item \(taskRecord.correspondingItem) failed with \(error)")
			return false
		}
	}

	private func lookUpItem(at cloudPath: CloudPath, through provider: LostFolderGuard) async throws -> CloudItemMetadata? {
		do {
			return try await provider.fetchItemMetadata(at: cloudPath)
		} catch CloudProviderError.itemNotFound {
			return nil
		}
	}

	private func matches(_ cloudItemMetadata: CloudItemMetadata, _ itemMetadata: ItemMetadata, movedBy taskRecord: ReparentTaskRecord) throws -> Bool {
		guard cloudItemMetadata.itemType == itemMetadata.type else {
			return false
		}
		if itemMetadata.type == .file, let cloudSize = cloudItemMetadata.size, let size = itemMetadata.size, cloudSize != size {
			return false
		}
		return try !isTargetNameHeld(taskRecord)
	}
}
