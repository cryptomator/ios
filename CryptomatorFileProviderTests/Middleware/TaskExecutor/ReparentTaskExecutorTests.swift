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
		seed(reparentTask)
		let taskExecutor = createExecutor(provider: cloudProviderMock, moveLeftoverLock: nil)

		let item = try await taskExecutor.execute(task: reparentTask)
		XCTAssertEqual(.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(cloudProviderMock.movedFiles[sourceCloudPath.path], targetCloudPath.path)
		assertFinished(reparentTask, returning: item)
	}

	func testMoveFolderInCloud() async throws {
		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Test")
		let itemMetadata = ItemMetadata(id: 2, name: "Test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: itemMetadata.parentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		seed(reparentTask)
		let taskExecutor = createExecutor(provider: cloudProviderMock, moveLeftoverLock: nil)

		let item = try await taskExecutor.execute(task: reparentTask)
		XCTAssertEqual(.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(cloudProviderMock.movedFolders[sourceCloudPath.path], targetCloudPath.path)
		assertFinished(reparentTask, returning: item)
	}

	func testMoveStillSucceedsWhenTheCachedFileLookupFails() async throws {
		let reparentTask = try createReparentTask(type: .file)
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = CloudTaskTestError.correctPassthrough

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertNil(item.localURL)
		assertFinished(reparentTask, returning: item)
	}

	func testRefusedMoveIsPutBackWhenTheCachedFileLookupFails() async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFile = { _, _ in
			throw CloudProviderError.itemAlreadyExists
		}
		let reparentTask = try createReparentTask(type: .file)
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = CloudTaskTestError.correctPassthrough

		let item = try await createExecutor(provider: provider, moveLeftoverLock: nil).execute(task: reparentTask)
		assertPutBackAtSource(item)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
	}

	func testMoveWhoseRecordALaterMoveReplacedReturnsTheCurrentRow() async throws {
		let reparentTask = try createReparentTask(type: .file)
		reparentTaskManagerMock.reparentTasks[2] = ReparentTaskRecord(correspondingItem: 2, sourceCloudPath: CloudPath("/Folder/Moved"), targetCloudPath: CloudPath("/Later"), oldParentID: targetParentID, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let currentRow = ItemMetadata(id: 2, name: "Later", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = currentRow

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssert(item.metadata === currentRow)
		XCTAssertNotNil(reparentTaskManagerMock.reparentTasks[2], "Released the later move's record")
	}

	func testMoveStillSucceedsWhenTheUploadRecordLookupFails() async throws {
		let reparentTask = try createReparentTask(type: .file)
		uploadTaskManagerMock.getTaskRecordForThrowableError = CloudTaskTestError.correctPassthrough
		let localURL = URL(fileURLWithPath: "/cached/Moved")
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertNil(item.error)
		XCTAssertEqual(localURL, item.localURL, "Dropped the cached file info it could read")
		assertFinished(reparentTask, returning: item)
	}

	func testMovedItemCarriesItsUploadErrorWhenTheCachedFileLookupFails() async throws {
		let reparentTask = try createReparentTask(type: .file)
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = CloudTaskTestError.correctPassthrough
		let uploadError = NSFileProviderError(.serverUnreachable) as NSError
		uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: uploadError.code, uploadErrorDomain: uploadError.domain, uploadStartedAt: nil)

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(uploadError, item.error as NSError?)
		XCTAssertNil(item.localURL)
	}

	func testMovedItemCarriesItsRecordedUploadError() async throws {
		let reparentTask = try createReparentTask(type: .file)
		let uploadError = NSFileProviderError(.serverUnreachable) as NSError
		uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: uploadError.code, uploadErrorDomain: uploadError.domain, uploadStartedAt: nil)

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(uploadError, item.error as NSError?)
	}

	func testMoveWhoseItemIsGoneThrowsNoSuchItem() async throws {
		let reparentTask = try createReparentTask(type: .file)
		reparentTaskManagerMock.reparentTasks[2] = nil
		metadataManagerMock.cachedMetadata[2] = nil

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)) { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem), error as? NSFileProviderError)
		}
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
		let taskExecutor = createExecutor(provider: errorCloudProviderMock, moveLeftoverLock: nil)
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
		let taskExecutor = createExecutor(provider: errorCloudProviderMock, moveLeftoverLock: nil)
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
		await fulfillment(of: [cleanupScheduled], timeout: 120.0)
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

	func testMoveIntoAFolderFoundLostMeanwhilePutsItemBack() async throws {
		for (type, bound) in [(CloudItemType.file, false), (.folder, false), (.folder, true)] {
			let provider = VaultProviderMock()
			let targetParent = ItemMetadata(id: targetParentID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			metadataManagerMock.cachedMetadata[targetParentID] = targetParent
			let reparentTask = try createReparentTask(type: type)
			let taskExecutor = createExecutor(provider: provider, moveLeftoverLock: bound ? createMoveLeftoverLockGeneration(provider: provider) : nil)
			targetParent.isGoneFromTheCloud = true

			let item = try await taskExecutor.execute(task: reparentTask)

			assertPutBackAtSource(item)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
			XCTAssertEqual([], provider.calls)
		}
	}

	func testFolderMoveTakenAfterCommitKeepsItemAndEntry() async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.itemAlreadyExists
		}
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let reparentTask = try createReparentTask(type: .folder)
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
		let workflowFactory = WorkflowFactory(provider: provider, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, downloadTaskManager: downloadTaskManagerMock, maxParallelUploads: 1, maxParallelDownloads: 1, domainIdentifier: .test, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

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
		assertFinished(reparentTask, returning: item)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	/// Asserts against the row `finishMove` returned, not against the task's captured metadata.
	private func assertFinished(_ reparentTask: ReparentTask, returning item: FileProviderItem, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.finishMoveReceivedInvocations, file: file, line: line)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[reparentTask.taskRecord.correspondingItem], file: file, line: line)
		XCTAssert(item.metadata === reparentTaskManagerMock.associatedItemMetadata[reparentTask.taskRecord.correspondingItem], "Returned an item that isn't built from the finished row", file: file, line: line)
		XCTAssertEqual(reparentTask.taskRecord.targetCloudPath.lastPathComponent, item.metadata.name, file: file, line: line)
		XCTAssertEqual(reparentTask.taskRecord.newParentID, item.metadata.parentID, file: file, line: line)
	}

	private func seed(_ reparentTask: ReparentTask) {
		reparentTaskManagerMock.reparentTasks[reparentTask.taskRecord.correspondingItem] = reparentTask.taskRecord
		reparentTaskManagerMock.associatedItemMetadata[reparentTask.taskRecord.correspondingItem] = reparentTask.itemMetadata
	}

	private func createReparentTask(type: CloudItemType) throws -> ReparentTask {
		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Moved")
		let itemMetadata = ItemMetadata(id: 2, name: "Moved", type: type, size: nil, parentID: targetParentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newParentID: targetParentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		seed(reparentTask)
		return reparentTask
	}

	private func createExecutor(provider: CloudProvider, moveLeftoverLock: MoveLeftoverLockGeneration?) -> ReparentTaskExecutor {
		return ReparentTaskExecutor(domainIdentifier: .test, provider: LostFolderGuard(provider: provider, itemMetadataManager: metadataManagerMock, itemID: 2), reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, moveLeftoverLock: moveLeftoverLock)
	}
}
