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
	private let provider: CloudProvider
	private let domainIdentifier: NSFileProviderDomainIdentifier
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let folderScans: FolderScans
	private let onItemsRemoved: (@Sendable ([Int64]) -> Void)?
	private let onListingDeferred: (@Sendable (Set<Int64>) -> Void)?
	private let onFoldersChanged: (@Sendable (Set<Int64>) -> Void)?
	private let beforeEditRegistration: EditRegistrationPreparation?
	private static let batchSize = 500
	/// Bounds the size of the page tokens, which repeat the waiting items. The page that reaches it may go beyond it.
	private static let maxWaitingItemCount = 1000

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     itemMetadataManager: ItemMetadataManager,
	     cachedFileManager: CachedFileManager,
	     uploadTaskManager: UploadTaskManager,
	     reparentTaskManager: ReparentTaskManager,
	     deletionTaskManager: DeletionTaskManager,
	     itemEnumerationTaskManager: ItemEnumerationTaskManager,
	     signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	     folderScans: FolderScans = .shared,
	     onItemsRemoved: (@Sendable ([Int64]) -> Void)? = nil,
	     onListingDeferred: (@Sendable (Set<Int64>) -> Void)? = nil,
	     onFoldersChanged: (@Sendable (Set<Int64>) -> Void)? = nil,
	     beforeEditRegistration: EditRegistrationPreparation? = nil) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.cachedFileManager = cachedFileManager
		self.uploadTaskManager = uploadTaskManager
		self.reparentTaskManager = reparentTaskManager
		self.deletionTaskManager = deletionTaskManager
		self.itemEnumerationTaskManager = itemEnumerationTaskManager
		self.signInStatusManager = signInStatusManager
		self.folderScans = folderScans
		self.onItemsRemoved = onItemsRemoved
		self.onListingDeferred = onListingDeferred
		self.onFoldersChanged = onFoldersChanged
		self.beforeEditRegistration = beforeEditRegistration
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
		if let itemList = try buildItemListIfLost(itemMetadata, pageToken: pageToken) {
			return itemList
		}
		// The cloud knows nothing about an item whose creation failed or never ran, so its local rows are all there is. The root
		// is excluded, because its row carries the placeholder flag from the initial migration.
		if itemMetadata.isPlaceholderItem, itemMetadata.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue {
			return try buildLocalItemList(for: itemMetadata)
		}
		do {
			return try await fetchItemList(of: itemMetadata, cloudPath: cloudPath, pageToken: pageToken)
		} catch {
			// Another listing can have found the item lost during the request, which can fail for the same reason.
			try refuseHiddenItem(itemMetadata)
			guard let itemList = try buildItemListIfLost(itemMetadata, pageToken: pageToken) else {
				throw error
			}
			return itemList
		}
	}

	private func fetchItemList(of itemMetadata: ItemMetadata, cloudPath: CloudPath, pageToken: ListingPageToken?) async throws -> FileProviderItemList {
		switch itemMetadata.type {
		case .folder:
			guard case let .cloud(scan, token) = pageToken else {
				return try await fetchFirstPage(folderMetadata: itemMetadata, folderCloudPath: cloudPath)
			}
			let itemList = try await provider.fetchItemList(forFolderAt: cloudPath, withPageToken: token)
			try refuseHiddenItem(itemMetadata)
			try refuseLostItem(itemMetadata)
			return try cacheAndBuildItemList(from: itemList, folderMetadata: itemMetadata, scan: scan)
		case .file:
			return try await fetchItemMetadata(fileMetadata: itemMetadata, fileCloudPath: cloudPath)
		default:
			DDLogError("Unable to enumerate items on metadata type: \(itemMetadata.type)")
			throw NSFileProviderError(.noSuchItem)
		}
	}

	private func fetchFirstPage(folderMetadata: ItemMetadata, folderCloudPath: CloudPath) async throws -> FileProviderItemList {
		let folderID = folderMetadata.id!
		let scan = CloudScan(id: UUID().uuidString)
		let previousOwner = folderScans.owner(ofFolderWithID: folderID, in: domainIdentifier)
		do {
			let itemList = try await provider.fetchItemList(forFolderAt: folderCloudPath, withPageToken: nil)
			try refuseHiddenItem(folderMetadata)
			// Only a first page proves that the cloud accepted the credential, because a continuation page can come from a cache.
			signInStatusManager.clearSignInRequired(forVaultUID: domainIdentifier.rawValue)
			try refuseLostItem(folderMetadata)
			// Another scan that flagged the rows during the fetch can have seen newer items than this page holds.
			if folderScans.takeOwnership(ofFolderWithID: folderID, in: domainIdentifier, for: scan.id, from: previousOwner) {
				try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: folderID)
			}
			return try cacheAndBuildItemList(from: itemList, folderMetadata: folderMetadata, scan: scan)
		} catch let error where error.isNoInternetConnectionError {
			return try buildOfflineItemList(folderMetadata: folderMetadata, originalError: error)
		}
	}

	/**
	 Only the scan that owns the folder lets an item wait or claim an outdated row (see `CaseMatching`), because the flags of another scan don't tell what this one has listed.

	 Must stay free of suspension points, so that the scan still owns the folder when the clean-up runs.
	 */
	private func cacheAndBuildItemList(from itemList: CloudItemList, folderMetadata: ItemMetadata, scan: CloudScan) throws -> FileProviderItemList {
		let folderID = folderMetadata.id!
		let ownsFolder = folderScans.owner(ofFolderWithID: folderID, in: domainIdentifier) == scan.id
		var scan = scan
		scan.hasItemLookupFailures = scan.hasItemLookupFailures || itemList.hasItemLookupFailures
		var listedIdentities = Set<WaitingItem.Identity>()
		// Some clouds can hold several items of one name. The one listed last counts, on one page as well as across pages.
		var metadataList: [ItemMetadata] = itemList.items.map { ItemMetadata(item: $0, withParentID: folderID) }
			.reversed()
			.filter { listedIdentities.insert(WaitingItem($0).identity).inserted }
			.reversed()
		scan.waitingItems.removeAll { listedIdentities.contains($0.identity) }
		let caseMatching: CaseMatching
		if itemList.nextPageToken == nil {
			metadataList = scan.waitingItems.map { $0.itemMetadata(withParentID: folderID) } + metadataList
			caseMatching = ownsFolder ? .claim(hasItemLookupFailures: scan.hasItemLookupFailures) : .insert
		} else {
			caseMatching = ownsFolder && scan.waitingItems.count < Self.maxWaitingItemCount ? .wait : .insert
		}
		metadataList = try filterOutWaitingReparentTasks(parentID: folderID, for: metadataList)
		metadataList = try filterOutWaitingDeletionTasks(parentID: folderID, for: metadataList)
		let cacheResult = try itemMetadataManager.cacheListedMetadata(metadataList, caseMatching: caseMatching, mayReturnLostFolders: ownsFolder)
		scan.waitingItems += cacheResult.waitingMetadata.map(WaitingItem.init)
		// An item left uncached has no id to show it by. If it waits for a placeholder's creation, that placeholder is appended below and stands in for it. Otherwise it comes with the last page.
		metadataList.removeAll { $0.id == nil }
		if !cacheResult.deferringPlaceholderIDs.isEmpty {
			onListingDeferred?(cacheResult.deferringPlaceholderIDs)
		}
		if !cacheResult.returnedFolderIDs.isEmpty {
			onFoldersChanged?(cacheResult.returnedFolderIDs)
		}
		let reparentMetadata = try getReparentMetadata(for: folderID)
		let placeholderMetadata = try itemMetadataManager.getPlaceholderMetadata(withParentID: folderID)
		try metadataList.append(contentsOf: filterOutItemsWithDeletionRecord(from: reparentMetadata + placeholderMetadata))
		let nextPageToken = itemList.nextPageToken.map { ListingPageToken.cloud(scan, token: $0) }
		if nextPageToken == nil {
			if ownsFolder {
				try cleanUpNoLongerInTheCloudExistingItems(insideParentID: folderID, hasItemLookupFailures: scan.hasItemLookupFailures)
			}
			let listedItemIDs = Set(metadataList.compactMap(\.id))
			try metadataList.append(contentsOf: getFilesWithUnsentEdit(inFolder: folderID, excluding: listedItemIDs))
			try metadataList.append(contentsOf: itemMetadataManager.getFoldersGoneFromTheCloud(withParentID: folderID).filter { !listedItemIDs.contains($0.id!) })
			try itemMetadataManager.setLastEnumeratedAt(Date(), forItemWithID: folderID)
		}
		return try buildItemList(from: metadataList, nextPageToken: nextPageToken)
	}

	private func buildItemList(from metadataList: [ItemMetadata], nextPageToken: ListingPageToken?) throws -> FileProviderItemList {
		let items = try FileProviderItem.items(from: metadataList, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
		return try FileProviderItemList(items: items, nextPageToken: nextPageToken?.stringValue)
	}

	private func buildOfflineItemList(folderMetadata: ItemMetadata, originalError: Error) throws -> FileProviderItemList {
		guard folderMetadata.lastEnumeratedAt != nil else {
			throw originalError
		}
		do {
			// The children of a folder deleted during the failed fetch carry no records of their own, so the cached list's filter would still serve them.
			try refuseHiddenItem(folderMetadata)
			let itemList = try buildCachedItemList(folderMetadata: folderMetadata)
			DDLogInfo("Offline fallback: serving \(itemList.items.count) cached items for folder \(folderMetadata.id ?? -1)")
			return itemList
		} catch {
			DDLogError("Offline fallback failed for folder \(folderMetadata.id ?? -1): \(error)")
			throw error
		}
	}

	/// Checked after every network wait, because the answer to a request that began earlier would store vanished items below the folder. An item whose row the clean-up removed meanwhile counts as well. For a lost item, `execute(task:)` then answers from the local rows or has the listing start over.
	private func refuseLostItem(_ itemMetadata: ItemMetadata) throws {
		if try itemMetadataManager.getCachedMetadata(for: itemMetadata.id!) == nil || itemMetadataManager.isLost(itemWithID: itemMetadata.id!) {
			throw CloudProviderError.itemNotFound
		}
	}

	/// Returns `nil` unless the item is lost. Otherwise lists it from its current row. A listing whose earlier pages came from the cloud has to start over, so that it doesn't mix both.
	private func buildItemListIfLost(_ itemMetadata: ItemMetadata, pageToken: ListingPageToken?) throws -> FileProviderItemList? {
		guard try itemMetadataManager.isLost(itemWithID: itemMetadata.id!) else {
			return nil
		}
		guard pageToken == nil else {
			throw CloudProviderError.pageTokenInvalid
		}
		guard let currentMetadata = try itemMetadataManager.getCachedMetadata(for: itemMetadata.id!) else {
			throw CloudProviderError.itemNotFound
		}
		return try buildLocalItemList(for: currentMetadata)
	}

	private func buildLocalItemList(for itemMetadata: ItemMetadata) throws -> FileProviderItemList {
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
		try refuseLostItem(fileMetadata)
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
		let item = FileProviderItem(metadata: fileProviderItemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, uploadTask: uploadTask)
		return FileProviderItemList(items: [item], nextPageToken: nil)
	}

	/**
	 Removes the folder's items that the listing didn't contain. A file that holds an unsent edit stays, and a folder with something below it that exists on this device alone becomes a lost folder, see `CachedFileManager.removeVanishedItem(withID:)`.

	 - Parameter hasItemLookupFailures: Whether the listing lacked an item whose lookup failed. An outdated item that can be the missing one then stays, too.
	 */
	func cleanUpNoLongerInTheCloudExistingItems(insideParentID parentID: Int64, hasItemLookupFailures: Bool = false) throws {
		// Keeps a row whose deletion is pending, or that holds one below it, because removing it would take the deleted item's row along. Without that row, the deletion deletes nothing in the cloud and cannot restore the item if the cloud delete fails.
		let pendingDeletionItemIDs = try deletionTaskManager.getIDsOfChildrenHoldingAPendingDeletion(inFolder: parentID)
		// Keeps a row whose move is pending, because the cloud lists it under its new name only once the move ran.
		let pendingMoveItemIDs = try reparentTaskManager.getTaskRecordsForItemsWhichAreSoon(in: parentID).map { $0.correspondingItem }
		let pendingItemIDs = pendingDeletionItemIDs.union(pendingMoveItemIDs)
		var removedItemIDs = [Int64]()
		var changedFolderIDs = Set<Int64>()
		// Reports the changes already committed when a later one ends the loop with an error.
		defer {
			if !removedItemIDs.isEmpty {
				onItemsRemoved?(removedItemIDs)
			}
			if !changedFolderIDs.isEmpty {
				onFoldersChanged?(changedFolderIDs)
			}
		}
		try forEachBatch({ try itemMetadataManager.getMaybeOutdatedItems(withParentID: parentID, afterID: $0, limit: $1) }, { outdatedItems in
			var keptFiles = [ItemMetadata]()
			let keptItemIDs = try hasItemLookupFailures ? pendingItemIDs.union(getIDsOfPossiblyUnlistedItems(among: outdatedItems, inFolder: parentID)) : pendingItemIDs
			let vanishedItems = outdatedItems.filter { !keptItemIDs.contains($0.id!) }
			let removedFileIDs = try removeFilesWithoutLocalContent(withIDs: vanishedItems.filter { $0.type != .folder }.map { $0.id! })
			removedItemIDs.append(contentsOf: removedFileIDs)
			let removedFileIDSet = Set(removedFileIDs)
			for vanishedItem in vanishedItems where !removedFileIDSet.contains(vanishedItem.id!) {
				do {
					beforeEditRegistration?()
					let removal = try cachedFileManager.removeVanishedItem(withID: vanishedItem.id!)
					removedItemIDs.append(contentsOf: removal.removedIDs)
					changedFolderIDs.formUnion(removal.changedFolderIDs)
					if removal.removedIDs.contains(vanishedItem.id!) {
						continue
					}
					DDLogInfo("Outdated item \(vanishedItem.id!) with type \(vanishedItem.type) stays, because it holds something that exists on this device alone")
				} catch CachedFileManagerError.fileHasUnsyncedEdits {
					DDLogError("Removing outdated item \(vanishedItem.id!) with type \(vanishedItem.type) failed due to having unsynced edits")
				}
				if vanishedItem.type == .file {
					keptFiles.append(vanishedItem)
				}
			}
			try recordNameCollisions(of: keptFiles, inFolder: parentID)
		})
	}

	/// Returns the ids of the removed rows. Removes none if a file can't be ruled out as a save that was never reported, because `CachedFileManager.removeVanishedItem(withID:)` then decides for each item.
	private func removeFilesWithoutLocalContent(withIDs ids: [Int64]) throws -> [Int64] {
		do {
			try cachedFileManager.trackFilesOnDisk(ofEvictedItemsAmongIDs: ids)
		} catch let error where !(error is DatabaseError) {
			DDLogError("Looking for unsent edits of evicted files failed with \(error)")
			return []
		}
		// One write for all of them, because the working set is read again after every write.
		return try itemMetadataManager.removeFilesWithoutLocalContent(withIDs: ids)
	}

	/// Leaves out an item whose name a listed item of another type has, because from vault format 7 on both have the same path in the cloud. In vault format 6, their paths differ, so the clean-up can remove the row of an item that still exists.
	private func getIDsOfPossiblyUnlistedItems(among outdatedItems: [ItemMetadata], inFolder parentID: Int64) throws -> Set<Int64> {
		let candidates = outdatedItems.filter(\.canHaveShortenedName)
		let listedNamesakes = try getListedItems(named: candidates.map(\.name), inFolder: parentID)
		let possiblyUnlistedItems = candidates.filter { candidate in
			!listedNamesakes.contains { $0.type != candidate.type && $0.name == candidate.name }
		}
		return Set(possiblyUnlistedItems.map { $0.id! })
	}

	/// Without the collision, the upload or the deletion of a file whose name a folder took would act on that folder.
	private func recordNameCollisions(of files: [ItemMetadata], inFolder parentID: Int64) throws {
		let takenNames = try Set(getListedItems(named: files.map(\.name), inFolder: parentID).filter { $0.type != .file }.map(\.name))
		for file in files where takenNames.contains(file.name) {
			DDLogInfo("Item \(file.id!) keeps its unsent edit beside a folder that took its name")
			_ = try uploadTaskManager.recordFailure(forItemWithID: file.id!, savedFileURL: nil, error: NSFileProviderError(.filenameCollision) as NSError)
		}
	}

	/// Returns the items with one of the names, also by case alone, except placeholders and rows still flagged as maybe outdated. An item whose move or rename is pending is among them, although the cloud doesn't list it under that name yet.
	private func getListedItems(named names: [String], inFolder parentID: Int64) throws -> [ItemMetadata] {
		guard !names.isEmpty else {
			return []
		}
		return try itemMetadataManager.getCachedMetadata(withParentID: parentID, matching: names).filter { !$0.isPlaceholderItem && !$0.isMaybeOutdated }
	}

	/**
	 Returns the folder's files that a clean-up leaves in place although the cloud may no longer list them, by the conditions of `CachedFileManager.removeVanishedItem(withID:)`. An imported file that never reached the cloud is a placeholder, which every page of the listing gets anyway.

	 Doesn't ask whether a file is flagged as maybe outdated, because an older listing that overlaps this one can have cleared the flag. A file that the cloud still lists can therefore be among them.
	 */
	private func getFilesWithUnsentEdit(inFolder folderID: Int64, excluding listedItemIDs: Set<Int64>) throws -> [ItemMetadata] {
		var filesWithUnsentEdit = [ItemMetadata]()
		try forEachBatch({ try itemMetadataManager.getFilesWithLocalContent(withParentID: folderID, afterID: $0, limit: $1) }, { filesWithLocalContent in
			let files = filesWithLocalContent.filter { !listedItemIDs.contains($0.id!) }
			// The unreported edits come first, because an edit registered in between no longer counts as unreported and gets its upload task record in the same write.
			let idsWithUnreportedEdit = try cachedFileManager.getIDsOfItemsThatMayHoldUnreportedEdit(among: files.map { $0.id! })
			let taskRecords = try uploadTaskManager.getTaskRecords(for: files)
			for (file, taskRecord) in zip(files, taskRecords) {
				if let taskRecord = taskRecord {
					// The row of a failed upload can say uploaded, which would hide Retry.
					file.statusCode = taskRecord.itemStatus
					filesWithUnsentEdit.append(file)
				} else if idsWithUnreportedEdit.contains(file.id!) {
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
enum ListingPageToken: Codable, Equatable {
	case cloud(CloudScan, token: String)
	case cached(afterID: Int64)

	init(_ string: String) throws {
		guard let pageToken = try? JSONDecoder().decode(Self.self, from: Data(string.utf8)) else {
			throw CloudProviderError.pageTokenInvalid
		}
		self = pageToken
	}

	var stringValue: String {
		get throws {
			return try String(data: JSONEncoder().encode(self), encoding: .utf8)!
		}
	}
}

/// What a listing from the cloud has found out up to one of its pages.
struct CloudScan: Codable, Equatable {
	/// Tells each page whether its listing may rely on which rows are flagged as maybe outdated, see `FolderScans`.
	let id: String
	var waitingItems = [WaitingItem]()
	/// Whether any page lacked an item, see `CloudItemList.hasItemLookupFailures`.
	var hasItemLookupFailures = false
}

/// A listed item that waits for the listing's last page, see `CaseMatching.wait`. Its keys are short, because every later page token repeats it.
struct WaitingItem: Codable, Equatable {
	struct Identity: Hashable {
		let name: String
		let type: CloudItemType
	}

	let name: String
	let type: CloudItemType
	let size: Int?
	let lastModifiedDate: Date?

	private enum CodingKeys: String, CodingKey {
		case name = "n"
		case type = "t"
		case size = "s"
		case lastModifiedDate = "d"
	}

	init(_ itemMetadata: ItemMetadata) {
		self.name = itemMetadata.name
		self.type = itemMetadata.type
		self.size = itemMetadata.size
		self.lastModifiedDate = itemMetadata.lastModifiedDate
	}

	var identity: Identity {
		return Identity(name: name, type: type)
	}

	func itemMetadata(withParentID parentID: Int64) -> ItemMetadata {
		return ItemMetadata(name: name, type: type, size: size, parentID: parentID, lastModifiedDate: lastModifiedDate, statusCode: .isUploaded, isPlaceholderItem: false)
	}
}
