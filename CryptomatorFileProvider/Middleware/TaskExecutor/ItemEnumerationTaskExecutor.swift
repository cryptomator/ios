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
	private let folderScans: FolderScans
	private let onItemsRemoved: (@Sendable ([Int64]) -> Void)?
	private let onListingDeferred: (@Sendable (Set<Int64>) -> Void)?
	private static let batchSize = 500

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
	     folderScans: FolderScans = .shared,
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
		self.folderScans = folderScans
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
		let pageToken = try enumerationTask.taskRecord.pageToken.map(ListingPageToken.init)
		// Before the placeholder check, because the folder's creation can finish between two pages of its cached list.
		if case let .cached(afterID) = pageToken {
			return try buildCachedItemList(folderMetadata: itemMetadata, afterID: afterID)
		}
		// The cloud knows nothing about an item whose creation failed or never ran, so its local rows are all there is. The root
		// is excluded, because its row carries the placeholder flag from the initial migration.
		if itemMetadata.isPlaceholderItem, itemMetadata.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue {
			return try buildPlaceholderItemList(for: itemMetadata)
		}
		switch itemMetadata.type {
		case .folder:
			guard case let .cloud(scanID, token) = pageToken else {
				return try await fetchFirstPage(folderMetadata: itemMetadata, folderCloudPath: cloudPath)
			}
			let itemList = try await provider.fetchItemList(forFolderAt: cloudPath, withPageToken: token)
			try refuseHiddenItem(itemMetadata)
			return try cacheAndBuildItemList(from: itemList, folderMetadata: itemMetadata, scanID: scanID)
		case .file:
			return try await fetchItemMetadata(fileMetadata: itemMetadata, fileCloudPath: cloudPath)
		default:
			DDLogError("Unable to enumerate items on metadata type: \(itemMetadata.type)")
			throw NSFileProviderError(.noSuchItem)
		}
	}

	private func fetchFirstPage(folderMetadata: ItemMetadata, folderCloudPath: CloudPath) async throws -> FileProviderItemList {
		let folderID = folderMetadata.id!
		let scanID = UUID().uuidString
		let previousOwner = folderScans.owner(ofFolderWithID: folderID, in: domainIdentifier)
		do {
			let itemList = try await provider.fetchItemList(forFolderAt: folderCloudPath, withPageToken: nil)
			try refuseHiddenItem(folderMetadata)
			// Only a first page proves that the cloud accepted the credential, because a continuation page can come from a cache.
			signInStatusManager.clearSignInRequired(forVaultUID: domainIdentifier.rawValue)
			// Another scan that flagged the rows during the fetch can have seen newer items than this page holds.
			if folderScans.takeOwnership(ofFolderWithID: folderID, in: domainIdentifier, for: scanID, from: previousOwner) {
				try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: folderID)
			}
			return try cacheAndBuildItemList(from: itemList, folderMetadata: folderMetadata, scanID: scanID)
		} catch let error where error.isNoInternetConnectionError {
			return try buildOfflineItemList(folderMetadata: folderMetadata, folderCloudPath: folderCloudPath, originalError: error)
		}
	}

	private func cacheAndBuildItemList(from itemList: CloudItemList, folderMetadata: ItemMetadata, scanID: String) throws -> FileProviderItemList {
		let folderID = folderMetadata.id!
		var metadataList = itemList.items.map { ItemMetadata(item: $0, withParentID: folderID) }
		metadataList = try filterOutWaitingReparentTasks(parentID: folderID, for: metadataList)
		metadataList = try filterOutWaitingDeletionTasks(parentID: folderID, for: metadataList)
		let deferringPlaceholderIDs = try itemMetadataManager.cacheMetadata(metadataList)
		// An item left uncached has no id to show it by. The placeholder whose creation it waits for is appended below and stands in for it.
		metadataList.removeAll { $0.id == nil }
		if !deferringPlaceholderIDs.isEmpty {
			onListingDeferred?(deferringPlaceholderIDs)
		}
		let reparentMetadata = try getReparentMetadata(for: folderID)
		let placeholderMetadata = try itemMetadataManager.getPlaceholderMetadata(withParentID: folderID)
		try metadataList.append(contentsOf: filterOutItemsWithDeletionRecord(from: reparentMetadata + placeholderMetadata))
		let nextPageToken = itemList.nextPageToken.map { ListingPageToken.cloud(scanID: scanID, token: $0) }
		if nextPageToken == nil {
			if folderScans.owner(ofFolderWithID: folderID, in: domainIdentifier) == scanID {
				try cleanUpNoLongerInTheCloudExistingItems(insideParentID: folderID)
			}
			try metadataList.append(contentsOf: getFilesWithUnsentEdit(inFolder: folderID, excluding: Set(metadataList.compactMap(\.id))))
			try itemMetadataManager.setLastEnumeratedAt(Date(), forItemWithID: folderID)
		}
		return try buildItemList(from: metadataList, nextPageToken: nextPageToken)
	}

	private func buildItemList(from metadataList: [ItemMetadata], nextPageToken: ListingPageToken?) throws -> FileProviderItemList {
		let items = try FileProviderItem.items(from: metadataList, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
		return FileProviderItemList(items: items, nextPageToken: nextPageToken?.stringValue)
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
		return try buildItemList(from: [itemMetadata], nextPageToken: nil)
	}

	private func buildCachedItemList(folderMetadata: ItemMetadata, afterID: Int64? = nil) throws -> FileProviderItemList {
		// The extra row tells whether another page follows.
		let cachedMetadata = try itemMetadataManager.getVisibleCachedMetadata(withParentID: folderMetadata.id!, afterID: afterID, limit: Self.batchSize + 1)
		let pageMetadata = Array(cachedMetadata.prefix(Self.batchSize))
		let hasNextPage = cachedMetadata.count > pageMetadata.count
		return try buildItemList(from: pageMetadata, nextPageToken: hasNextPage ? .cached(afterID: pageMetadata.last!.id!) : nil)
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
		let pendingDeletionItemIDs = try deletionTaskManager.getAllTaskRecords().map { $0.correspondingItem }
		guard !pendingDeletionItemIDs.isEmpty else {
			return itemMetadata
		}
		let hiddenNames = try Set(itemMetadataManager.getCachedMetadata(forIDs: pendingDeletionItemIDs)
			.filter { $0.parentID == parentID && !($0.isPlaceholderItem && $0.statusCode == .uploadError) }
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
		guard let currentMetadata = try itemMetadataManager.getCachedMetadata(for: fileMetadata.id!) else {
			throw CloudProviderError.itemNotFound
		}
		// If the item was renamed or moved meanwhile, caching the answer would insert a second row at its old place.
		guard currentMetadata.name == fileMetadata.name, currentMetadata.parentID == fileMetadata.parentID else {
			return try buildItemList(from: [currentMetadata], nextPageToken: nil)
		}
		// Neither a folder that took the name nor the file that a failed import collided with is the item's own.
		guard cloudItem.itemType == fileMetadata.type, !currentMetadata.isPlaceholderItem else {
			throw CloudProviderError.itemNotFound
		}
		let fileProviderItemMetadata = ItemMetadata(item: cloudItem, withParentID: fileMetadata.parentID)
		try itemMetadataManager.cacheMetadata(fileProviderItemMetadata)
		assert(fileProviderItemMetadata.id == fileMetadata.id)
		let localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: fileProviderItemMetadata)
		let uploadTask = try uploadTaskManager.getTaskRecord(for: fileProviderItemMetadata)
		let item = FileProviderItem(metadata: fileProviderItemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, error: uploadTask?.failedWithError)
		return FileProviderItemList(items: [item], nextPageToken: nil)
	}

	/// Leaves a file in place that holds an unsent edit, and a folder with such a file below it.
	func cleanUpNoLongerInTheCloudExistingItems(insideParentID parentID: Int64) throws {
		// Keeps a row whose deletion is pending, or that holds one below it, because removing it would take the deleted item's row along. Without that row, the deletion deletes nothing in the cloud and cannot restore the item if the cloud delete fails.
		let pendingDeletionItemIDs = try deletionTaskManager.getIDsOfChildrenHoldingAPendingDeletion(inFolder: parentID)
		// Keeps a row whose move is pending, because the cloud lists it under its new name only once the move ran.
		let pendingMoveItemIDs = try reparentTaskManager.getTaskRecordsForItemsWhichAreSoon(in: parentID).map { $0.correspondingItem }
		let pendingItemIDs = pendingDeletionItemIDs.union(pendingMoveItemIDs)
		var removedItemIDs = [Int64]()
		// Reports the removals already committed when a later one ends the loop with an error.
		defer {
			if !removedItemIDs.isEmpty {
				onItemsRemoved?(removedItemIDs)
			}
		}
		try forEachBatch({ try itemMetadataManager.getMaybeOutdatedItems(withParentID: parentID, afterID: $0, limit: $1) }, { outdatedItems in
			var keptFiles = [ItemMetadata]()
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
			try recordNameCollisions(of: keptFiles, inFolder: parentID)
		})
	}

	/// Without the collision, the upload or the deletion of a file whose name a folder took would act on that folder.
	private func recordNameCollisions(of files: [ItemMetadata], inFolder parentID: Int64) throws {
		guard !files.isEmpty else {
			return
		}
		let namesakes = try itemMetadataManager.getCachedMetadata(withParentID: parentID, matching: files.map(\.name))
		// A row that is still flagged isn't in the cloud either.
		let takenNames = Set(namesakes.filter { $0.type != .file && !$0.isPlaceholderItem && !$0.isMaybeOutdated }.map(\.name))
		for file in files where takenNames.contains(file.name) {
			DDLogInfo("Item \(file.id!) keeps its unsent edit beside a folder that took its name")
			_ = try uploadTaskManager.recordFailure(forItemWithID: file.id!, savedFileURL: nil, error: NSFileProviderError(.filenameCollision) as NSError)
		}
	}

	/**
	 Returns the folder's files that a clean-up leaves in place although the cloud may no longer list them, by the condition under which `CachedFileManager.removeCachedFile(for:)` refuses.

	 Doesn't ask whether a file is flagged as maybe outdated, because an older listing that overlaps this one can have cleared the flag. A file that the cloud still lists can therefore be among them.
	 */
	private func getFilesWithUnsentEdit(inFolder folderID: Int64, excluding listedItemIDs: Set<Int64>) throws -> [ItemMetadata] {
		var filesWithUnsentEdit = [ItemMetadata]()
		try forEachBatch({ try itemMetadataManager.getFilesWithLocalContent(withParentID: folderID, afterID: $0, limit: $1) }, { files in
			// The cached files come first, because an edit registered in between moves their date on and gets its upload task record in the same write.
			let cachedFiles = try cachedFileManager.getLocalCachedFileInfo(for: files)
			let taskRecords = try uploadTaskManager.getTaskRecords(for: files)
			for (file, (taskRecord, cachedFile)) in zip(files, zip(taskRecords, cachedFiles)) where !listedItemIDs.contains(file.id!) {
				if let taskRecord = taskRecord {
					// The row of a failed upload can say uploaded, which would hide Retry.
					file.statusCode = taskRecord.itemStatus
					filesWithUnsentEdit.append(file)
				} else if let cachedFile = cachedFile, (try? cachedFile.mayHoldUnreportedEdit(at: cachedFile.localURL)) != false {
					filesWithUnsentEdit.append(file)
				}
			}
		})
		return filesWithUnsentEdit
	}

	/// Keeps only one batch of rows in memory, because the extension's memory doesn't hold all rows of a big folder.
	private func forEachBatch(_ fetchBatch: (_ afterID: Int64?, _ limit: Int) throws -> [ItemMetadata], _ body: ([ItemMetadata]) throws -> Void) throws {
		var batch = try fetchBatch(nil, Self.batchSize)
		while let lastID = batch.last?.id {
			try body(batch)
			batch = try fetchBatch(lastID, Self.batchSize)
		}
	}
}

/// What a page of a folder's listing hands over to the next one. Its string is opaque to everyone who passes it on.
enum ListingPageToken: Equatable {
	/// `scanID` tells the last page whether its listing may remove outdated rows, see `FolderScans`.
	case cloud(scanID: String, token: String)
	case cached(afterID: Int64)

	init(_ string: String) throws {
		let components = string.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
		if components.count == 3, components[0] == "cloud" {
			self = .cloud(scanID: components[1], token: components[2])
		} else if components.count == 2, components[0] == "cached", let afterID = Int64(components[1]) {
			self = .cached(afterID: afterID)
		} else {
			throw CloudProviderError.pageTokenInvalid
		}
	}

	var stringValue: String {
		switch self {
		case let .cloud(scanID, token):
			return "cloud:\(scanID):\(token)"
		case let .cached(afterID):
			return "cached:\(afterID)"
		}
	}
}
