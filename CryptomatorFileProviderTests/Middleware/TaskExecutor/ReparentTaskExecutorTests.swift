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

	func testFileMoveLocksOtherInstancesOnlyWhileRunning() async throws {
		try await assertMoveLocksOtherInstancesOnlyWhileRunning(type: .file)
	}

	func testFolderMoveLocksOtherInstancesOnlyWhileRunning() async throws {
		try await assertMoveLocksOtherInstancesOnlyWhileRunning(type: .folder)
	}

	func testFileMoveWithSourceRemainingKeepsLockAndFinalizes() async throws {
		try await assertMoveWithSourceRemainingKeepsLockAndFinalizes(type: .file)
	}

	func testFolderMoveWithSourceRemainingKeepsLockAndFinalizes() async throws {
		try await assertMoveWithSourceRemainingKeepsLockAndFinalizes(type: .folder)
	}

	func testFailedFileMoveKeepsItsLock() async throws {
		try await assertFailedMoveKeepsItsLock(type: .file, failure: CloudProviderError.noInternetConnection)
	}

	func testFailedFolderMoveKeepsItsLock() async throws {
		try await assertFailedMoveKeepsItsLock(type: .folder, failure: CloudProviderError.noInternetConnection)
	}

	func testCancelledFileMoveKeepsItsLock() async throws {
		try await assertFailedMoveKeepsItsLock(type: .file, failure: CancellationError())
	}

	func testCancelledFolderMoveKeepsItsLock() async throws {
		try await assertFailedMoveKeepsItsLock(type: .folder, failure: CancellationError())
	}

	func testFileMoveRejectedBeforeCopyingRemovesItsLock() async throws {
		try await assertMoveRejectedBeforeCopyingRemovesItsLock(type: .file)
	}

	func testFolderMoveRejectedBeforeCopyingRemovesItsLock() async throws {
		try await assertMoveRejectedBeforeCopyingRemovesItsLock(type: .folder)
	}

	func testFileMoveIsNotDispatchedWithoutItsLock() async throws {
		try await assertMoveIsNotDispatchedWithoutItsLock(type: .file)
	}

	func testFolderMoveIsNotDispatchedWithoutItsLock() async throws {
		try await assertMoveIsNotDispatchedWithoutItsLock(type: .folder)
	}

	func testFolderMoveKeepsLockWhoseRemovalFailed() async throws {
		let lockManagerMock = try XCTUnwrap(moveLeftoverLockManagerMock)
		let provider = createProvider(movingWith: .folder) {
			lockManagerMock.failRemoveEntry(with: CloudTaskTestError.correctPassthrough)
		}
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testMoveWithSourceRemainingFinalizesInUnboundVault() async throws {
		let provider = createProvider(movingWith: .folder) {
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.removedReparentTasks)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	private func assertMoveLocksOtherInstancesOnlyWhileRunning(type: CloudItemType) async throws {
		let moveLeftoverLock = createMoveLeftoverLock()
		let otherLock = createMoveLeftoverLock()
		let observedLocks = OSAllocatedUnfairLock(initialState: [Bool]())
		let provider = createProvider(movingWith: type) {
			observedLocks.withLock { $0 = [moveLeftoverLock.isLocked(), otherLock.isLocked()] }
		}

		_ = try await createExecutor(provider: provider, moveLeftoverLock: moveLeftoverLock).execute(task: createReparentTask(type: type))
		XCTAssertEqual([false, true], observedLocks.withLock { $0 })
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	private func assertMoveWithSourceRemainingKeepsLockAndFinalizes(type: CloudItemType) async throws {
		let provider = createProvider(movingWith: type) {
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let reparentTask = try createReparentTask(type: type)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		try assertPersisted(reparentTask.itemMetadata, statusCode: .isUploaded)
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.removedReparentTasks)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
		XCTAssert(createMoveLeftoverLock().isLocked())
	}

	private func assertFailedMoveKeepsItsLock(type: CloudItemType, failure: any Error & Sendable) async throws {
		let provider = createProvider(movingWith: type) {
			throw failure
		}

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: createReparentTask(type: type)))
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
		XCTAssert(createMoveLeftoverLock().isLocked())
		XCTAssert(reparentTaskManagerMock.removedReparentTasks.isEmpty)
	}

	private func assertMoveRejectedBeforeCopyingRemovesItsLock(type: CloudItemType) async throws {
		let provider = createProvider(movingWith: type) {
			throw CloudProviderError.itemAlreadyExists
		}

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: createReparentTask(type: type)))
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	private func assertMoveIsNotDispatchedWithoutItsLock(type: CloudItemType) async throws {
		moveLeftoverLockManagerMock.failAddEntry(with: CloudTaskTestError.correctPassthrough)
		let moveDispatched = OSAllocatedUnfairLock(initialState: false)
		let provider = createProvider(movingWith: type) {
			moveDispatched.withLock { $0 = true }
		}

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLock()).execute(task: createReparentTask(type: type))) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Rejected with the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(moveDispatched.withLock { $0 })
	}

	private func createProvider(movingWith type: CloudItemType, response: @escaping @Sendable () async throws -> Void) -> CloudProvider {
		let provider = CloudProviderErrorMock()
		if type == .folder {
			provider.moveFolderResponse = { _, _ in try await response() }
		} else {
			provider.moveFileResponse = { _, _ in try await response() }
		}
		return provider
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
