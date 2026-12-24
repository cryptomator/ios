//
//  ItemEnumerationTaskExecutor.swift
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
import GRDB

class ItemEnumerationTaskExecutor: WorkflowMiddleware {
	private var next: AnyWorkflowMiddleware<FileProviderItemList>?

	func setNext(_ next: AnyWorkflowMiddleware<FileProviderItemList>) {
		self.next = next
	}

	func getNext() throws -> AnyWorkflowMiddleware<FileProviderItemList> {
		guard let nextMiddleware = next else {
			throw WorkflowMiddlewareError.missingMiddleware
		}
		return nextMiddleware
	}

	private let itemMetadataManager: ItemMetadataManager
	private let cachedFileManager: CachedFileManager
	private let uploadTaskManager: UploadTaskManager
	private let reparentTaskManager: ReparentTaskManager
	private let deletionTaskManager: DeletionTaskManager
	private let itemEnumerationTaskManager: ItemEnumerationTaskManager
	private let deleteItemHelper: DeleteItemHelper
	private let provider: CloudProvider
	private let domainIdentifier: NSFileProviderDomainIdentifier
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let onItemsRemoved: (@Sendable ([Int64]) -> Void)?
	private let onListingDeferred: (@Sendable (Set<Int64>) -> Void)?

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     itemMetadataManager: ItemMetadataManager,
	     cachedFileManager: CachedFileManager,
	     uploadTaskManager: UploadTaskManager,
	     reparentTaskManager: ReparentTaskManager,
	     deletionTaskManager: DeletionTaskManager,
	     itemEnumerationTaskManager: ItemEnumerationTaskManager,
	     deleteItemHelper: DeleteItemHelper,
	     signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	     onItemsRemoved: (@Sendable ([Int64]) -> Void)? = nil,
	     onListingDeferred: (@Sendable (Set<Int64>) -> Void)? = nil) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.cachedFileManager = cachedFileManager
		self.uploadTaskManager = uploadTaskManager
		self.reparentTaskManager = reparentTaskManager
		self.deletionTaskManager = deletionTaskManager
		self.itemEnumerationTaskManager = itemEnumerationTaskManager
		self.deleteItemHelper = deleteItemHelper
		self.signInStatusManager = signInStatusManager
		self.onItemsRemoved = onItemsRemoved
		self.onListingDeferred = onListingDeferred
	}

	func execute(task: CloudTask) async throws -> FileProviderItemList {
		guard let enumerationTask = task as? ItemEnumerationTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		defer {
			do {
				try itemEnumerationTaskManager.removeTaskRecord(enumerationTask.taskRecord)
			} catch {
				DDLogError("Remove ItemEnumerationTask failed with error: \(error)")
			}
		}
		let itemMetadata = enumerationTask.itemMetadata
		let cloudPath = enumerationTask.cloudPath
		try refuseHiddenItem(itemMetadata)
		// The cloud knows nothing about an item whose creation failed or never ran, so its local rows are all there is. The root
		// is excluded, because its row carries the placeholder flag from the initial migration.
		if itemMetadata.isPlaceholderItem, itemMetadata.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue {
			return try buildPlaceholderItemList(for: itemMetadata)
		}
		switch itemMetadata.type {
		case .folder:
			let taskRecord = enumerationTask.taskRecord
			return try await fetchItemList(folderMetadata: itemMetadata, folderCloudPath: cloudPath, pageToken: taskRecord.pageToken)
		case .file:
			return try await fetchItemMetadata(fileMetadata: itemMetadata, fileCloudPath: cloudPath)
		default:
			DDLogError("Unable to enumerate items on metadata type: \(itemMetadata.type)")
			throw NSFileProviderError(.noSuchItem)
		}
	}

	func fetchItemList(folderMetadata: ItemMetadata, folderCloudPath: CloudPath, pageToken: String?) async throws -> FileProviderItemList {
		do {
			let itemList = try await provider.fetchItemList(forFolderAt: folderCloudPath, withPageToken: pageToken)
			try refuseHiddenItem(folderMetadata)
			if pageToken == nil {
				// Only a first page proves that the cloud accepted the credential, because a continuation page can come from a cache.
				signInStatusManager.clearSignInRequired(forVaultUID: domainIdentifier.rawValue)
				try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: folderMetadata.id!)
			}

			var metadataList = [ItemMetadata]()
			for cloudItem in itemList.items {
				let fileProviderItemMetadata = ItemMetadata(item: cloudItem, withParentID: folderMetadata.id!)
				metadataList.append(fileProviderItemMetadata)
			}
			metadataList = try filterOutWaitingReparentTasks(parentID: folderMetadata.id!, for: metadataList)
			metadataList = try filterOutWaitingDeletionTasks(parentID: folderMetadata.id!, for: metadataList)
			let deferringPlaceholderIDs = try itemMetadataManager.cacheMetadata(metadataList)
			// An item left uncached has no id to show it by. The placeholder whose creation it waits for is appended below and stands in for it.
			metadataList.removeAll { $0.id == nil }
			if !deferringPlaceholderIDs.isEmpty {
				onListingDeferred?(deferringPlaceholderIDs)
			}
			let reparentMetadata = try getReparentMetadata(for: folderMetadata.id!)
			let placeholderMetadata = try itemMetadataManager.getPlaceholderMetadata(withParentID: folderMetadata.id!)
			try metadataList.append(contentsOf: filterOutItemsWithDeletionRecord(from: reparentMetadata + placeholderMetadata))
			let nextPage = itemList.nextPageToken.map { NSFileProviderPage(Data($0.utf8)) }
			if nextPage == nil {
				let keptMetadata = try cleanUpNoLongerInTheCloudExistingItems(insideParentID: folderMetadata.id!)
				try metadataList.append(contentsOf: filterOutItemsWithDeletionRecord(from: keptMetadata))
				try itemMetadataManager.setLastEnumeratedAt(Date(), forItemWithID: folderMetadata.id!)
			}
			let items = try FileProviderItem.items(from: metadataList, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
			return FileProviderItemList(items: items, nextPageToken: nextPage)
		} catch let error where error.isNoInternetConnectionError && pageToken == nil {
			return try buildOfflineItemList(folderMetadata: folderMetadata, folderCloudPath: folderCloudPath, originalError: error)
		}
	}

	private func buildOfflineItemList(folderMetadata: ItemMetadata, folderCloudPath: CloudPath, originalError: Error) throws -> FileProviderItemList {
		guard folderMetadata.lastEnumeratedAt != nil else {
			throw originalError
		}
		do {
			// The children of a folder deleted during the failed fetch carry no records of their own, so the cached list's filter would still serve them.
			try refuseHiddenItem(folderMetadata)
			let itemList = try buildCachedItemList(folderMetadata: folderMetadata)
			DDLogInfo("Offline fallback: serving \(itemList.items.count) cached items for folder \(folderCloudPath.path)")
			return itemList
		} catch {
			DDLogError("Offline fallback failed for folder \(folderCloudPath.path): \(error)")
			throw error
		}
	}

	private func buildPlaceholderItemList(for itemMetadata: ItemMetadata) throws -> FileProviderItemList {
		if itemMetadata.type == .folder {
			return try buildCachedItemList(folderMetadata: itemMetadata)
		}
		let items = try FileProviderItem.items(from: [itemMetadata], domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
		return FileProviderItemList(items: items, nextPageToken: nil)
	}

	private func buildCachedItemList(folderMetadata: ItemMetadata) throws -> FileProviderItemList {
		let cachedMetadata = try filterOutItemsWithDeletionRecord(from: itemMetadataManager.getCachedMetadata(withParentID: folderMetadata.id!))
		let items = try FileProviderItem.items(from: cachedMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
		return FileProviderItemList(items: items, nextPageToken: nil)
	}

	func getReparentMetadata(for parentID: Int64) throws -> [ItemMetadata] {
		let reparentTasks = try reparentTaskManager.getTaskRecordsForItemsWhichAreSoon(in: parentID)
		return try itemMetadataManager.getCachedMetadata(forIDs: reparentTasks.map { $0.correspondingItem })
	}

	func filterOutWaitingReparentTasks(parentID: Int64, for itemMetadata: [ItemMetadata]) throws -> [ItemMetadata] {
		let runningReparentTasks = try reparentTaskManager.getTaskRecordsForItemsWhichWere(in: parentID)
		return itemMetadata.filter { element in
			!runningReparentTasks.contains { $0.oldParentID == element.parentID && $0.sourceCloudPath.lastPathComponent == element.name }
		}
	}

	/**
	 Matches the rows the folder holds rather than the folders the records name, because a refused move puts an item whose deletion waits behind it back at its source.

	 A placeholder whose creation failed hides nothing, because the cloud item of its name belongs to another item.
	 */
	func filterOutWaitingDeletionTasks(parentID: Int64, for itemMetadata: [ItemMetadata]) throws -> [ItemMetadata] {
		let pendingDeletionItemIDs = try Set(deletionTaskManager.getAllTaskRecords().map { $0.correspondingItem })
		guard !pendingDeletionItemIDs.isEmpty else {
			return itemMetadata
		}
		let hiddenNames = try Set(itemMetadataManager.getCachedMetadata(withParentID: parentID)
			.filter { pendingDeletionItemIDs.contains($0.id!) && !($0.isPlaceholderItem && $0.statusCode == .uploadError) }
			.map { $0.name })
		return itemMetadata.filter { element in
			!hiddenNames.contains(element.name)
		}
	}

	/// Keyed on the row's own id, because a row can sit in another folder than the one its record names.
	private func filterOutItemsWithDeletionRecord(from itemMetadata: [ItemMetadata]) throws -> [ItemMetadata] {
		guard !itemMetadata.isEmpty else {
			return itemMetadata
		}
		let pendingDeletionItemIDs = try Set(deletionTaskManager.getAllTaskRecords().map { $0.correspondingItem })
		return itemMetadata.filter { !pendingDeletionItemIDs.contains($0.id!) }
	}

	/// Checked again after every network wait, because a deletion admitted meanwhile hides the item, and caching rows under it would show them again.
	private func refuseHiddenItem(_ itemMetadata: ItemMetadata) throws {
		if try deletionTaskManager.hasPendingDeletion(onItemOrAncestorOf: itemMetadata.id!) {
			throw CloudProviderError.itemNotFound
		}
	}

	func fetchItemMetadata(fileMetadata: ItemMetadata, fileCloudPath: CloudPath) async throws -> FileProviderItemList {
		let cloudItem: CloudItemMetadata
		do {
			cloudItem = try await provider.fetchItemMetadata(at: fileCloudPath)
		} catch where error.isUnauthorizedError {
			// A refused file doesn't mark the account, so as `notAuthenticated` it would make Files ask for an unlock.
			throw CocoaError(.fileReadNoPermission)
		}
		// The row is left out of the reconciler's pool while its deletion is pending, so caching would insert a second row.
		try refuseHiddenItem(fileMetadata)
		let fileProviderItemMetadata = ItemMetadata(item: cloudItem, withParentID: fileMetadata.parentID)
		try itemMetadataManager.cacheMetadata(fileProviderItemMetadata)
		assert(fileProviderItemMetadata.id == fileMetadata.id)
		let localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: fileProviderItemMetadata)
		let uploadTask = try uploadTaskManager.getTaskRecord(for: fileProviderItemMetadata)
		let item = FileProviderItem(metadata: fileProviderItemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, error: uploadTask?.failedWithError)
		return FileProviderItemList(items: [item], nextPageToken: nil)
	}

	/// - Returns: The files that stay because they hold an unsent edit. A folder that stays for a file below it is left out, because the cloud can't list it.
	@discardableResult
	func cleanUpNoLongerInTheCloudExistingItems(insideParentID parentID: Int64) throws -> [ItemMetadata] {
		let outdatedItems = try itemMetadataManager.getMaybeOutdatedItems(withParentID: parentID)
		guard !outdatedItems.isEmpty else {
			return []
		}
		// Keeps a row whose deletion is pending, or that holds one below it, because removing it would take the deleted item's row along. Without that row, the deletion deletes nothing in the cloud and cannot restore the item if the cloud delete fails.
		let pendingDeletionItemIDs = try deletionTaskManager.getIDsOfChildrenHoldingAPendingDeletion(inFolder: parentID)
		// Keeps a row whose move is pending, because the cloud lists it under its new name only once the move ran.
		let pendingMoveItemIDs = try reparentTaskManager.getTaskRecordsForItemsWhichAreSoon(in: parentID).map { $0.correspondingItem }
		let pendingItemIDs = pendingDeletionItemIDs.union(pendingMoveItemIDs)
		var keptFiles = [ItemMetadata]()
		var removedItemIDs = [Int64]()
		// Reports the removals already committed when a later one ends the loop with an error.
		defer {
			if !removedItemIDs.isEmpty {
				onItemsRemoved?(removedItemIDs)
			}
		}
		for outdatedItem in outdatedItems where !pendingItemIDs.contains(outdatedItem.id!) {
			do {
				try removedItemIDs.append(contentsOf: deleteItemHelper.removeItemFromCache(outdatedItem))
				try itemMetadataManager.removeItemMetadata(with: outdatedItem.id!)
				removedItemIDs.append(outdatedItem.id!)
			} catch CachedFileManagerError.fileHasUnsyncedEdits {
				// TODO: A folder which contains files with unsynced edits shouldn't be just "ignored". They will never successfully sync and need a recovery strategy.
				DDLogError("Removing outdated item \(outdatedItem.id!) with type \(outdatedItem.type) failed due to having unsynced edits")
				if outdatedItem.type == .file {
					keptFiles.append(outdatedItem)
				}
			}
		}
		// The row of a failed upload can say uploaded, which would hide Retry.
		for (keptFile, taskRecord) in try zip(keptFiles, uploadTaskManager.getTaskRecords(for: keptFiles)) {
			keptFile.statusCode = taskRecord?.itemStatus ?? keptFile.statusCode
		}
		return keptFiles
	}
}
