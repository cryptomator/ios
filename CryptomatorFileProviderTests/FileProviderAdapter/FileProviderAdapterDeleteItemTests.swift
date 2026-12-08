//
//  FileProviderAdapterDeleteItemTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 08.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import os
import XCTest
@testable import CryptomatorFileProvider

class FileProviderAdapterDeleteItemTests: FileProviderAdapterTestCase {
	func testDeleteItemWithFile() async throws {
		let itemID: Int64 = 2
		let cloudPath = CloudPath("/test.txt")
		let itemMetadata = ItemMetadata(id: itemID, name: "test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		try await adapter.deleteItem(withIdentifier: itemIdentifier)

		guard let deletionTask = deletionTaskManagerMock.deletionTasks[itemID] else {
			XCTFail("deletionTask is nil")
			return
		}
		XCTAssertEqual(cloudPath, deletionTask.cloudPath)
		XCTAssertEqual(itemMetadata.id, deletionTask.correspondingItem)
		XCTAssertEqual(itemMetadata.parentID, deletionTask.parentID)
	}

	func testDeleteItemWithFolder() async throws {
		let folderItemID: Int64 = 2
		let fileItemID: Int64 = 3
		let folderCloudPath = CloudPath("/Folder/")
		let folderItemMetadata = ItemMetadata(id: folderItemID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let cloudPath = CloudPath("Folder/test.txt")
		let fileItemMetadata = ItemMetadata(id: fileItemID, name: "test.txt", type: .file, size: nil, parentID: folderItemID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([folderItemMetadata, fileItemMetadata])

		let folderItemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderItemID)
		let fileItemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileItemID)
		let localURLForItem = tmpDirectory.appendingPathComponent("/\(fileItemIdentifier)/test.txt")
		try cachedFileManagerMock.cacheLocalFileInfo(for: fileItemID, localURL: localURLForItem, lastModifiedDate: Date(timeIntervalSinceReferenceDate: 0))

		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())
		try await adapter.deleteItem(withIdentifier: folderItemIdentifier)

		guard let deletionTask = deletionTaskManagerMock.deletionTasks[folderItemID] else {
			XCTFail("deletionTask is nil")
			return
		}
		XCTAssertEqual(folderCloudPath, deletionTask.cloudPath)
		XCTAssertEqual(folderItemMetadata.id, deletionTask.correspondingItem)
		XCTAssertEqual(folderItemMetadata.parentID, deletionTask.parentID)
	}

	func testDeleteItemWithLocallyCachedFile() async throws {
		let itemID: Int64 = 2
		let cloudPath = CloudPath("/test.txt")
		let itemMetadata = ItemMetadata(id: itemID, name: "test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)

		let localURLForItem = tmpDirectory.appendingPathComponent("/\(itemIdentifier)/test.txt")
		try cachedFileManagerMock.cacheLocalFileInfo(for: itemID, localURL: localURLForItem, lastModifiedDate: Date(timeIntervalSinceReferenceDate: 0))

		try await adapter.deleteItem(withIdentifier: itemIdentifier)

		guard let deletionTask = deletionTaskManagerMock.deletionTasks[itemID] else {
			XCTFail("deletionTask is nil")
			return
		}
		XCTAssertEqual(cloudPath, deletionTask.cloudPath)
		XCTAssertEqual(itemMetadata.id, deletionTask.correspondingItem)
		XCTAssertEqual(itemMetadata.parentID, deletionTask.parentID)

		XCTAssertEqual(1, cachedFileManagerMock.removeCachedFile.count)
		XCTAssertEqual(itemID, cachedFileManagerMock.removeCachedFile[0])
	}

	func testDeleteItemWithNonExistentFile() async throws {
		let itemID: Int64 = 2
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)

		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		XCTAssert(metadataManagerMock.cachedMetadata.isEmpty, "Unexpected change of cached metadata.")
		XCTAssert(metadataManagerMock.updatedMetadata.isEmpty, "Unexpected change of cached metadata.")
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected change of cached metadata.")

		XCTAssert(deletionTaskManagerMock.deletionTasks.isEmpty, "Unexpected creation of a deletion task.")
	}

	// MARK: - Move Leftover Lock

	func testFolderDeleteProceedsOnceCleanupResolves() async throws {
		let itemIdentifier = try cacheItem(type: .folder)
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		XCTAssertEqual(["cleanupMoveSource", "deleteFolder /Item"], provider.calls)
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
	}

	func testUnresolvedCleanupRefusesFolderDeleteButNotFileDelete() async throws {
		try await assertFolderDeleteIsRefused { provider in
			provider.responses.cleanupMoveSource = { _ in .unresolved }
		}
	}

	func testFailedCleanupRefusesFolderDelete() async throws {
		try await assertFolderDeleteIsRefused { provider in
			provider.responses.cleanupMoveSource = { _ in
				throw CloudProviderError.noInternetConnection
			}
		}
	}

	private func assertFolderDeleteIsRefused(configuring configure: (VaultProviderMock) -> Void, file: StaticString = #filePath, line: UInt = #line) async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let fileMetadata = ItemMetadata(id: 3, name: "test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([folderMetadata, fileMetadata])
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		configure(provider)
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		await XCTAssertThrowsAsyncError(try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)), file: file, line: line) { error in
			XCTAssertEqual(NSCocoaErrorDomain, (error as NSError).domain, file: file, line: line)
			XCTAssertEqual(CocoaError.Code.fileWriteNoPermission.rawValue, (error as NSError).code, file: file, line: line)
			XCTAssertEqual(MoveLeftoverLockError.folderDeletionLocked(name: "Folder").localizedDescription, error.localizedDescription, file: file, line: line)
		}
		XCTAssertNil(deletionTaskManagerMock.deletionTasks[2], file: file, line: line)
		XCTAssertNotNil(metadataManagerMock.cachedMetadata[2], file: file, line: line)

		let callsBeforeFileDelete = provider.calls.count
		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3))
		await adapter.awaitWorkflows()
		XCTAssertEqual(["deleteFile /test.txt"], Array(provider.calls.dropFirst(callsBeforeFileDelete)), file: file, line: line)
		XCTAssertEqual([3], metadataManagerMock.removedMetadataID, file: file, line: line)
	}

	func testUnlockedBoundVaultDeletesFolder() async throws {
		let itemIdentifier = try cacheItem(type: .folder)
		let provider = VaultProviderMock()
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		XCTAssertEqual(["deleteFolder /Item"], provider.calls)
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
	}

	func testUnreadableMetadataFailsDeleteInBoundVault() async throws {
		let itemIdentifier = try cacheItem(type: .folder)
		// Only the first read fails, so a lock check that skipped it would delete the folder with the second read.
		metadataManagerMock.getCachedMetadataForNextThrowableError = CloudTaskTestError.correctPassthrough
		let provider = VaultProviderMock()
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		await XCTAssertThrowsAsyncError(try await adapter.deleteItem(withIdentifier: itemIdentifier)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(deletionTaskManagerMock.deletionTasks.isEmpty)
		XCTAssertNotNil(metadataManagerMock.cachedMetadata[2])
	}

	// MARK: - Cloud Deletion

	func testDeleteForgetsTheItemWithItsDescendantsAndAgainOnceDeleted() async throws {
		let folderIdentifier = try cacheItem(type: .folder)
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in }
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: folderIdentifier)
		await adapter.awaitWorkflows()

		let childIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)
		XCTAssertEqual([[childIdentifier], [folderIdentifier], [folderIdentifier]], fileProviderItemUpdateDelegateMock.forgetItemsWithIdentifiersReceivedInvocations)
	}

	func testRefusedDeleteForgetsOnlyTheDescendantsItRemoved() async throws {
		let folderIdentifier = try cacheItem(type: .folder)
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		deletionTaskManagerMock.createTaskRecordThrowableError = CloudTaskTestError.correctPassthrough
		let adapter = createAdapter(provider: CloudProviderErrorMock())

		await XCTAssertThrowsAsyncError(try await adapter.deleteItem(withIdentifier: folderIdentifier))
		await adapter.awaitWorkflows()

		XCTAssertEqual([[NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)]], fileProviderItemUpdateDelegateMock.forgetItemsWithIdentifiersReceivedInvocations)
	}

	func testFailedCloudDeleteSignalsItemAgain() async throws {
		let itemIdentifier = try cacheItem(type: .file)
		let provider = CloudProviderErrorMock()
		provider.deleteFileResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		try assertRestored(itemIdentifier, by: adapter)
	}

	func testFailedCloudDeleteClearsMaybeOutdatedFlag() async throws {
		// A listing during the deletion flagged the row, so a later cleanup would remove the restored item.
		let itemMetadata = ItemMetadata(id: 2, name: "Item", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: true)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)
		let provider = CloudProviderErrorMock()
		provider.deleteFileResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		try assertRestored(itemIdentifier, by: adapter)
		XCTAssertEqual(false, metadataManagerMock.persistedSnapshots[2]?.isMaybeOutdated)
	}

	func testFileAlreadyGoneInCloudCountsAsDeleted() async throws {
		let itemIdentifier = try cacheItem(type: .file)
		let provider = CloudProviderErrorMock()
		provider.deleteFileResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
	}

	func testFolderNotFoundInCloudSignalsItemAgain() async throws {
		let itemIdentifier = try cacheItem(type: .folder)
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		try assertRestored(itemIdentifier, by: adapter)
	}

	private func cacheItem(type: CloudItemType) throws -> NSFileProviderItemIdentifier {
		let itemMetadata = ItemMetadata(id: 2, name: "Item", type: type, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)
	}

	private func assertRestored(_ itemIdentifier: NSFileProviderItemIdentifier, by adapter: FileProviderAdapter, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertNil(deletionTaskManagerMock.deletionTasks[2], file: file, line: line)
		XCTAssertEqual([2], deletionTaskManagerMock.removedTaskRecords.map { $0.correspondingItem }, file: file, line: line)
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, file: file, line: line)
		XCTAssertEqual([itemIdentifier], fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map { $0.itemIdentifier }, file: file, line: line)
		XCTAssertEqual(itemIdentifier, try adapter.item(for: itemIdentifier).itemIdentifier, file: file, line: line)
	}
}
