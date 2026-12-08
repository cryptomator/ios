//
//  DeletionTaskExecutorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 28.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorFileProvider

class DeletionTaskExecutorTests: CloudTaskExecutorTestCase {
	var taskExecutor: DeletionTaskExecutor!

	override func setUp() async throws {
		try await super.setUp()
		taskExecutor = DeletionTaskExecutor(provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, moveLeftoverLock: nil)
	}

	func testDeleteFile() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let taskRecord = try deletionTaskManagerMock.createTaskRecord(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		let deletionTask = try deletionTaskManagerMock.getTask(for: taskRecord)
		try await taskExecutor.execute(task: deletionTask)
		XCTAssertEqual(1, cloudProviderMock.deletedFiles.count)
		XCTAssertEqual("/TestFile", cloudProviderMock.deletedFiles[0])

		XCTAssertEqual(1, metadataManagerMock.removedMetadataID.count)
		XCTAssertEqual(itemMetadata.id, metadataManagerMock.removedMetadataID[0])
	}

	func testDeleteFolder() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let taskRecord = try deletionTaskManagerMock.createTaskRecord(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		let deletionTask = try deletionTaskManagerMock.getTask(for: taskRecord)
		try await taskExecutor.execute(task: deletionTask)
		XCTAssertEqual(1, cloudProviderMock.deletedFolders.count)
		XCTAssertEqual("/TestFolder", cloudProviderMock.deletedFolders[0])

		XCTAssertEqual(1, metadataManagerMock.removedMetadataID.count)
		XCTAssertEqual(itemMetadata.id, metadataManagerMock.removedMetadataID[0])
	}

	func testDeleteFileFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.deleteFileResponse = { _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let taskRecord = try deletionTaskManagerMock.createTaskRecord(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		let deletionTask = try deletionTaskManagerMock.getTask(for: taskRecord)
		let taskExecutor = DeletionTaskExecutor(provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	func testDeleteFolderFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.deleteFolderResponse = { _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let itemMetadata = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let taskRecord = try deletionTaskManagerMock.createTaskRecord(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		let deletionTask = try deletionTaskManagerMock.getTask(for: taskRecord)
		let taskExecutor = DeletionTaskExecutor(provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	func testItemMovedSinceDeletionIsNotDeleted() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let taskRecord = try deletionTaskManagerMock.createTaskRecord(for: itemMetadata, cloudPath: CloudPath("/TestFile"))
		let deletionTask = try deletionTaskManagerMock.getTask(for: taskRecord)
		itemMetadata.name = "TestFile (1)"

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: deletionTask)) { error in
			guard case FileProviderAdapterError.itemMovedSinceDeletion = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(cloudProviderMock.deletedFiles.isEmpty, "Unexpected deletion in the cloud")
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	func testItemWhoseAncestorMovedIsDeletedAtItsQueuedPath() async throws {
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "Renamed", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let itemMetadata = ItemMetadata(id: 2, name: "TestFile", type: .file, size: nil, parentID: 3, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let taskRecord = try deletionTaskManagerMock.createTaskRecord(for: itemMetadata, cloudPath: CloudPath("/Folder/TestFile"))
		let deletionTask = try deletionTaskManagerMock.getTask(for: taskRecord)

		try await taskExecutor.execute(task: deletionTask)
		XCTAssertEqual(["/Folder/TestFile"], cloudProviderMock.deletedFiles)
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
	}

	func testFolderMissingInCloudCountsAsDeleted() async throws {
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let taskExecutor = DeletionTaskExecutor(provider: provider, itemMetadataManager: metadataManagerMock, moveLeftoverLock: nil)
		try await taskExecutor.execute(task: createFolderDeletionTask())
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
	}

	func testUnlistableFolderIsNotDeletedWithoutLock() async throws {
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
		}
		let taskExecutor = DeletionTaskExecutor(provider: provider, itemMetadataManager: metadataManagerMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: createFolderDeletionTask())) { error in
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	func testFolderIsNotDeletedWhenItsAbsenceCannotBeConfirmed() async throws {
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let taskExecutor = DeletionTaskExecutor(provider: provider, itemMetadataManager: metadataManagerMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: createFolderDeletionTask())) { error in
			XCTAssertEqual(.noInternetConnection, error as? CloudProviderError)
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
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
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
	}

	func testFolderDeleteProceedsOnceCleanupResolves() async throws {
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		try await createExecutor(provider: provider).execute(task: createFolderDeletionTask())
		XCTAssertEqual(["cleanupMoveSource", "deleteFolder /TestFolder"], provider.calls)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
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
		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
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
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
	}

	private func assertFolderDeleteIsRefused(provider: VaultProviderMock, file: StaticString = #filePath, line: UInt = #line) async throws {
		let deletionTask = try createFolderDeletionTask()
		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider).execute(task: deletionTask), file: file, line: line) { error in
			guard case MoveLeftoverLockError.folderDeletionLocked(name: "TestFolder") = error else {
				XCTFail("Threw the wrong error: \(error)", file: file, line: line)
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata", file: file, line: line)
	}

	private func createExecutor(provider: VaultProviderMock) -> DeletionTaskExecutor {
		return DeletionTaskExecutor(provider: provider, itemMetadataManager: metadataManagerMock, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))
	}

	private func createFolderDeletionTask() throws -> DeletionTask {
		let itemMetadata = ItemMetadata(id: 2, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let taskRecord = try deletionTaskManagerMock.createTaskRecord(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		return try deletionTaskManagerMock.getTask(for: taskRecord)
	}
}
