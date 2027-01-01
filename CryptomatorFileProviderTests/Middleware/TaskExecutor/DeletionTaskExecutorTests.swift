//
//  DeletionTaskExecutorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 28.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import os
import XCTest
@testable import CryptomatorFileProvider

class DeletionTaskExecutorTests: CloudTaskExecutorTestCase {
	var taskExecutor: DeletionTaskExecutor!
	private let dependencyFactory = WorkflowDependencyFactory()

	override func setUp() async throws {
		try await super.setUp()
		taskExecutor = createExecutorWithoutMoveLeftoverLock(provider: cloudProviderMock)
	}

	func testDeleteFile() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		try await taskExecutor.execute(task: deletionTask)
		XCTAssertEqual(1, cloudProviderMock.deletedFiles.count)
		XCTAssertEqual("/TestFile", cloudProviderMock.deletedFiles[0])

		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	/// The pending deletion of a folder above it hides the item all the same.
	func testCanceledDeletionDeletesNothing() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/Folder"))
		deletionTaskManagerMock.deletionTasks[2] = nil
		deletionTaskManagerMock.hasPendingDeletionOnItemOrAncestorOfClosure = { _ in true }

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
			XCTAssertEqual(.deletionCanceled, error as? FileProviderAdapterError)
		}

		XCTAssert(cloudProviderMock.deletedFolders.isEmpty)
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty)
	}

	func testDeleteFolder() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		try await taskExecutor.execute(task: deletionTask)
		XCTAssertEqual(1, cloudProviderMock.deletedFolders.count)
		XCTAssertEqual("/TestFolder", cloudProviderMock.deletedFolders[0])

		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testFinishedDeletionReportsTheRemovedRows() async throws {
		let removedItemIDs = OSAllocatedUnfairLock(initialState: [[Int64]]())
		let taskExecutor = DeletionTaskExecutor(provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, deletionTaskManager: deletionTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, uploadTaskManager: uploadTaskManagerMock, moveLeftoverLock: nil, dependency: createDeletionDependency(), onItemsRemoved: { itemIDs in
			removedItemIDs.withLock { $0.append(itemIDs) }
		})
		let folder = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let deletionTask = try createDeletionTask(for: folder, cloudPath: CloudPath("/TestFolder"))

		try await taskExecutor.execute(task: deletionTask)

		XCTAssertEqual([[2, 3]], removedItemIDs.withLock { $0 })
	}

	func testDeleteFileFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.deleteFileResponse = { _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		let taskExecutor = createExecutorWithoutMoveLeftoverLock(provider: errorCloudProviderMock)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, "Unexpected local cleanup")
	}

	func testDeleteFolderFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.deleteFolderResponse = { _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let itemMetadata = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		let taskExecutor = createExecutorWithoutMoveLeftoverLock(provider: errorCloudProviderMock)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, "Unexpected local cleanup")
	}

	func testItemMovedSinceDeletionIsNotDeleted() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/TestFile"))
		itemMetadata.name = "TestFile (1)"

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
			guard case FileProviderAdapterError.itemMovedSinceDeletion = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(cloudProviderMock.deletedFiles.isEmpty, "Unexpected deletion in the cloud")
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, "Unexpected local cleanup")
	}

	/// A pending move that was requested after the deletion waits for it.
	func testItemWhoseAncestorMovedIsDeletedWhereTheCloudHoldsIt() async throws {
		for (isPending, expectedPath) in [(true, "/Folder/TestFile"), (false, "/Renamed/TestFile")] {
			cloudProviderMock.deletedFiles.removeAll()
			let folder = ItemMetadata(id: 3, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
			metadataManagerMock.cachedMetadata[3] = folder
			let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 3, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
			let move = try reparentTaskManagerMock.admitMove(folder, sourceCloudPath: CloudPath("/Folder"), targetCloudPath: CloudPath("/Renamed"), newParentID: folder.parentID, newName: "Renamed")
			let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/Renamed/TestFile"))
			let moveDependency = createDependency(forMoveOfItemWithID: 3)
			if !isPending {
				_ = try reparentTaskManagerMock.finishMove(move.taskRecord)
				moveDependency.notifyDependents()
			}

			try await taskExecutor.execute(task: deletionTask)
			moveDependency.notifyDependents()

			XCTAssertEqual([expectedPath], cloudProviderMock.deletedFiles)
			XCTAssertEqual(2, deletionTaskManagerMock.finishDeletionReceivedInvocations.last?.correspondingItem)
		}
	}

	/// The cloud still holds /Outer/Folder/TestFile, although the rows say that the file left.
	func testDeletionOfAFolderThatAnUnsettledMoveLeftSendsNothing() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for (id, name, parentID) in [(Int64(2), "TestFile", Int64(3)), (3, "Folder", 4), (4, "Outer", rootID), (5, "Target", rootID)] {
			metadataManagerMock.cachedMetadata[id] = ItemMetadata(id: id, name: name, type: id == 2 ? .file : .folder, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		}
		let file = try XCTUnwrap(metadataManagerMock.cachedMetadata[2])
		let move = try reparentTaskManagerMock.admitMove(file, sourceCloudPath: CloudPath("/Outer/Folder/TestFile"), targetCloudPath: CloudPath("/Target/TestFile"), newParentID: 5, newName: "TestFile")
		let provider = VaultProviderMock()
		provider.responses.moveFile = { _, _ in throw CloudProviderError.invalidPath }
		reparentTaskManagerMock.restoreItemThrowableError = CloudTaskTestError.correctPassthrough
		let moveExecutor = ReparentTaskExecutor(domainIdentifier: .test, provider: provider, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, moveLeftoverLock: nil, dependency: createDependency(forMoveOfItemWithID: 2))
		await XCTAssertThrowsAsyncError(try await moveExecutor.execute(task: move))

		for deletedID in [Int64(2), 3, 4] {
			let itemMetadata = try XCTUnwrap(metadataManagerMock.cachedMetadata[deletedID])
			let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: metadataManagerMock.getCloudPath(for: deletedID))

			await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider).execute(task: deletionTask)) { error in
				XCTAssertEqual(.unsettledMove, error as? FileProviderAdapterError)
			}
		}

		XCTAssertEqual(["moveFile /Outer/Folder/TestFile /Target/TestFile"], provider.calls)
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty)
	}

	/// The folder can be at /Renamed already, and another one at /Folder. A move that waits for the deletion to settle the record changes nothing about that.
	func testDeletionBelowALeftoverMoveRecordSendsNothing() async throws {
		let folder = ItemMetadata(id: 3, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let file = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 3, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		_ = try reparentTaskManagerMock.admitMove(folder, sourceCloudPath: CloudPath("/Folder"), targetCloudPath: CloudPath("/Renamed"), newParentID: folder.parentID, newName: "Renamed")
		let provider = VaultProviderMock()
		let taskExecutor = createExecutor(provider: provider)

		for isToBeSettled in [false, true] {
			if isToBeSettled {
				_ = createDependency(forMoveOfItemWithID: 3, changeKind: .moveWithoutOwnRecord)
			}
			for confirmsAbsenceOnly in [false, true] {
				let deletionTask = try confirmsAbsenceOnly ? createConfirmationTask(for: file) : createDeletionTask(for: file, cloudPath: CloudPath("/Renamed/TestFile"))
				await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
					XCTAssertEqual(.unsettledMove, error as? FileProviderAdapterError)
				}
			}
		}

		XCTAssertEqual([], provider.calls)
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty)
	}

	func testDeletionOfAFolderSendsNothingWhileAnEarlierMoveIsToTakeAnItemOutOfIt() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for (id, name, parentID) in [(Int64(2), "TestFile", Int64(3)), (3, "Folder", 4), (4, "Outer", rootID), (5, "Other", rootID)] {
			metadataManagerMock.cachedMetadata[id] = ItemMetadata(id: id, name: name, type: id == 2 ? .file : .folder, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		}
		let provider = VaultProviderMock()
		let taskExecutor = createExecutor(provider: provider, idsOfItemsMovedEarlier: [2])

		for deletedID in [Int64(3), 4] {
			let deletionTask = try createDeletionTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[deletedID]), cloudPath: metadataManagerMock.getCloudPath(for: deletedID))
			await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
				XCTAssertEqual(.unsettledMove, error as? FileProviderAdapterError)
			}
		}
		try await taskExecutor.execute(task: createDeletionTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[5]), cloudPath: CloudPath("/Other")))

		XCTAssertEqual(["deleteFolder /Other"], provider.calls)
	}

	func testFolderMissingInCloudCountsAsDeleted() async throws {
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let taskExecutor = createExecutorWithoutMoveLeftoverLock(provider: provider)
		try await taskExecutor.execute(task: createFolderDeletionTask())
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testUnlistableFolderIsNotDeletedWithoutLock() async throws {
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
		}
		let taskExecutor = createExecutorWithoutMoveLeftoverLock(provider: provider)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: createFolderDeletionTask())) { error in
			XCTAssertEqual(.deletionNotConfirmed, error as? FileProviderAdapterError)
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, "Unexpected local cleanup")
	}

	func testFolderIsNotDeletedWhenItsAbsenceCannotBeConfirmed() async throws {
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let taskExecutor = createExecutorWithoutMoveLeftoverLock(provider: provider)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: createFolderDeletionTask())) { error in
			XCTAssertEqual(.noInternetConnection, error as? CloudProviderError)
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, "Unexpected local cleanup")
	}

	func testFailedLocalCleanupDoesNotFailTheDeletion() async throws {
		deletionTaskManagerMock.finishDeletionThrowableError = CloudTaskTestError.correctPassthrough
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/TestFile"))

		try await taskExecutor.execute(task: deletionTask)

		XCTAssertEqual(["/TestFile"], cloudProviderMock.deletedFiles)
		XCTAssertNotNil(deletionTaskManagerMock.deletionTasks[2], "The record keeps the item hidden until the next adapter confirms the deletion")
	}

	func testPlaceholderIsRemovedOnlyLocally() async throws {
		let provider = CloudProviderErrorMock()
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/TestFile"))

		// The provider mock throws for every call, so any cloud call fails the deletion.
		try await createExecutorWithoutMoveLeftoverLock(provider: provider).execute(task: deletionTask)

		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	/// The vault provider can still resolve the old path to the folder that another device renamed.
	func testLostItemIsRemovedOnlyLocally() async throws {
		for deletedID in [Int64(2), 4] {
			let folder = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isGoneFromTheCloud: true)
			let subfolder = ItemMetadata(id: 3, name: "Subfolder", type: .folder, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isGoneFromTheCloud: true)
			let file = ItemMetadata(id: 4, name: "File", type: .file, size: nil, parentID: 3, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
			for itemMetadata in [folder, subfolder, file] {
				metadataManagerMock.store(itemMetadata)
			}
			let deletedItem = try XCTUnwrap(metadataManagerMock.cachedMetadata[deletedID])
			let deletionTask = try deletionTaskManagerMock.createTask(for: deletedItem, cloudPath: metadataManagerMock.getCloudPath(for: deletedID))

			// The provider mock throws for every call, so any cloud call fails the deletion.
			try await createExecutorWithoutMoveLeftoverLock(provider: CloudProviderErrorMock()).execute(task: deletionTask)

			XCTAssertEqual(deletedID, deletionTaskManagerMock.finishDeletionReceivedInvocations.last?.correspondingItem)
			XCTAssertNil(metadataManagerMock.cachedMetadata[4])
			XCTAssertEqual(deletedID == 4, metadataManagerMock.cachedMetadata[2] != nil)
		}
	}

	func testFileWhoseUploadFailedWithoutCollisionIsDeletedInTheCloud() async throws {
		for errorCode in [NSFileProviderError.serverUnreachable, .insufficientQuota] {
			cloudProviderMock.deletedFiles.removeAll()
			let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
			uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: errorCode.rawValue, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
			let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/TestFile"))

			try await taskExecutor.execute(task: deletionTask)

			XCTAssertEqual(["/TestFile"], cloudProviderMock.deletedFiles, "Skipped the cloud delete after a \(errorCode) upload failure")
		}
	}

	func testDeletionOfRemovedRowMakesNoCloudCall() async throws {
		let provider = CloudProviderErrorMock()
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/TestFile"))
		metadataManagerMock.cachedMetadata[2] = nil
		let deletedFiles = OSAllocatedUnfairLock(initialState: [String]())
		provider.deleteFileResponse = { cloudPath in
			deletedFiles.withLock { $0.append(cloudPath.path) }
		}

		try await createExecutorWithoutMoveLeftoverLock(provider: provider).execute(task: deletionTask)

		XCTAssert(deletedFiles.withLock { $0 }.isEmpty, "Another item can hold the path in the cloud")
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty)
	}

	// MARK: - Confirmation

	func testConfirmationOfMovedItemFetchesNothing() async throws {
		let provider = CloudProviderErrorMock()
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let confirmationTask = try createConfirmationTask(for: itemMetadata)
		itemMetadata.name = "TestFile (1)"

		await XCTAssertThrowsAsyncError(try await createExecutorWithoutMoveLeftoverLock(provider: provider).execute(task: confirmationTask)) { error in
			guard case FileProviderAdapterError.itemMovedSinceDeletion = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty)
	}

	func testConfirmationOfAbsentItemFinishesTheDeletion() async throws {
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let itemMetadata = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		// `deleteFolder` is not mocked, so a deletion attempt would throw.
		try await createExecutorWithoutMoveLeftoverLock(provider: provider).execute(task: createConfirmationTask(for: itemMetadata))

		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testConfirmationOfPresentItemFails() async throws {
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: nil)
		}
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		await XCTAssertThrowsAsyncError(try await createExecutorWithoutMoveLeftoverLock(provider: provider).execute(task: createConfirmationTask(for: itemMetadata))) { error in
			guard case FileProviderAdapterError.deletionNotConfirmed = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty)
	}

	func testConfirmationRethrowsAFailedCheck() async throws {
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		await XCTAssertThrowsAsyncError(try await createExecutorWithoutMoveLeftoverLock(provider: provider).execute(task: createConfirmationTask(for: itemMetadata))) { error in
			XCTAssertEqual(.noInternetConnection, error as? CloudProviderError)
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty)
	}

	// MARK: - Move Leftover Lock

	func testFolderDeleteIsRefusedWhenLockIsUnreadable() async throws {
		moveLeftoverLockManagerMock.failEntries(with: CloudTaskTestError.correctPassthrough)
		let provider = VaultProviderMock()
		try await assertFolderDeleteIsRefused(provider: provider)
		XCTAssert(provider.calls.isEmpty)
	}

	func testFolderDeleteInBoundVaultWithoutEntries() async throws {
		let provider = VaultProviderMock()
		try await createExecutor(provider: provider).execute(task: createFolderDeletionTask())
		XCTAssertEqual(["deleteFolder /TestFolder"], provider.calls)
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testFolderDeleteProceedsOnceCleanupResolves() async throws {
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		try await createExecutor(provider: provider).execute(task: createFolderDeletionTask())
		XCTAssertEqual(["cleanupMoveSource", "deleteFolder /TestFolder"], provider.calls)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testFolderDeleteIsRefusedWhileCleanupStaysUnresolved() async throws {
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		try await assertFolderDeleteIsRefused(provider: provider)
		XCTAssertEqual(["cleanupMoveSource"], provider.calls)
	}

	func testFolderRemovedByCleanupCountsAsDeleted() async throws {
		let provider = VaultProviderMock()
		provider.responses.deleteFolder = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.responses.fetchItemMetadata = { _ in
			throw CloudProviderError.itemNotFound
		}
		try await createExecutor(provider: provider).execute(task: createFolderDeletionTask())
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testUnlistableFolderIsNotDeleted() async throws {
		let provider = VaultProviderMock()
		provider.responses.deleteFolder = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.responses.fetchItemMetadata = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
		}
		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider).execute(task: createFolderDeletionTask())) { error in
			XCTAssertEqual(.deletionNotConfirmed, error as? FileProviderAdapterError)
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, "Unexpected local cleanup")
	}

	private func assertFolderDeleteIsRefused(provider: VaultProviderMock, file: StaticString = #filePath, line: UInt = #line) async throws {
		let deletionTask = try createFolderDeletionTask()
		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider).execute(task: deletionTask), file: file, line: line) { error in
			guard case MoveLeftoverLockError.folderDeletionLocked(name: "TestFolder") = error else {
				XCTFail("Threw the wrong error: \(error)", file: file, line: line)
				return
			}
		}
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, "Unexpected local cleanup", file: file, line: line)
	}

	private func createExecutorWithoutMoveLeftoverLock(provider: CloudProvider) -> DeletionTaskExecutor {
		return DeletionTaskExecutor(provider: provider, itemMetadataManager: metadataManagerMock, deletionTaskManager: deletionTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, uploadTaskManager: uploadTaskManagerMock, moveLeftoverLock: nil, dependency: createDeletionDependency())
	}

	private func createDependency(forMoveOfItemWithID id: Int64, changeKind: ItemChange.Kind = .move) -> WorkflowDependency {
		return dependencyFactory.createDependencies(for: LockScope(itemID: id, itemPlaces: [], folderIDs: []), lockType: .write, changeKind: changeKind)
	}

	/// For item 2 in folder 3.
	private func createDeletionDependency(behindMovesOfItemsWithIDs movedItemIDs: Set<Int64> = []) -> WorkflowDependency {
		for movedItemID in movedItemIDs {
			_ = createDependency(forMoveOfItemWithID: movedItemID)
		}
		return dependencyFactory.createDependencies(for: LockScope(itemID: 2, itemPlaces: [], folderIDs: [3]), lockType: .write, changeKind: .deletion)
	}

	/// Seeds the item's row, because the executor decides from the row as it stands when it runs.
	private func createDeletionTask(for itemMetadata: ItemMetadata, cloudPath: CloudPath) throws -> DeletionTask {
		metadataManagerMock.cachedMetadata[itemMetadata.id!] = itemMetadata
		return try deletionTaskManagerMock.createTask(for: itemMetadata, cloudPath: cloudPath)
	}

	private func createConfirmationTask(for itemMetadata: ItemMetadata) throws -> DeletionTask {
		let deletionTask = try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		return try XCTUnwrap(deletionTaskManagerMock.getConfirmationTask(for: deletionTask.taskRecord))
	}

	private func createExecutor(provider: VaultProviderMock, idsOfItemsMovedEarlier: Set<Int64> = []) -> DeletionTaskExecutor {
		return DeletionTaskExecutor(provider: provider, itemMetadataManager: metadataManagerMock, deletionTaskManager: deletionTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, uploadTaskManager: uploadTaskManagerMock, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider), dependency: createDeletionDependency(behindMovesOfItemsWithIDs: idsOfItemsMovedEarlier))
	}

	private func createFolderDeletionTask() throws -> DeletionTask {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		return try createDeletionTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
	}
}
