//
//  ReparentTaskExecutorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 28.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import os
import XCTest
@testable import CryptomatorFileProvider

class ReparentTaskExecutorTests: CloudTaskExecutorTestCase {
	func testMoveFileInCloud() async throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Folder/Test.txt")
		let itemMetadata = ItemMetadata(id: 2, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: itemMetadata.parentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		let taskExecutor = ReparentTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, moveLeftoverLock: nil)

		let item = try await taskExecutor.execute(task: reparentTask)
		XCTAssertEqual(.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(ItemStatus.isUploaded, metadataManagerMock.updatedMetadata[0].statusCode)

		XCTAssertEqual(1, metadataManagerMock.updatedMetadata.count)
		XCTAssertEqual(itemMetadata, metadataManagerMock.updatedMetadata[0])
		XCTAssertEqual(cloudProviderMock.movedFiles[sourceCloudPath.path], targetCloudPath.path)

		XCTAssertEqual(1, reparentTaskManagerMock.removedReparentTasks.count)
		XCTAssertEqual(reparentTaskRecord, reparentTaskManagerMock.removedReparentTasks[0])
	}

	func testMoveFolderInCloud() async throws {
		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Test")
		let itemMetadata = ItemMetadata(id: 2, name: "Test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: itemMetadata.parentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		let taskExecutor = ReparentTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, moveLeftoverLock: nil)

		let item = try await taskExecutor.execute(task: reparentTask)
		XCTAssertEqual(.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(ItemStatus.isUploaded, metadataManagerMock.updatedMetadata[0].statusCode)

		XCTAssertEqual(1, metadataManagerMock.updatedMetadata.count)
		XCTAssertEqual(itemMetadata, metadataManagerMock.updatedMetadata[0])
		XCTAssertEqual(cloudProviderMock.movedFolders[sourceCloudPath.path], targetCloudPath.path)

		XCTAssertEqual(1, reparentTaskManagerMock.removedReparentTasks.count)
		XCTAssertEqual(reparentTaskRecord, reparentTaskManagerMock.removedReparentTasks[0])
	}

	func testMoveFileFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.moveFileResponse = { _, _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Folder/Test.txt")
		let itemMetadata = ItemMetadata(id: 2, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: itemMetadata.parentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		let taskExecutor = ReparentTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: reparentTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Rejected with the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	func testMoveFolderFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.moveFolderResponse = { _, _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Test")
		let itemMetadata = ItemMetadata(id: 2, name: "Test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: itemMetadata.parentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		let taskExecutor = ReparentTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: reparentTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Rejected with the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	// MARK: - Move Leftover Lock

	func testFolderMoveLocksOtherInstancesOnlyWhileRunning() async throws {
		let moveLeftoverLock = createMoveLeftoverLock()
		let otherLock = createMoveLeftoverLock()
		let observedLocks = OSAllocatedUnfairLock(initialState: [Bool]())
		let provider = CloudProviderErrorMock()
		provider.moveFolderResponse = { _, _ in
			observedLocks.withLock { $0 = [moveLeftoverLock.isLocked(), otherLock.isLocked()] }
		}

		_ = try await createExecutor(provider: provider, moveLeftoverLock: moveLeftoverLock).execute(task: createReparentTask(type: .folder))
		XCTAssertEqual([false, true], observedLocks.withLock { $0 })
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	func testFolderMoveWithSourceRemainingKeepsLockAndFinalizes() async throws {
		let provider = CloudProviderErrorMock()
		provider.moveFolderResponse = { _, _ in
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		try assertPersisted(reparentTask.itemMetadata, statusCode: .isUploaded)
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.removedReparentTasks)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
		XCTAssert(createMoveLeftoverLock().isLocked())
	}

	func testFailedFolderMoveRemovesItsLock() async throws {
		let provider = CloudProviderErrorMock()
		provider.moveFolderResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: createReparentTask(type: .folder))) { error in
			XCTAssertEqual(.noInternetConnection, error as? CloudProviderError)
		}
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
		XCTAssert(reparentTaskManagerMock.removedReparentTasks.isEmpty)
	}

	func testFolderMoveIsNotDispatchedWithoutItsLock() async throws {
		moveLeftoverLockManagerMock.failAddEntry(with: CloudTaskTestError.correctPassthrough)
		let moveDispatched = OSAllocatedUnfairLock(initialState: false)
		let provider = CloudProviderErrorMock()
		provider.moveFolderResponse = { _, _ in
			moveDispatched.withLock { $0 = true }
		}

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: createReparentTask(type: .folder))) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Rejected with the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(moveDispatched.withLock { $0 })
	}

	func testFolderMoveKeepsLockWhoseRemovalFailed() async throws {
		let lockManagerMock = try XCTUnwrap(moveLeftoverLockManagerMock)
		let provider = CloudProviderErrorMock()
		provider.moveFolderResponse = { _, _ in
			lockManagerMock.failRemoveEntry(with: CloudTaskTestError.correctPassthrough)
		}
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testFileMoveWithSourceRemainingAddsLockAndFinalizes() async throws {
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { _, _ in
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let reparentTask = try createReparentTask(type: .file)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.removedReparentTasks)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testCleanFileMoveAddsNoLock() async throws {
		let reparentTask = try createReparentTask(type: .file)

		let item = try await createExecutor(provider: cloudProviderMock, moveLeftoverLock: createMoveLeftoverLock()).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual("/Folder/Test", cloudProviderMock.movedFiles["/Test"])
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	func testMoveWithSourceRemainingFinalizesInUnboundVault() async throws {
		let provider = CloudProviderErrorMock()
		provider.moveFolderResponse = { _, _ in
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.removedReparentTasks)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	private func createReparentTask(type: CloudItemType) throws -> ReparentTask {
		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Test")
		let itemMetadata = ItemMetadata(id: 2, name: "Test", type: type, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: itemMetadata.parentID)
		return ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
	}

	private func createExecutor(provider: CloudProvider, moveLeftoverLock: VaultMoveLeftoverLock?) -> ReparentTaskExecutor {
		return ReparentTaskExecutor(domainIdentifier: .test, provider: provider, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, moveLeftoverLock: moveLeftoverLock)
	}
}
