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
	private let targetParentID: Int64 = 3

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
				XCTFail("Threw the wrong error: \(error)")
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
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	// MARK: - Move Leftover Lock

	func testFileMoveNeverTouchesTheLock() async throws {
		let provider = VaultProviderMock()
		let reparentTask = try createReparentTask(type: .file)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(["moveFile /Test /Folder/Moved"], provider.calls)
		XCTAssert(moveLeftoverLockManagerMock.calls.isEmpty)
	}

	func testCleanFolderMoveRemovesItsEntry() async throws {
		let provider = VaultProviderMock()
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(["addEntry", "removeEntry"], moveLeftoverLockManagerMock.calls)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	func testCleanFolderMoveKeepsEntryWhoseRemovalFailedAndSchedulesCleanup() async throws {
		let provider = VaultProviderMock()
		let cleanupScheduled = XCTestExpectation(description: "Cleanup scheduled")
		provider.responses.cleanupMoveSource = { _ in
			cleanupScheduled.fulfill()
			return .unresolved
		}
		moveLeftoverLockManagerMock.failRemoveEntry(with: CloudTaskTestError.correctPassthrough)
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
		await fulfillment(of: [cleanupScheduled], timeout: 5.0)
	}

	func testFileMoveWithSourceRemainingFinalizes() async throws {
		try await assertMoveWithSourceRemainingFinalizesWithoutLock(type: .file, bound: true)
	}

	func testUnboundFolderMoveWithSourceRemainingFinalizes() async throws {
		try await assertMoveWithSourceRemainingFinalizesWithoutLock(type: .folder, bound: false)
	}

	func testFolderMoveRefusedBeforeCommitPutsItemBack() async throws {
		try await assertFolderMoveRefusedBeforeCommitPutsItemBack(with: .itemAlreadyExists)
	}

	func testFolderMoveIntoAliasRefusedBeforeCommitPutsItemBack() async throws {
		try await assertFolderMoveRefusedBeforeCommitPutsItemBack(with: .invalidPath)
	}

	func testFolderMoveTakenAfterCommitKeepsItemAndEntry() async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.itemAlreadyExists
		}
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let reparentTask = try createReparentTask(type: .folder)
		reparentTaskManagerMock.reparentTasks[2] = reparentTask.taskRecord
		reparentTaskManagerMock.associatedItemMetadata[2] = reparentTask.itemMetadata
		let moveLeftoverLock = createMoveLeftoverLockGeneration(provider: provider)

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: moveLeftoverLock).execute(task: reparentTask)) { error in
			XCTAssertEqual(.itemAlreadyExists, error as? CloudProviderError)
		}
		XCTAssertNotNil(reparentTaskManagerMock.reparentTasks[2])
		XCTAssertEqual("Moved", reparentTask.itemMetadata.name)
		XCTAssertEqual(targetParentID, reparentTask.itemMetadata.parentID)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testFolderMoveRefusedAtExecutionPutsItemBack() async throws {
		let provider = VaultProviderMock()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		moveLeftoverLockManagerMock.seedEntry()
		let reparentTask = try createReparentTask(type: .folder)
		reparentTaskManagerMock.reparentTasks[2] = reparentTask.taskRecord
		reparentTaskManagerMock.associatedItemMetadata[2] = reparentTask.itemMetadata

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		assertPutBackAtSource(item)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		XCTAssertEqual(["cleanupMoveSource"], provider.calls)
	}

	func testCommittedConnectionLossReachesErrorMapperUnwrapped() async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.noInternetConnection
		}
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let reparentTask = try createReparentTask(type: .folder)
		let workflowFactory = WorkflowFactory(provider: provider, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, maxParallelUploads: 1, maxParallelDownloads: 1, domainIdentifier: .test, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		await XCTAssertThrowsAsyncError(try await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: reparentTask))) { error in
			XCTAssertEqual(NSFileProviderErrorDomain, (error as NSError).domain)
			XCTAssertEqual(NSFileProviderError.serverUnreachable.rawValue, (error as NSError).code)
		}
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	private func assertFolderMoveRefusedBeforeCommitPutsItemBack(with refusal: CloudProviderError, file: StaticString = #filePath, line: UInt = #line) async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, _ in
			throw refusal
		}
		let reparentTask = try createReparentTask(type: .folder)
		reparentTaskManagerMock.reparentTasks[2] = reparentTask.taskRecord
		reparentTaskManagerMock.associatedItemMetadata[2] = reparentTask.itemMetadata

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		assertPutBackAtSource(item, file: file, line: line)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2], file: file, line: line)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty, file: file, line: line)
	}

	private func assertPutBackAtSource(_ item: FileProviderItem, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode, file: file, line: line)
		XCTAssertEqual("Test", item.metadata.name, file: file, line: line)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, item.metadata.parentID, file: file, line: line)
	}

	private func assertMoveWithSourceRemainingFinalizesWithoutLock(type: CloudItemType, bound: Bool) async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFile = { _, _ in
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		provider.responses.moveFolder = { _, _, _ in
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let reparentTask = try createReparentTask(type: type)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: bound ? createMoveLeftoverLockGeneration(provider: provider) : nil).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		try assertPersisted(reparentTask.itemMetadata, statusCode: .isUploaded)
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.removedReparentTasks)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	private func createReparentTask(type: CloudItemType) throws -> ReparentTask {
		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Moved")
		let itemMetadata = ItemMetadata(id: 2, name: "Moved", type: type, size: nil, parentID: targetParentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newParentID: targetParentID)
		return ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
	}

	private func createExecutor(provider: CloudProvider, moveLeftoverLock: MoveLeftoverLockGeneration?) -> ReparentTaskExecutor {
		return ReparentTaskExecutor(domainIdentifier: .test, provider: provider, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, moveLeftoverLock: moveLeftoverLock)
	}
}
