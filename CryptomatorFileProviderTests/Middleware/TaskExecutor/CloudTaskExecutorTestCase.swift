//
//  CloudTaskExecutorTestCase.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 26.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

@MainActor
class CloudTaskExecutorTestCase: XCTestCase {
	var cloudProviderMock: CustomCloudProviderMock!
	var metadataManagerMock: MetadataManagerMock!
	var cachedFileManagerMock: CachedFileManagerMock!
	var uploadTaskManagerMock: UploadTaskManagerMock!
	var reparentTaskManagerMock: ReparentTaskManagerMock!
	var deletionTaskManagerMock: DeletionTaskManagerMock!
	var itemEnumerationTaskManagerMock: ItemEnumerationTaskManagerMock!
	var downloadTaskManagerMock: DownloadTaskManagerMock!
	var moveLeftoverLockManagerMock: MoveLeftoverLockManagerMock!
	var tmpDirectory: URL!

	override func setUp() async throws {
		try await super.setUp()
		cloudProviderMock = CustomCloudProviderMock()
		metadataManagerMock = MetadataManagerMock()
		cachedFileManagerMock = CachedFileManagerMock()
		cachedFileManagerMock.metadataManager = metadataManagerMock
		metadataManagerMock.cachedFileItemIDs = { [weak cachedFileManagerMock] in
			Set(cachedFileManagerMock?.cachedLocalFileInfo.keys.map { $0 } ?? [])
		}
		uploadTaskManagerMock = UploadTaskManagerMock()
		uploadTaskManagerMock.metadataManager = metadataManagerMock
		uploadTaskManagerMock.cachedFileManager = cachedFileManagerMock
		reparentTaskManagerMock = ReparentTaskManagerMock()
		reparentTaskManagerMock.metadataManager = metadataManagerMock
		deletionTaskManagerMock = DeletionTaskManagerMock()
		reparentTaskManagerMock.deletionTaskManager = deletionTaskManagerMock
		deletionTaskManagerMock.metadataManager = metadataManagerMock
		metadataManagerMock.pendingDeletionItemIDs = { [weak deletionTaskManagerMock] in
			Set(deletionTaskManagerMock?.deletionTasks.keys.map { $0 } ?? [])
		}
		metadataManagerMock.hasPendingDeletionOnItemOrAncestorOf = { [weak deletionTaskManagerMock] id in
			try deletionTaskManagerMock?.hasPendingDeletion(onItemOrAncestorOf: id) ?? false
		}
		metadataManagerMock.moveRecords = { [weak reparentTaskManagerMock] in
			reparentTaskManagerMock?.reparentTasks ?? [:]
		}
		metadataManagerMock.updateMoveRecord = { [weak reparentTaskManagerMock] moveRecord in
			reparentTaskManagerMock?.reparentTasks[moveRecord.correspondingItem] = moveRecord
		}
		itemEnumerationTaskManagerMock = ItemEnumerationTaskManagerMock(itemMetadataManager: metadataManagerMock)
		downloadTaskManagerMock = DownloadTaskManagerMock(itemMetadataManager: metadataManagerMock)
		downloadTaskManagerMock.cachedFileManager = cachedFileManagerMock
		moveLeftoverLockManagerMock = MoveLeftoverLockManagerMock()
		tmpDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: tmpDirectory, withIntermediateDirectories: false, attributes: nil)
	}

	override func tearDown() async throws {
		// A deletion behind a scheduler that never runs it keeps its claim, which would refuse the next test's deletion of the same id.
		for itemID in deletionTaskManagerMock.associatedItemMetadata.keys {
			InFlightDeletions.shared.release(itemID: itemID, in: .test)
		}
		try FileManager.default.removeItem(at: tmpDirectory)
		try await super.tearDown()
	}

	nonisolated static let moveLeftoverLockBinding = MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Vault"))

	/// Each call binds a new instance, as a relaunched extension would.
	func createMoveLeftoverLock() -> VaultMoveLeftoverLock {
		return VaultMoveLeftoverLock(binding: Self.moveLeftoverLockBinding, manager: moveLeftoverLockManagerMock)
	}

	/// Activates `lock` for a new generation, as an unlocked adapter would.
	func activateGeneration(of lock: VaultMoveLeftoverLock, provider: VaultProvider, maintenanceFlag: @escaping @Sendable () -> Bool = { false }) -> MoveLeftoverLockGeneration {
		let token = UUID()
		lock.activate(token: token, provider: provider, maintenanceFlag: maintenanceFlag)
		return MoveLeftoverLockGeneration(lock: lock, token: token)
	}

	func createMoveLeftoverLockGeneration(provider: VaultProvider) -> MoveLeftoverLockGeneration {
		return activateGeneration(of: createMoveLeftoverLock(), provider: provider)
	}

	func makeURLSessionTask() throws -> URLSessionDownloadTask {
		return try URLSession.shared.downloadTask(with: XCTUnwrap(URL(string: "https://example.com/")))
	}

	/// Asserts against the values written to the metadata store, not against the live object.
	func assertPersisted(_ itemMetadata: ItemMetadata, name: String? = nil, statusCode: ItemStatus, file: StaticString = #filePath, line: UInt = #line) throws {
		let id = try XCTUnwrap(itemMetadata.id, "Item has no id", file: file, line: line)
		let snapshot = try XCTUnwrap(metadataManagerMock.persistedSnapshots[id], "Item \(id) was never written to the metadata store", file: file, line: line)
		XCTAssertEqual(statusCode, snapshot.statusCode, "Persisted a different status", file: file, line: line)
		if let name = name {
			XCTAssertEqual(name, snapshot.name, "Persisted a different name", file: file, line: line)
		}
	}

	struct PersistedMetadata: Equatable {
		let name: String
		let statusCode: ItemStatus
		let isMaybeOutdated: Bool
		let isPlaceholderItem: Bool
	}

	/// @unchecked Sendable: test double, never touched concurrently
	class MetadataManagerMock: ItemMetadataManager, @unchecked Sendable {
		var cachedMetadata = [Int64: ItemMetadata]()
		var removedMetadataID = [Int64]()
		var workingSetMetadata = [ItemMetadata]()
		var setTagData = [Int64: Data?]()
		var setFavoriteRank = [Int64: Int64?]()
		var setStatusCode = [Int64: ItemStatus]()
		var setStatusCodeThrowableError: Error?
		/// A `CloudTask` gets its first path from here when it is constructed, and its workflow resolves the path again with `getCloudPosition(ofItemWithID:)`. This therefore records task construction rather than scheduling.
		var getCloudPathForReceivedInvocations = [Int64]()
		/// Thrown by the next `getCachedMetadata(for:)` only.
		var getCachedMetadataForNextThrowableError: Error?
		var getCloudPositionThrowableError: Error?
		var getLockScopeThrowableError: Error?
		/// The items with a deletion record, which the real manager reads from `deletionTasks`.
		var pendingDeletionItemIDs: () -> Set<Int64> = { [] }
		/// The move records by item ID, which the real manager reads from `reparentTasks`.
		var moveRecords: () -> [Int64: ReparentTaskRecord] = { [:] }
		/// Replaces a move record, which the real manager writes to `reparentTasks`.
		var updateMoveRecord: (ReparentTaskRecord) -> Void = { _ in }
		/// Replaces `pendingDeletionItemIDs` in `getVisibleCachedMetadata(for:)`, so that it agrees with a deletion task manager double.
		var hasPendingDeletionOnItemOrAncestorOf: ((Int64) throws -> Bool)?
		/// The upload task records, which the real manager reads from `uploadTasks`.
		var uploadTaskRecords: () -> [UploadTaskRecord] = { [] }
		/// The items with a cached file, which the real manager reads from `cachedFiles`.
		var cachedFileItemIDs: () -> Set<Int64> = { [] }
		/**
		 Field values as they were at the moment of the write.

		 `cachedMetadata` hands back the very `ItemMetadata` instances production mutates, and the real manager decodes fresh
		 objects from GRDB — so an assertion against the live instance passes even when the write never happened or ran before
		 the mutation.
		 */
		private(set) var persistedSnapshots = [Int64: PersistedMetadata]()

		private func recordSnapshot(of metadata: ItemMetadata) {
			guard let id = metadata.id else {
				return
			}
			persistedSnapshots[id] = PersistedMetadata(name: metadata.name, statusCode: metadata.statusCode, isMaybeOutdated: metadata.isMaybeOutdated, isPlaceholderItem: metadata.isPlaceholderItem)
		}

		func cacheMetadata(_ metadata: ItemMetadata) throws {
			_ = try cacheListedMetadata([metadata], caseMatching: .insert, mayReturnLostFolders: false)
		}

		func getCachedMetadata(for identifier: Int64) throws -> ItemMetadata? {
			if let error = getCachedMetadataForNextThrowableError {
				getCachedMetadataForNextThrowableError = nil
				throw error
			}
			return cachedMetadata[identifier]
		}

		func getVisibleCachedMetadata(for id: Int64) throws -> ItemMetadata? {
			guard let metadata = try getCachedMetadata(for: id) else {
				return nil
			}
			let isHidden = try hasPendingDeletionOnItemOrAncestorOf?(id) ?? isHidden(id)
			return isHidden ? nil : metadata
		}

		/// Stands in for a write by a manager that owns the change, such as the move of a row.
		func store(_ metadata: ItemMetadata) {
			if let id = metadata.id {
				cachedMetadata[id] = metadata
			}
			recordSnapshot(of: metadata)
		}

		func cacheListedMetadata(_ itemMetadataList: [ItemMetadata], caseMatching: CaseMatching, mayReturnLostFolders: Bool) throws -> ListingCacheResult {
			let itemMetadataListByParentID = Dictionary(grouping: itemMetadataList, by: { $0.parentID }).sorted { $0.key < $1.key }
			var result = ListingCacheResult()
			for (parentID, siblings) in itemMetadataListByParentID {
				result.formUnion(reconcile(siblings, inFolder: parentID, caseMatching: caseMatching, mayReturnLostFolders: mayReturnLostFolders))
			}
			return result
		}

		/// Mirrors `ItemMetadataDBManager.reconcile(_:inFolder:caseMatching:mayReturnLostFolders:database:)`, including its pool, which leaves out rows whose deletion is pending, its deferral to placeholders being created and its handling of rows whose move is pending.
		private func reconcile(_ itemMetadataList: [ItemMetadata], inFolder parentID: Int64, caseMatching: CaseMatching, mayReturnLostFolders: Bool) -> ListingCacheResult {
			var cachedChildren = visibleChildrenOfFolder(parentID: parentID)
			let placeholdersBeingCreated = placeholdersBeingCreated(among: cachedChildren)
			let movingItemIDs = Set(moveRecords().values.filter { $0.newParentID == parentID }.map(\.correspondingItem))
			var result = ListingCacheResult()

			func overwrite(_ cached: ItemMetadata, with metadata: ItemMetadata) {
				metadata.takeOverLocalColumns(from: cached)
				if metadata.isGoneFromTheCloud, mayReturnLostFolders {
					metadata.isGoneFromTheCloud = false
					result.returnedFolderIDs.insert(cached.id!)
				}
				metadata.isMaybeOutdated = false
				store(metadata)
				if let index = cachedChildren.firstIndex(where: { $0 === cached }) {
					cachedChildren[index] = metadata
				}
			}

			func insert(_ metadata: ItemMetadata) {
				if metadata.id == nil {
					metadata.id = (cachedMetadata.keys.max() ?? 0) + 1
				}
				store(metadata)
				cachedChildren.append(metadata)
			}

			var unmatchedMetadata = [ItemMetadata]()
			for metadata in itemMetadataList {
				if let sameName = firstClaimableByName(for: metadata, in: cachedChildren, movingItemIDs: movingItemIDs) {
					overwrite(sameName, with: metadata)
				} else {
					unmatchedMetadata.append(metadata)
				}
			}

			for metadata in unmatchedMetadata {
				let siblings = caseSiblings(of: metadata, among: cachedChildren)
				let outdatedSibling = siblings.first { $0.isMaybeOutdated && !$0.isPlaceholderItem && !movingItemIDs.contains($0.id!) }
				let deferringPlaceholders = metadata.isPlaceholderItem ? [] : placeholdersBeingCreated.filter { $0.name.lowercased() == metadata.name.lowercased() }
				if let sameName = firstClaimableByName(for: metadata, in: cachedChildren, movingItemIDs: movingItemIDs) {
					overwrite(sameName, with: metadata)
				} else if !deferringPlaceholders.isEmpty {
					result.deferringPlaceholderIDs.formUnion(deferringPlaceholders.compactMap { $0.id })
					outdatedSibling?.isMaybeOutdated = false
					outdatedSibling.map(recordSnapshot)
				} else if caseMatching == .wait, outdatedSibling != nil {
					result.waitingMetadata.append(metadata)
				} else if let outdatedSibling = outdatedSibling, caseMatching.allowsClaiming(outdatedSibling), siblings.count == 1, Set(caseSiblings(of: metadata, among: unmatchedMetadata).map(\.name)).count == 1 {
					overwrite(outdatedSibling, with: metadata)
				} else if !siblings.contains(where: { movingItemIDs.contains($0.id!) && !$0.isPlaceholderItem && $0.name == metadata.name }) {
					insert(metadata)
				}
			}
			return result
		}

		private func placeholdersBeingCreated(among cachedChildren: [ItemMetadata]) -> [ItemMetadata] {
			let failedUploadItemIDs = Set(uploadTaskRecords().filter { $0.uploadErrorCode != nil }.map { $0.correspondingItem })
			return cachedChildren.filter { $0.isPlaceholderItem && $0.statusCode != .uploadError && !failedUploadItemIDs.contains($0.id!) }
		}

		private func firstClaimableByName(for metadata: ItemMetadata, in cachedChildren: [ItemMetadata], movingItemIDs: Set<Int64>) -> ItemMetadata? {
			return cachedChildren.first { !$0.isPlaceholderItem && !movingItemIDs.contains($0.id!) && $0.type == metadata.type && $0.name == metadata.name }
		}

		private func caseSiblings(of metadata: ItemMetadata, among metadataList: [ItemMetadata]) -> [ItemMetadata] {
			let lowercasedName = metadata.name.lowercased()
			return metadataList.filter { $0.type == metadata.type && $0.name.lowercased() == lowercasedName }
		}

		/// Mirrors `DeletionTaskDBManager.hasPendingDeletion(onItemOrAncestorOf:)`.
		private func isHidden(_ id: Int64) -> Bool {
			return !pendingDeletionItemIDs().isDisjoint(with: idsOfItemAndAncestors(id))
		}

		/// Contains the id itself even without a row.
		func idsOfItemAndAncestors(_ id: Int64) -> [Int64] {
			var ids = [id]
			while let metadata = cachedMetadata[ids.last!], !ids.contains(metadata.parentID), ids.count <= ItemMetadata.maxSubtreeDepth {
				ids.append(metadata.parentID)
			}
			return ids
		}

		func isLost(itemWithID id: Int64) throws -> Bool {
			return idsOfItemAndAncestors(id).contains { cachedMetadata[$0]?.isGoneFromTheCloud == true }
		}

		func isAnyGoneFromTheCloud(itemIDs: [Int64]) throws -> Bool {
			return itemIDs.contains { cachedMetadata[$0]?.isGoneFromTheCloud != false }
		}

		func getFoldersGoneFromTheCloud(withParentID parentID: Int64) throws -> [ItemMetadata] {
			return visibleChildrenOfFolder(parentID: parentID).filter(\.isGoneFromTheCloud)
		}

		func getCloudPath(for id: Int64) throws -> CloudPath {
			getCloudPathForReceivedInvocations.append(id)
			let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
			if id == rootID {
				return CloudPath("/")
			}
			var components = [String]()
			var currentID = id
			var depth = 0
			while currentID != rootID {
				guard let metadata = cachedMetadata[currentID] else {
					throw FileProviderAdapterError.itemNotFound
				}
				components.insert(metadata.name, at: 0)
				currentID = metadata.parentID
				depth += 1
				if depth > 1024 {
					throw FileProviderAdapterError.unresolvableParentChain
				}
			}
			return components.reduce(CloudPath("/")) { $0.appendingPathComponent($1) }
		}

		static func copy(_ metadata: ItemMetadata) -> ItemMetadata {
			return ItemMetadata(id: metadata.id, name: metadata.name, type: metadata.type, size: metadata.size, parentID: metadata.parentID, lastModifiedDate: metadata.lastModifiedDate, statusCode: metadata.statusCode, isPlaceholderItem: metadata.isPlaceholderItem, isCandidateForCacheCleanup: metadata.isMaybeOutdated, favoriteRank: metadata.favoriteRank, tagData: metadata.tagData, lastEnumeratedAt: metadata.lastEnumeratedAt, isGoneFromTheCloud: metadata.isGoneFromTheCloud)
		}

		/// Lists the root's ID only if the root has a row, because `isAnyGoneFromTheCloud(itemIDs:)` counts an item without a row as gone and many tests cache none for the root.
		func getCloudPosition(ofItemWithID id: Int64) throws -> CloudPosition {
			if let error = getCloudPositionThrowableError {
				throw error
			}
			guard let itemMetadata = cachedMetadata[id].map(Self.copy) else {
				throw FileProviderAdapterError.itemNotFound
			}
			let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
			let moveRecords = moveRecords()
			var itemIDs = [id]
			var names = [String]()
			var isBelowPlaceholder = false
			var topCloudPath = CloudPath("/")
			var current = itemMetadata
			while current.id != rootID {
				let moveRecord = moveRecords[current.id!]
				if let sourcePlace = moveRecord?.sourcePlace {
					current.name = sourcePlace.name
					current.parentID = sourcePlace.parentID
				}
				guard !itemIDs.contains(current.parentID) else {
					throw FileProviderAdapterError.unresolvableParentChain
				}
				let parent = cachedMetadata[current.parentID].map(Self.copy)
				if parent != nil || current.parentID != rootID {
					itemIDs.append(current.parentID)
				}
				if parent == nil, current.parentID != rootID {
					guard let moveRecord = moveRecord else {
						throw FileProviderAdapterError.unresolvableParentChain
					}
					topCloudPath = moveRecord.sourceCloudPath
					break
				}
				names.insert(current.name, at: 0)
				guard let parent = parent, parent.id != rootID else {
					break
				}
				isBelowPlaceholder = isBelowPlaceholder || parent.wasNeverCreatedInTheCloud
				current = parent
			}
			return CloudPosition(cloudPath: names.reduce(topCloudPath) { $0.appendingPathComponent($1) }, itemMetadata: itemMetadata, itemIDs: itemIDs, isBelowPlaceholder: isBelowPlaceholder)
		}

		func getLockScope(ofItemWithID id: Int64, movingTo targetPlace: ItemPlace?) throws -> LockScope {
			if let error = getLockScopeThrowableError {
				throw error
			}
			let moveRecords = moveRecords()
			var folderIDs = Set<Int64>()
			var remainingIDs = [id, targetPlace?.parentID ?? id]
			while let currentID = remainingIDs.popLast() {
				if folderIDs.insert(currentID).inserted {
					remainingIDs += [cachedMetadata[currentID]?.parentID, moveRecords[currentID]?.oldParentID].compactMap { $0 }
				}
			}
			folderIDs.remove(id)
			let itemPlaces = id == NSFileProviderItemIdentifier.rootContainerDatabaseValue ? [] : [cachedMetadata[id]?.place, moveRecords[id]?.sourcePlace, targetPlace].compactMap { $0 }
			return LockScope(itemID: id, itemPlaces: Set(itemPlaces), folderIDs: folderIDs)
		}

		func isNameHeld(_ name: String, inFolder parentID: Int64, byItemOtherThan id: Int64) throws -> Bool {
			let moveRecords = moveRecords()
			return childrenOfFolder(parentID: parentID).contains { $0.id != id && !$0.isPlaceholderItem && $0.name == name && moveRecords[$0.id!] == nil }
				|| moveRecords.values.contains { $0.correspondingItem != id && $0.sourcePlace == ItemPlace(parentID: parentID, name: name) && cachedMetadata[$0.correspondingItem]?.isPlaceholderItem == false }
		}

		func getCachedMetadata(for cloudPath: CloudPath) throws -> ItemMetadata? {
			return try resolveMetadata(for: cloudPath, foldersOnly: false)
		}

		func getCachedFolderMetadata(for cloudPath: CloudPath) throws -> ItemMetadata? {
			return try resolveMetadata(for: cloudPath, foldersOnly: true)
		}

		/// Mirrors `ItemMetadataDBManager.resolveMetadata(for:foldersOnly:database:)`.
		private func resolveMetadata(for cloudPath: CloudPath, foldersOnly: Bool) throws -> ItemMetadata? {
			let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
			if cloudPath == CloudPath("/") {
				return cachedMetadata[rootID]
			}
			var currentID = rootID
			var current: ItemMetadata?
			let components = cloudPath.pathComponents.dropFirst()
			for (index, component) in components.enumerated() {
				guard let child = try childOfFolder(parentID: currentID, name: String(component), foldersOnly: foldersOnly || index < components.count - 1) else {
					return nil
				}
				currentID = child.id!
				current = child
			}
			return current
		}

		private func childrenOfFolder(parentID: Int64) -> [ItemMetadata] {
			return cachedMetadata
				.filter { id, metadata in metadata.parentID == parentID && id != NSFileProviderItemIdentifier.rootContainerDatabaseValue }
				.sorted { $0.key < $1.key }
				.map { $0.value }
		}

		/// Mirrors `ItemMetadataDBManager.childOfFolder(parentID:name:foldersOnly:database:)`.
		private func childOfFolder(parentID: Int64, name: String, foldersOnly: Bool) throws -> ItemMetadata? {
			let allChildren = visibleChildrenOfFolder(parentID: parentID).filter { !foldersOnly || $0.type == .folder }
			let children = allChildren.filter { !$0.isPlaceholderItem } + allChildren.filter { $0.isPlaceholderItem }
			if let exactMatch = children.first(where: { $0.name == name }) {
				return exactMatch
			}
			let lowercasedName = name.lowercased()
			return children.first { $0.name.lowercased() == lowercasedName }
		}

		func getPlaceholderMetadata(withParentID parentID: Int64) throws -> [ItemMetadata] {
			return childrenOfFolder(parentID: parentID).filter { $0.isPlaceholderItem }
		}

		func getUnfinishedPlaceholdersWithoutUploadTask() throws -> [ItemMetadata] {
			let uploadTaskItemIDs = Set(uploadTaskRecords().map { $0.correspondingItem })
			return cachedMetadata
				.filter { id, metadata in metadata.isPlaceholderItem && metadata.statusCode != .uploadError && id != NSFileProviderItemIdentifier.rootContainerDatabaseValue && !uploadTaskItemIDs.contains(id) }
				.sorted { $0.key < $1.key }
				.map { $0.value }
		}

		func getVisibleCachedMetadata(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata] {
			return page(of: visibleChildrenOfFolder(parentID: parentID), afterID: afterID, limit: limit)
		}

		func getFilesWithLocalContent(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata] {
			let itemIDs = itemIDsWithLocalContent()
			return page(of: visibleChildrenOfFolder(parentID: parentID).filter { $0.type == .file && itemIDs.contains($0.id!) }, afterID: afterID, limit: limit)
		}

		private func itemIDsWithLocalContent() -> Set<Int64> {
			return cachedFileItemIDs().union(uploadTaskRecords().map { $0.correspondingItem })
		}

		private func visibleChildrenOfFolder(parentID: Int64) -> [ItemMetadata] {
			let pendingDeletionItemIDs = pendingDeletionItemIDs()
			return childrenOfFolder(parentID: parentID).filter { !pendingDeletionItemIDs.contains($0.id!) }
		}

		private func page(of metadataList: [ItemMetadata], afterID: Int64?, limit: Int) -> [ItemMetadata] {
			return Array(metadataList.filter { $0.id! > afterID ?? 0 }.prefix(limit))
		}

		func getCachedMetadata(withParentID parentID: Int64, matching names: [String]) throws -> [ItemMetadata] {
			let lowercasedNames = Set(names.map { $0.lowercased() })
			return visibleChildrenOfFolder(parentID: parentID).filter { lowercasedNames.contains($0.name.lowercased()) }
		}

		func flagAllItemsAsMaybeOutdated(withParentID parentID: Int64) throws {
			let moveRecords = moveRecords()
			for metadata in childrenOfFolder(parentID: parentID) where !metadata.isPlaceholderItem && moveRecords[metadata.id!] == nil {
				metadata.isMaybeOutdated = true
			}
		}

		func getMaybeOutdatedItems(withParentID parentID: Int64, afterID: Int64?, limit: Int) throws -> [ItemMetadata] {
			return page(of: childrenOfFolder(parentID: parentID).filter { $0.isMaybeOutdated }, afterID: afterID, limit: limit)
		}

		func removeItemMetadata(with identifier: Int64) throws {
			removedMetadataID.append(identifier)
			cachedMetadata[identifier] = nil
		}

		func removeFilesWithoutLocalContent(withIDs ids: [Int64]) throws -> [Int64] {
			let keptIDs = itemIDsWithLocalContent()
			let removedIDs = ids.filter { cachedMetadata[$0] != nil && !keptIDs.contains($0) }
			try removedIDs.forEach(removeItemMetadata(with:))
			return removedIDs
		}

		func getCachedMetadata(forIDs ids: [Int64]) throws -> [ItemMetadata] {
			return try ids.compactMap { try getCachedMetadata(for: $0) }
		}

		func getIDsOfDescendants(ofFolderWithID id: Int64) throws -> [Int64] {
			var result = [Int64]()
			var queue = [id]
			while let current = queue.first {
				queue.removeFirst()
				for metadata in cachedMetadata.values where metadata.parentID == current && metadata.id != current {
					result.append(metadata.id!)
					queue.append(metadata.id!)
				}
			}
			return result
		}

		func getAllCachedMetadataInsideWorkingSet() throws -> [ItemMetadata] {
			return workingSetMetadata
		}

		func setTagData(to tagData: Data?, forItemWithID id: Int64) throws {
			if isHidden(id) {
				throw NSFileProviderError(.noSuchItem)
			}
			let metadata = cachedMetadata[id]
			metadata?.tagData = tagData
			cachedMetadata[id] = metadata
			setTagData[id] = tagData
		}

		func setFavoriteRank(to favoriteRank: Int64?, forItemWithID id: Int64) throws {
			if isHidden(id) {
				throw NSFileProviderError(.noSuchItem)
			}
			let metadata = cachedMetadata[id]
			metadata?.favoriteRank = favoriteRank
			cachedMetadata[id] = metadata
			setFavoriteRank[id] = favoriteRank
		}

		func setLastEnumeratedAt(_ date: Date, forItemWithID id: Int64) throws {
			let metadata = cachedMetadata[id]
			metadata?.lastEnumeratedAt = date
			cachedMetadata[id] = metadata
		}

		func setCloudName(to name: String, forItemWithID id: Int64) throws {
			guard let metadata = cachedMetadata[id] else {
				throw DBManagerError.missingItemMetadata
			}
			if var moveRecord = moveRecords()[id] {
				moveRecord.setSourceName(to: name)
				updateMoveRecord(moveRecord)
			} else {
				metadata.name = name
				recordSnapshot(of: metadata)
			}
		}

		func clearMaybeOutdatedFlag(forItemWithID id: Int64) throws {
			guard let metadata = cachedMetadata[id] else {
				throw DBManagerError.missingItemMetadata
			}
			metadata.isMaybeOutdated = false
			recordSnapshot(of: metadata)
		}

		func setStatusCode(to statusCode: ItemStatus, forItemWithID id: Int64, clearingPlaceholderFlag: Bool) throws -> ItemMetadata {
			if let error = setStatusCodeThrowableError {
				throw error
			}
			guard let metadata = cachedMetadata[id] else {
				throw DBManagerError.missingItemMetadata
			}
			metadata.statusCode = statusCode
			if clearingPlaceholderFlag {
				metadata.isPlaceholderItem = false
			}
			setStatusCode[id] = statusCode
			recordSnapshot(of: metadata)
			return metadata
		}
	}

	/// @unchecked Sendable: test double, never touched concurrently
	class CachedFileManagerMock: CachedFileManager, @unchecked Sendable {
		func clearCache() throws {}

		var cachedLocalFileInfo = [Int64: LocalCachedFileInfo]()
		var cacheLocalFileInfoThrowableError: Error?
		var removeCachedFile = [Int64]()
		var removeCachedFileThrowableError: Error?
		var getLocalCachedFileInfoForThrowableError: Error?
		var trackFilesOnDiskThrowableError: Error?
		/// Lets `removeContents` and `removeVanishedItem` find and remove the rows, as the real manager does.
		weak var metadataManager: MetadataManagerMock?

		func getLocalCachedFileInfo(for identifier: Int64) throws -> LocalCachedFileInfo? {
			if let error = getLocalCachedFileInfoForThrowableError {
				throw error
			}
			return cachedLocalFileInfo[identifier]
		}

		func getLocalCachedFileInfo(forIds ids: [Int64]) throws -> [LocalCachedFileInfo?] {
			ids.map { cachedLocalFileInfo[$0] }
		}

		func getLocalCachedFileInfo(for identifier: Int64, at url: URL) throws -> LocalCachedFileInfo? {
			return try getLocalCachedFileInfo(for: identifier).flatMap { $0.describesFile(at: url) ? $0 : nil }
		}

		/// Clones nothing. The tests of the real manager cover files under several names.
		func prepareFile(for _: Int64, at _: URL) throws -> FilePreparation {
			return FilePreparation()
		}

		func isLatestLocalVersion(for identifier: Int64, at url: URL) throws -> Bool {
			return try getLocalCachedFileInfo(for: identifier, at: url) != nil
		}

		func trackFilesOnDisk() throws -> Set<Int64> {
			if let error = trackFilesOnDiskThrowableError {
				throw error
			}
			return []
		}

		func trackFilesOnDisk(ofEvictedItemsAmongIDs _: [Int64]) throws {}

		func getIDsOfItemsThatMayHoldUnreportedEdit(among ids: [Int64]) throws -> Set<Int64> {
			return Set(ids.filter { cachedLocalFileInfo[$0]?.mayHoldUnreportedEdit ?? false })
		}

		func cacheLocalFileInfo(for identifier: Int64, localURL: URL, lastModifiedDate: Date?) throws {
			if let error = cacheLocalFileInfoThrowableError {
				throw error
			}
			cachedLocalFileInfo[identifier] = LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: identifier, localLastModifiedDate: Date(), localURL: localURL)
		}

		/// Judges nothing. The tests of the real manager cover what it judges.
		func recordStartOfAccess(toFileOf identifier: Int64, at url: URL) throws {
			try recordFailedAccess(toFileOf: identifier, at: url)
		}

		func recordAccess(_ kind: FileAccessKind, toFileOf identifier: Int64, at url: URL, hasReplacedAnotherVersion: Bool, saveDelayLimit: TimeInterval) throws {
			if cachedLocalFileInfo[identifier]?.describesFile(at: url) == true {
				try cachedLocalFileInfo[identifier]?.recordAccess(kind, at: url, hasReplacedAnotherVersion: hasReplacedAnotherVersion, saveDelayLimit: saveDelayLimit)
			}
		}

		func recordFailedAccess(toFileOf identifier: Int64, at url: URL) throws {
			if let cachedFile = cachedLocalFileInfo[identifier], cachedFile.describesFile(at: url) {
				cachedLocalFileInfo[identifier]?.protection = cachedFile.protection.assumingUnrecordedAccess()
			}
		}

		func recordReportedSave(of identifier: Int64, at url: URL, savedAt: Date) throws {
			if cachedLocalFileInfo[identifier]?.describesFile(at: url) == true {
				cachedLocalFileInfo[identifier]?.judgeSave(at: savedAt)
			}
		}

		/// Judges nothing. The tests of the real manager cover what it judges.
		func judgeUnreportedEdits(ofItemWithID _: Int64) throws {}

		func removeCachedFile(for identifier: Int64) throws {
			if let error = removeCachedFileThrowableError {
				throw error
			}
			let localFileInfo = cachedLocalFileInfo[identifier]
			cachedLocalFileInfo[identifier] = nil
			removeCachedFile.append(identifier)
			if let localURL = localFileInfo?.localURL {
				try? FileManager.default.removeItem(at: localURL)
			}
		}

		func evictCachedFile(for _: Int64) throws {
			throw MockError.notMocked
		}

		func removeContents(ofFolderWithID id: Int64) throws {
			guard let metadataManager = metadataManager, metadataManager.cachedMetadata[id] != nil else {
				return
			}
			let descendantIDs = try metadataManager.getIDsOfDescendants(ofFolderWithID: id)
			for descendantID in descendantIDs where metadataManager.cachedMetadata[descendantID]?.type == .file {
				try removeCachedFile(for: descendantID)
			}
			for descendantID in descendantIDs {
				try metadataManager.removeItemMetadata(with: descendantID)
			}
		}

		/// Keeps nothing. The tests of the real manager cover what it keeps.
		func removeVanishedItem(withID id: Int64) throws -> VanishedItemRemoval {
			guard let metadataManager = metadataManager, let itemMetadata = metadataManager.cachedMetadata[id] else {
				return VanishedItemRemoval()
			}
			let descendantIDs = try metadataManager.getIDsOfDescendants(ofFolderWithID: id)
			try removeContents(ofFolderWithID: id)
			if itemMetadata.type == .file {
				try removeCachedFile(for: id)
			}
			try metadataManager.removeItemMetadata(with: id)
			return VanishedItemRemoval(removedIDs: descendantIDs + [id])
		}

		func getLocalCacheSizeInBytes() throws -> Int {
			return 0
		}
	}

	enum MockError: Error {
		case notMocked
	}

	@dynamicMemberLookup
	final class CloudProviderErrorMock: CloudProvider {
		private let responses = OSAllocatedUnfairLock(initialState: CloudProviderErrorMockResponses())

		subscript<T>(dynamicMember keyPath: WritableKeyPath<CloudProviderErrorMockResponses, T>) -> T {
			get { responses.withLockUnchecked { $0[keyPath: keyPath] } }
			set { responses.withLockUnchecked { $0[keyPath: keyPath] = newValue } }
		}

		@concurrent
		func fetchItemMetadata(at cloudPath: CloudPath) async throws -> CloudItemMetadata {
			guard let response = self.fetchItemMetadataResponse else {
				throw MockError.notMocked
			}
			return try await response(cloudPath)
		}

		@concurrent
		func fetchItemList(forFolderAt cloudPath: CloudPath, withPageToken pageToken: String?) async throws -> CloudItemList {
			guard let response = self.fetchItemListResponse else {
				throw MockError.notMocked
			}
			return try await response(cloudPath, pageToken)
		}

		@concurrent
		func downloadFile(from cloudPath: CloudPath, to localURL: URL, progress _: Progress?, onTaskCreation: URLSessionDownloadTaskCreationHook?) async throws -> CloudItemMetadata {
			guard let response = self.downloadFileResponse else {
				throw MockError.notMocked
			}
			self.downloadFileReceivedOnTaskCreation = onTaskCreation
			return try await response(cloudPath, localURL)
		}

		/// Lets the check before an upload find the version with this date at every path.
		func reportFiles(from lastModifiedDate: Date) {
			self.fetchItemMetadataResponse = { cloudPath in
				CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: lastModifiedDate, size: nil)
			}
		}

		/// Behaves like a cloud provider, which ends a running download only when its `URLSessionTask` is cancelled.
		func downloadUntilCancelled(_ urlSessionTask: URLSessionDownloadTask, started: XCTestExpectation) async throws -> CloudItemMetadata {
			await self.downloadFileReceivedOnTaskCreation?(urlSessionTask)
			started.fulfill()
			let deadline = Date().addingTimeInterval(120.0)
			while urlSessionTask.state == .suspended {
				guard Date() < deadline else {
					throw URLError(.timedOut)
				}
				try? await Task.sleep(for: .milliseconds(10))
			}
			throw CancellationError()
		}

		@concurrent
		func uploadFile(from localURL: URL, to cloudPath: CloudPath, mode: CloudUploadMode, progress _: Progress?, onTaskCreation: URLSessionUploadTaskCreationHook?) async throws -> CloudItemMetadata {
			guard let response = self.uploadFileResponse else {
				throw MockError.notMocked
			}
			self.uploadFileReceivedOnTaskCreation = onTaskCreation
			return try await response(localURL, cloudPath, mode)
		}

		@concurrent
		func createFolder(at cloudPath: CloudPath) async throws {
			guard let response = self.createFolderResponse else {
				throw MockError.notMocked
			}
			try await response(cloudPath)
		}

		@concurrent
		func deleteFile(at cloudPath: CloudPath) async throws {
			guard let response = self.deleteFileResponse else {
				throw MockError.notMocked
			}
			try await response(cloudPath)
		}

		@concurrent
		func deleteFolder(at cloudPath: CloudPath) async throws {
			guard let response = self.deleteFolderResponse else {
				throw MockError.notMocked
			}
			try await response(cloudPath)
		}

		@concurrent
		func moveFile(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {
			guard let response = self.moveFileResponse else {
				throw MockError.notMocked
			}
			try await response(sourceCloudPath, targetCloudPath)
		}

		@concurrent
		func moveFolder(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {
			guard let response = self.moveFolderResponse else {
				throw MockError.notMocked
			}
			try await response(sourceCloudPath, targetCloudPath)
		}
	}

	/// @unchecked Sendable: test double, never touched concurrently
	class DeletionTaskManagerMock: DeletionTaskManager, @unchecked Sendable {
		var deletionTasks = [Int64: DeletionTaskRecord]()
		var associatedItemMetadata = [Int64: ItemMetadata]()
		var createTaskThrowableError: Error?
		/// Lets `finishDeletion` remove the rows below the item, as the real manager's cascade does.
		var metadataManager: MetadataManagerMock?
		/// Replaces the lookup of the item's own record, for a test that needs a record on an ancestor.
		var hasPendingDeletionOnItemOrAncestorOfClosure: ((Int64) throws -> Bool)?
		var finishDeletionThrowableError: Error?
		var finishDeletionReceivedInvocations = [DeletionTaskRecord]()

		func createTask(for item: ItemMetadata, cloudPath: CloudPath) throws -> DeletionTask {
			if let error = createTaskThrowableError {
				throw error
			}
			let taskRecord = DeletionTaskRecord(correspondingItem: item.id!, cloudPath: cloudPath, parentID: item.parentID, itemType: item.type)
			deletionTasks[item.id!] = taskRecord
			associatedItemMetadata[item.id!] = item
			return DeletionTask(taskRecord: taskRecord, itemMetadata: item, cloudPath: cloudPath)
		}

		func getAllTaskRecords() throws -> [DeletionTaskRecord] {
			return Array(deletionTasks.values)
		}

		func getTaskRecord(for id: Int64) throws -> DeletionTaskRecord? {
			return deletionTasks[id]
		}

		func hasPendingDeletion(onItemOrAncestorOf id: Int64) throws -> Bool {
			if let closure = hasPendingDeletionOnItemOrAncestorOfClosure {
				return try closure(id)
			}
			return deletionTasks[id] != nil
		}

		/// Walks up from each record through `metadataManager`, so it finds a record below a child only when that is set.
		func getIDsOfChildrenHoldingAPendingDeletion(inFolder parentID: Int64) throws -> Set<Int64> {
			var childIDs = Set<Int64>()
			for recordItemID in deletionTasks.keys {
				var currentID = recordItemID
				var visitedIDs = Set<Int64>()
				while visitedIDs.insert(currentID).inserted, let metadata = metadataManager?.cachedMetadata[currentID] ?? associatedItemMetadata[currentID], metadata.parentID != currentID {
					if metadata.parentID == parentID {
						childIDs.insert(currentID)
						break
					}
					currentID = metadata.parentID
				}
			}
			return childIDs
		}

		func finishDeletion(_ taskRecord: DeletionTaskRecord) throws -> [Int64]? {
			if let error = finishDeletionThrowableError {
				throw error
			}
			finishDeletionReceivedInvocations.append(taskRecord)
			guard deletionTasks[taskRecord.correspondingItem] == taskRecord else {
				return nil
			}
			deletionTasks[taskRecord.correspondingItem] = nil
			guard let metadataManager = metadataManager, let itemMetadata = metadataManager.cachedMetadata[taskRecord.correspondingItem] else {
				return [taskRecord.correspondingItem]
			}
			let descendantIDs = itemMetadata.type == .folder ? try metadataManager.getIDsOfDescendants(ofFolderWithID: taskRecord.correspondingItem) : []
			let removedIDs = [taskRecord.correspondingItem] + descendantIDs
			for removedID in removedIDs {
				metadataManager.cachedMetadata[removedID] = nil
			}
			return removedIDs
		}

		var removedTaskRecords = [DeletionTaskRecord]()

		func removeTaskRecord(_ task: DeletionTaskRecord) throws {
			deletionTasks[task.correspondingItem] = nil
			removedTaskRecords.append(task)
		}

		func getConfirmationTask(for taskRecord: DeletionTaskRecord) throws -> DeletionTask? {
			guard deletionTasks[taskRecord.correspondingItem] == taskRecord else {
				return nil
			}
			guard let itemMetadata = associatedItemMetadata[taskRecord.correspondingItem] else {
				throw DBManagerError.missingItemMetadata
			}
			return DeletionTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: taskRecord.cloudPath, confirmsAbsenceOnly: true)
		}
	}

	/// @unchecked Sendable: test double, never touched concurrently
	class ReparentTaskManagerMock: ReparentTaskManager, @unchecked Sendable {
		var associatedItemMetadata = [Int64: ItemMetadata]()
		var reparentTasks = [Int64: ReparentTaskRecord]()
		var finishMoveReceivedInvocations = [ReparentTaskRecord]()
		/// Lets `admitMove` write the moved row, as the real manager does in the same write, and tells what lies above and below an item.
		var metadataManager: MetadataManagerMock?
		/// Lets the end of a move cancel deletions, as the real manager does in the same write.
		var deletionTaskManager: DeletionTaskManagerMock?
		var admitMoveThrowableError: Error?
		var restoreItemThrowableError: Error?
		var getTaskRecordThrowableError: Error?
		/// How many of the next writes after a move fail.
		var writeFailureCount = 0

		/// Moves the passed instance, which is the paired metadata mock's row, so that tests see the move on the row they seeded.
		func admitMove(_ itemMetadata: ItemMetadata, sourceCloudPath: CloudPath, targetCloudPath: CloudPath, newParentID: Int64, newName: String) throws -> ReparentTask {
			if let error = admitMoveThrowableError {
				throw error
			}
			let highestAdmissionOrder = reparentTasks.values.compactMap(\.admissionOrder).max() ?? 0
			let taskRecord = ReparentTaskRecord(correspondingItem: itemMetadata.id!, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: newParentID, admissionOrder: highestAdmissionOrder + 1)
			reparentTasks[itemMetadata.id!] = taskRecord
			associatedItemMetadata[itemMetadata.id!] = itemMetadata
			itemMetadata.name = newName
			itemMetadata.parentID = newParentID
			itemMetadata.isMaybeOutdated = false
			itemMetadata.statusCode = .isUploading
			metadataManager?.store(itemMetadata)
			return ReparentTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		}

		/// Hands back a copy, as the real manager decodes a fresh row, so that a test fails when an executor returns the task's captured metadata.
		/// Always sets `.isUploaded`, because the mock cannot see upload records. The GRDB tests cover the status rule.
		func finishMove(_ taskRecord: ReparentTaskRecord, cancellingDeletions: Bool) throws -> SettledMove? {
			try failWriteIfNeeded()
			finishMoveReceivedInvocations.append(taskRecord)
			guard reparentTasks[taskRecord.correspondingItem] == taskRecord, let storedMetadata = associatedItemMetadata[taskRecord.correspondingItem] else {
				return nil
			}
			let itemMetadata = ItemMetadata(id: storedMetadata.id, name: taskRecord.targetCloudPath.lastPathComponent, type: storedMetadata.type, size: storedMetadata.size, parentID: taskRecord.newParentID, lastModifiedDate: storedMetadata.lastModifiedDate, statusCode: .isUploaded, isPlaceholderItem: storedMetadata.isPlaceholderItem, isCandidateForCacheCleanup: false, favoriteRank: storedMetadata.favoriteRank, tagData: storedMetadata.tagData, lastEnumeratedAt: storedMetadata.lastEnumeratedAt, isGoneFromTheCloud: storedMetadata.isGoneFromTheCloud)
			associatedItemMetadata[taskRecord.correspondingItem] = itemMetadata
			reparentTasks[taskRecord.correspondingItem] = nil
			let keptItems = try cancellingDeletions ? cancelDeletions(onItemAndDescendantsOf: taskRecord.correspondingItem) : KeptItems()
			return SettledMove(itemMetadata: itemMetadata, keptItems: keptItems)
		}

		private func failWriteIfNeeded() throws {
			if writeFailureCount > 0 {
				writeFailureCount -= 1
				throw CloudTaskTestError.correctPassthrough
			}
		}

		func getTaskRecord(for id: Int64) throws -> ReparentTaskRecord? {
			if let error = getTaskRecordThrowableError {
				throw error
			}
			return reparentTasks[id]
		}

		func getInterruptedMoves() throws -> [ReparentTaskRecord] {
			return reparentTasks.values.sorted { ($0.admissionOrder ?? 0, $0.correspondingItem) < ($1.admissionOrder ?? 0, $1.correspondingItem) }
		}

		func changeTargetName(of taskRecord: ReparentTaskRecord, to name: String) throws -> ReparentTaskRecord? {
			guard reparentTasks[taskRecord.correspondingItem] == taskRecord, let itemMetadata = associatedItemMetadata[taskRecord.correspondingItem] else {
				return nil
			}
			var renamedTaskRecord = taskRecord
			renamedTaskRecord.setTargetName(to: name)
			reparentTasks[taskRecord.correspondingItem] = renamedTaskRecord
			itemMetadata.name = name
			return renamedTaskRecord
		}

		/// Puts back only the item of the move. The GRDB tests cover the moves that have to go back with it, and an item that can't go back.
		func restoreItem(afterFailedMove taskRecord: ReparentTaskRecord, cancellingDeletions: Bool) throws -> FailedMoveOutcome {
			if let error = restoreItemThrowableError {
				throw error
			}
			try failWriteIfNeeded()
			guard reparentTasks[taskRecord.correspondingItem] == taskRecord, let itemMetadata = associatedItemMetadata[taskRecord.correspondingItem] else {
				return .noRecord
			}
			let isBeingDeleted = deletionTaskManager?.deletionTasks[taskRecord.correspondingItem] != nil
			var keptItems = try cancellingDeletions || taskRecord.admissionOrder == nil ? cancelDeletions(onItemAndDescendantsOf: taskRecord.correspondingItem) : KeptItems()
			if !isBeingDeleted {
				keptItems += try cancelDeletions(ofFolderWithID: taskRecord.oldParentID, leftFor: taskRecord.newParentID)
			}
			itemMetadata.name = taskRecord.sourceCloudPath.lastPathComponent
			itemMetadata.parentID = taskRecord.oldParentID
			itemMetadata.statusCode = .isUploaded
			reparentTasks[taskRecord.correspondingItem] = nil
			return .restored(SettledMove(itemMetadata: itemMetadata, keptItems: keptItems))
		}

		func cancelDeletions(ofFolderWithID folderID: Int64, leftFor targetFolderID: Int64) throws -> KeptItems {
			try failWriteIfNeeded()
			return folderID == targetFolderID ? KeptItems() : cancelDeletions(onItemsWithIDs: idsOfItemAndAncestors(folderID))
		}

		func hasMoveRecord(leavingFolderWithID id: Int64) throws -> Bool {
			return reparentTasks.values.contains { idsOfItemAndAncestors($0.oldParentID).contains(id) }
		}

		private func cancelDeletions(onItemAndDescendantsOf id: Int64) throws -> KeptItems {
			return try cancelDeletions(onItemsWithIDs: [id] + (metadataManager?.getIDsOfDescendants(ofFolderWithID: id) ?? []))
		}

		private func cancelDeletions(onItemsWithIDs ids: [Int64]) -> KeptItems {
			let taskRecords = ids.compactMap { deletionTaskManager?.deletionTasks[$0] }
			for taskRecord in taskRecords {
				deletionTaskManager?.deletionTasks[taskRecord.correspondingItem] = nil
			}
			return KeptItems(ids: Set(ids), cancelledDeletions: taskRecords)
		}

		private func idsOfItemAndAncestors(_ id: Int64) -> [Int64] {
			return metadataManager?.idsOfItemAndAncestors(id) ?? [id]
		}

		func getTaskRecordsForItemsWhichWere(in parentID: Int64) throws -> [ReparentTaskRecord] {
			var result = [ReparentTaskRecord]()
			for reparentTask in reparentTasks.values where reparentTask.oldParentID == parentID {
				result.append(reparentTask)
			}
			return result
		}

		func getTaskRecordsForItemsWhichAreSoon(in parentID: Int64) throws -> [ReparentTaskRecord] {
			var result = [ReparentTaskRecord]()
			for reparentTask in reparentTasks.values where reparentTask.newParentID == parentID {
				result.append(reparentTask)
			}
			return result
		}
	}

	/// @unchecked Sendable: test double, never touched concurrently
	class ItemEnumerationTaskManagerMock: ItemEnumerationTaskManager, @unchecked Sendable {
		var removedTaskRecords = [ItemEnumerationTaskRecord]()
		var createdTasks = [ItemEnumerationTask]()

		let itemMetadataManager: ItemMetadataManager

		init(itemMetadataManager: ItemMetadataManager) {
			self.itemMetadataManager = itemMetadataManager
		}

		func createTask(for item: ItemMetadata, pageToken: String?) throws -> ItemEnumerationTask {
			let taskRecord = ItemEnumerationTaskRecord(correspondingItem: item.id!, pageToken: pageToken)
			let cloudPath = try itemMetadataManager.getCloudPath(for: item.id!)
			let task = ItemEnumerationTask(taskRecord: taskRecord, itemMetadata: item, cloudPath: cloudPath)
			createdTasks.append(task)
			return task
		}

		func removeTaskRecord(_ task: ItemEnumerationTaskRecord) throws {
			removedTaskRecords.append(task)
		}
	}

	/// @unchecked Sendable: test double, never touched concurrently
	class DownloadTaskManagerMock: DownloadTaskManager, @unchecked Sendable {
		var removedTasks = [DownloadTaskRecord]()
		var lastOnURLSessionTaskCreation: URLSessionDownloadTaskCreationHook?
		var finishDownloadThrowableError: Error?
		var finishDownloadReceivedInvocations = [(taskRecord: DownloadTaskRecord, downloadedFileURL: URL, lastModifiedDate: Date?, contentHash: String?)]()
		/// Replaces the publication of the downloaded file.
		var finishDownloadClosure: ((DownloadTaskRecord, URL) throws -> FinishedDownload?)?
		weak var cachedFileManager: CachedFileManagerMock?

		let itemMetadataManager: ItemMetadataManager

		init(itemMetadataManager: ItemMetadataManager) {
			self.itemMetadataManager = itemMetadataManager
		}

		func createTask(for item: ItemMetadata, localURL: URL, onURLSessionTaskCreation: URLSessionDownloadTaskCreationHook?) throws -> DownloadTask {
			lastOnURLSessionTaskCreation = onURLSessionTaskCreation
			let taskRecord = DownloadTaskRecord(correspondingItem: item.id!, localURL: localURL)
			let cloudPath = try itemMetadataManager.getCloudPath(for: item.id!)
			return DownloadTask(taskRecord: taskRecord, itemMetadata: item, cloudPath: cloudPath, onURLSessionTaskCreation: onURLSessionTaskCreation)
		}

		/// Publishes every download. The tests of the real manager cover what it keeps.
		func finishDownload(_ taskRecord: DownloadTaskRecord, downloadedFileURL: URL, lastModifiedDate: Date?, contentHash: String?) throws -> FinishedDownload? {
			if let error = finishDownloadThrowableError {
				throw error
			}
			finishDownloadReceivedInvocations.append((taskRecord: taskRecord, downloadedFileURL: downloadedFileURL, lastModifiedDate: lastModifiedDate, contentHash: contentHash))
			if let finishDownloadClosure = finishDownloadClosure {
				return try finishDownloadClosure(taskRecord, downloadedFileURL)
			}
			guard try itemMetadataManager.getCachedMetadata(for: taskRecord.correspondingItem) != nil else {
				return nil
			}
			try CachedFileDBManager.publish(downloadedFileURL, at: taskRecord.localURL)
			try cachedFileManager?.cacheLocalFileInfo(for: taskRecord.correspondingItem, localURL: taskRecord.localURL, lastModifiedDate: lastModifiedDate)
			return try FinishedDownload(itemMetadata: itemMetadataManager.setStatusCode(to: .isUploaded, forItemWithID: taskRecord.correspondingItem), outcome: .published(replacedAnotherVersion: false))
		}

		func removeTaskRecord(_ task: DownloadTaskRecord) throws {
			removedTasks.append(task)
		}
	}

	/// @unchecked Sendable: all state is guarded by `lock`, because a provider call reads it concurrently
	/// Keys entries by account and normalized vault path bytes, as `MoveLeftoverLockDBManager` does, so that an entry written under another binding stays invisible.
	final class MoveLeftoverLockManagerMock: MoveLeftoverLockManager, @unchecked Sendable {
		private let lock = NSLock()
		private var storedEntries = [(key: MoveLeftoverLockKey, entry: MoveLeftoverLockEntry)]()
		private var recordedCalls = [String]()
		private var addEntryError: Error?
		private var removeEntryError: Error?
		private var entriesError: Error?
		private var removeEntryHandler: (() -> Void)?

		var storedOperationIDs: [String] {
			lock.withLock { storedEntries.map(\.entry.operationID) }
		}

		/// The `addEntry` and `removeEntry` calls that didn't throw, in call order.
		var calls: [String] {
			lock.withLock { recordedCalls }
		}

		func failAddEntry(with error: Error) {
			lock.withLock { addEntryError = error }
		}

		func failRemoveEntry(with error: Error) {
			lock.withLock { removeEntryError = error }
		}

		/// Fails `entries` and `entriesWithReceipts`.
		func failEntries(with error: Error?) {
			lock.withLock { entriesError = error }
		}

		/// Runs `handler` after each successful `removeEntry`.
		func onRemoveEntry(_ handler: @escaping () -> Void) {
			lock.withLock { removeEntryHandler = handler }
		}

		/// Stores an entry with the receipt of `VaultProviderMock`, as a move's commit would.
		@discardableResult
		func seedEntry(receipt: Data = VaultProviderMock.encodedReceipt(), binding: MoveLeftoverLockBinding = CloudTaskExecutorTestCase.moveLeftoverLockBinding) -> String {
			let operationID = UUID().uuidString
			let key = MoveLeftoverLockKey(binding)
			lock.withLock { storedEntries.append((key: key, entry: MoveLeftoverLockEntry(operationID: operationID, receipt: receipt))) }
			return operationID
		}

		func addEntry(accountUID: String, vaultPath: CloudPath, receipt: Data) throws -> String {
			try lock.withLock {
				if let error = addEntryError {
					throw error
				}
				recordedCalls.append("addEntry")
				let operationID = UUID().uuidString
				storedEntries.append((key: Self.key(accountUID: accountUID, vaultPath: vaultPath), entry: MoveLeftoverLockEntry(operationID: operationID, receipt: receipt)))
				return operationID
			}
		}

		func removeEntry(operationID: String, accountUID: String, vaultPath: CloudPath) throws {
			let handler = try lock.withLock {
				if let error = removeEntryError {
					throw error
				}
				recordedCalls.append("removeEntry")
				let key = Self.key(accountUID: accountUID, vaultPath: vaultPath)
				storedEntries.removeAll { $0.key == key && $0.entry.operationID == operationID }
				return removeEntryHandler
			}
			handler?()
		}

		func clearEntries() {
			lock.withLock { storedEntries.removeAll() }
		}

		func entries(accountUID: String, vaultPath: CloudPath) throws -> [String] {
			try entriesWithReceipts(accountUID: accountUID, vaultPath: vaultPath).map(\.operationID)
		}

		func entriesWithReceipts(accountUID: String, vaultPath: CloudPath) throws -> [MoveLeftoverLockEntry] {
			try lock.withLock {
				if let error = entriesError {
					throw error
				}
				let key = Self.key(accountUID: accountUID, vaultPath: vaultPath)
				return storedEntries.filter { $0.key == key }.map(\.entry)
			}
		}

		func copyEntries(accountUID _: String, from _: CloudPath, to _: CloudPath) throws -> [String] {
			throw MockError.notMocked
		}

		func removeEntries(_: [String], accountUID _: String, vaultPath _: CloudPath) throws {
			throw MockError.notMocked
		}

		func removeAllEntries(accountUID _: String, vaultPath _: CloudPath) throws {
			throw MockError.notMocked
		}

		private static func key(accountUID: String, vaultPath: CloudPath) -> MoveLeftoverLockKey {
			return MoveLeftoverLockKey(MoveLeftoverLockBinding(accountUID: accountUID, vaultPath: vaultPath))
		}
	}

	enum CloudTaskTestError: Error {
		case correctPassthrough
	}

	/// A folder that does not exist yet holds nothing. Any other failure has to surface, because two empty results would look like a clean-up.
	func getScratchFolders() throws -> Set<String> {
		do {
			return try Set(FileManager.default.contentsOfDirectory(atPath: AppTemporaryDirectory.url().path))
		} catch CocoaError.fileReadNoSuchFile {
			return []
		}
	}
}

extension WorkflowFactory {
	func createWorkflow(for deletionTask: DeletionTask) throws -> Workflow<Void> {
		return try createWorkflow(for: deletionTask, dependency: createDependency(forDeletionOfItemWithID: deletionTask.taskRecord.correspondingItem))
	}

	func createWorkflow(for reparentTask: ReparentTask) throws -> Workflow<FileProviderItem> {
		let taskRecord = reparentTask.taskRecord
		let targetPlace = ItemPlace(parentID: taskRecord.newParentID, name: taskRecord.targetCloudPath.lastPathComponent)
		return try createWorkflow(for: reparentTask, dependency: createDependency(forMoveOfItemWithID: taskRecord.correspondingItem, to: targetPlace, changeKind: .move), onDeletionsCancelled: { _ in })
	}
}

extension ReparentTaskManager {
	func finishMove(_ taskRecord: ReparentTaskRecord) throws -> ItemMetadata? {
		return try finishMove(taskRecord, cancellingDeletions: false)?.itemMetadata
	}

	func restoreItem(afterFailedMove taskRecord: ReparentTaskRecord) throws -> FailedMoveOutcome {
		return try restoreItem(afterFailedMove: taskRecord, cancellingDeletions: false)
	}
}

extension WorkflowDependencyFactory {
	var holdsNoLocks: Bool {
		return readers.isEmpty && writers.isEmpty && itemChanges.isEmpty
	}

	/// Of work that locks only the item, without its places and the folders above it.
	func createDependency(forItemWithID id: Int64, changeKind: ItemChange.Kind? = nil) -> WorkflowDependency {
		return createDependencies(for: LockScope(itemID: id, itemPlaces: [], folderIDs: []), lockType: .write, changeKind: changeKind)
	}
}

/// Holds files in memory and answers through `provider`.
final class CloudStub: Sendable {
	struct File {
		var content = ""
		var lastModifiedDate: Date?
		var itemType = CloudItemType.file
		/// Of its own for each file, as if every one came from another save.
		let version = CloudItemVersion(UUID().uuidString)
	}

	private struct State {
		var files = [CloudPath: File]()
		var requests = [String]()
		var createdPaths = [CloudPath]()
		var uploadCount = 0
		var reportsDates = true
		var reportsVersions = true
		var reportsOtherSizes = false
		var onRequest: (@Sendable (String) async throws -> Void)?
	}

	let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
	private let state = OSAllocatedUnfairLock(initialState: State())

	init() {
		provider.fetchItemMetadataResponse = { [unowned self] cloudPath in
			try await receive("fetch \(cloudPath.path)")
			return try metadata(at: cloudPath)
		}
		provider.downloadFileResponse = { [unowned self] cloudPath, localURL in
			try await receive("download \(cloudPath.path)")
			let metadata = try metadata(at: cloudPath)
			guard metadata.itemType == .file else {
				throw CloudProviderError.itemTypeMismatch
			}
			try Data(XCTUnwrap(self[cloudPath]).content.utf8).write(to: localURL, options: .withoutOverwriting)
			return metadata
		}
		provider.uploadFileResponse = { [unowned self] localURL, cloudPath, mode in
			let content = try String(contentsOf: localURL, encoding: .utf8)
			try await receive("\(mode == .createOnly ? "create" : "replace") \(cloudPath.path) \(content)")
			try state.withLock { state in
				let file = state.files[cloudPath]
				let isAllowed = switch mode {
				case .createOnly:
					file == nil
				case .replace:
					file == nil || file?.itemType == .file
				case let .replaceVersion(version):
					file?.itemType == .file && file?.version == version
				}
				guard isAllowed else {
					throw CloudProviderError.itemAlreadyExists
				}
				state.uploadCount += 1
				if state.files[cloudPath] == nil {
					state.createdPaths.append(cloudPath)
				}
				state.files[cloudPath] = File(content: content, lastModifiedDate: state.reportsDates ? Date(timeIntervalSince1970: 1000 + TimeInterval(state.uploadCount)) : nil)
			}
			let metadata = try metadata(at: cloudPath)
			let size = state.withLock { $0.reportsOtherSizes } ? content.utf8.count + 1 : metadata.size
			return CloudItemMetadata(name: metadata.name, cloudPath: cloudPath, itemType: .file, lastModifiedDate: metadata.lastModifiedDate, size: size)
		}
		provider.fetchItemListResponse = { [unowned self] cloudPath, _ in
			try await receive("list \(cloudPath.path)")
			let paths = state.withLock { $0.files.keys.filter { $0.deletingLastPathComponent() == cloudPath } }
			return try CloudItemList(items: paths.sorted { $0.path < $1.path }.map(metadata(at:)))
		}
		provider.deleteFileResponse = { [unowned self] cloudPath in
			try await receive("delete \(cloudPath.path)")
			_ = try metadata(at: cloudPath)
			self[cloudPath] = nil
		}
		answerFolderChangesAndMoves()
	}

	private func answerFolderChangesAndMoves() {
		provider.createFolderResponse = { [unowned self] cloudPath in
			try await receive("createFolder \(cloudPath.path)")
			try state.withLock { state in
				guard state.files[cloudPath] == nil else {
					throw CloudProviderError.itemAlreadyExists
				}
				state.files[cloudPath] = File(itemType: .folder)
			}
		}
		provider.deleteFolderResponse = { [unowned self] cloudPath in
			try await receive("deleteFolder \(cloudPath.path)")
			_ = try metadata(at: cloudPath)
			state.withLock { state in
				state.files = state.files.filter { !$0.key.contains(cloudPath) }
			}
		}
		provider.moveFileResponse = { [unowned self] sourceCloudPath, targetCloudPath in
			try await receive("moveFile \(sourceCloudPath.path) \(targetCloudPath.path)")
			try move(sourceCloudPath, to: targetCloudPath)
		}
		provider.moveFolderResponse = { [unowned self] sourceCloudPath, targetCloudPath in
			try await receive("moveFolder \(sourceCloudPath.path) \(targetCloudPath.path)")
			try move(sourceCloudPath, to: targetCloudPath)
		}
	}

	/// Takes along what lies below the item.
	private func move(_ sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) throws {
		try state.withLock { state in
			guard state.files[sourceCloudPath] != nil else {
				throw CloudProviderError.itemNotFound
			}
			guard state.files[targetCloudPath] == nil else {
				throw CloudProviderError.itemAlreadyExists
			}
			for (cloudPath, file) in state.files where cloudPath.contains(sourceCloudPath) {
				state.files[cloudPath] = nil
				state.files[CloudPath(targetCloudPath.path + cloudPath.path.dropFirst(sourceCloudPath.path.count))] = file
			}
		}
	}

	subscript(cloudPath: CloudPath) -> File? {
		get { state.withLock { $0.files[cloudPath] } }
		set { state.withLock { $0.files[cloudPath] = newValue } }
	}

	/// The requests in the order in which they arrived, also those that failed. An upload is a `replace` or, if it must not replace a file, a `create`.
	var requests: [String] {
		return state.withLock { $0.requests }
	}

	var uploads: [String] {
		return requests.filter { $0.hasPrefix("replace ") || $0.hasPrefix("create ") }
	}

	/// The contents of every file and, empty, of every folder by path.
	var contents: [String: String] {
		return state.withLock { state in
			Dictionary(uniqueKeysWithValues: state.files.map { ($0.key.path, $0.value.content) })
		}
	}

	var createdPaths: [CloudPath] {
		return state.withLock { $0.createdPaths }
	}

	func stopReportingDates() {
		state.withLock { $0.reportsDates = false }
	}

	/// As a WebDAV server without strong ETags.
	func stopReportingVersions() {
		state.withLock { $0.reportsVersions = false }
	}

	/// As if another version was written right after each upload.
	func reportOtherSizes() {
		state.withLock { $0.reportsOtherSizes = true }
	}

	/// Runs `handler` before each request is answered. An error that it throws becomes the answer.
	func onRequest(_ handler: @escaping @Sendable (String) async throws -> Void) {
		state.withLock { $0.onRequest = handler }
	}

	/// A response that a test sets itself has to call this. Otherwise, `requests` and `onRequest(_:)` miss it.
	func receive(_ request: String) async throws {
		let handler = state.withLock { state in
			state.requests.append(request)
			return state.onRequest
		}
		try await handler?(request)
	}

	private func metadata(at cloudPath: CloudPath) throws -> CloudItemMetadata {
		guard let file = self[cloudPath] else {
			throw CloudProviderError.itemNotFound
		}
		let version = file.itemType == .file && state.withLock { $0.reportsVersions } ? file.version : nil
		return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: file.itemType, lastModifiedDate: file.lastModifiedDate, size: file.itemType == .file ? file.content.utf8.count : nil, version: version)
	}
}

struct CloudProviderErrorMockResponses {
	var fetchItemMetadataResponse: (@Sendable (CloudPath) async throws -> CloudItemMetadata)?
	var fetchItemListResponse: (@Sendable (CloudPath, String?) async throws -> CloudItemList)?
	var downloadFileResponse: (@Sendable (CloudPath, URL) async throws -> CloudItemMetadata)?
	var uploadFileResponse: (@Sendable (URL, CloudPath, CloudUploadMode) async throws -> CloudItemMetadata)?
	var downloadFileReceivedOnTaskCreation: URLSessionDownloadTaskCreationHook?
	var uploadFileReceivedOnTaskCreation: URLSessionUploadTaskCreationHook?
	var deleteFileResponse: (@Sendable (CloudPath) async throws -> Void)?
	var deleteFolderResponse: (@Sendable (CloudPath) async throws -> Void)?
	var moveFileResponse: (@Sendable (CloudPath, CloudPath) async throws -> Void)?
	var moveFolderResponse: (@Sendable (CloudPath, CloudPath) async throws -> Void)?
	var createFolderResponse: (@Sendable (CloudPath) async throws -> Void)?
}
