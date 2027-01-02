//
//  FileProviderAdapterDeleteItemTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 08.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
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
		// Admission removes nothing, so that a failed deletion brings everything back.
		XCTAssertEqual(fileItemMetadata, metadataManagerMock.cachedMetadata[fileItemID])
		XCTAssertNotNil(cachedFileManagerMock.cachedLocalFileInfo[fileItemID])
		XCTAssert(cachedFileManagerMock.removeCachedFile.isEmpty)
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

		XCTAssert(cachedFileManagerMock.removeCachedFile.isEmpty, "Admission removed the cached file")
		XCTAssertNotNil(cachedFileManagerMock.cachedLocalFileInfo[itemID])
	}

	func testDeleteNowOnFailedUploadIsAccepted() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		try cachedFileManagerMock.cacheLocalFileInfo(for: 2, localURL: tmpDirectory.appendingPathComponent("test.txt"), lastModifiedDate: nil)
		// Like the database, which refuses to remove a cached file while its upload task record exists.
		cachedFileManagerMock.removeCachedFileThrowableError = CachedFileManagerError.fileHasUnsyncedEdits
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())

		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))

		XCTAssertNotNil(deletionTaskManagerMock.deletionTasks[2])
		XCTAssertNotNil(cachedFileManagerMock.cachedLocalFileInfo[2])
	}

	func testDeleteNowOnFailedPlaceholderNeverDeletesInTheCloud() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: NSFileProviderError.filenameCollision.rawValue, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
		let (provider, deletedFiles) = makeRecordingDeleteProvider()
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))
		await adapter.awaitWorkflows()

		XCTAssert(deletedFiles.withLock { $0 }.isEmpty, "Deleted the cloud file of the item that holds the name")
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testDeleteNowOnCollisionFailedNonPlaceholderRowNeverDeletesInTheCloud() async throws {
		// An earlier version could turn an import whose upload failed on a name collision into the folder that holds its name.
		let itemMetadata = ItemMetadata(id: 2, name: "test.txt", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: NSFileProviderError.filenameCollision.rawValue, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
		let (provider, deletedFiles) = makeRecordingDeleteProvider()
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))
		await adapter.awaitWorkflows()

		XCTAssert(deletedFiles.withLock { $0 }.isEmpty, "Deleted the cloud file of the item that holds the name")
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
	}

	func testDeleteOfHiddenItemCountsAsDone() async throws {
		let folderIdentifier = try cacheItem(type: .folder)
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		hideItemsBelowPendingDeletions()
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())
		try await adapter.deleteItem(withIdentifier: folderIdentifier)

		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3))

		XCTAssertNil(deletionTaskManagerMock.deletionTasks[3])
	}

	func testDeleteItemWithNonExistentFile() async throws {
		let itemID: Int64 = 2
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)

		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		XCTAssert(metadataManagerMock.cachedMetadata.isEmpty, "Unexpected change of cached metadata.")
		XCTAssert(metadataManagerMock.persistedSnapshots.isEmpty, "Unexpected change of cached metadata.")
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
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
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

	func testUnresolvedCleanupRefusesLostFolderDeleteButNotTheDeleteOfAFileInIt() async throws {
		try await assertFolderDeleteIsRefused(folderIsLost: true) { provider in
			provider.responses.cleanupMoveSource = { _ in .unresolved }
		}
	}

	func testLostFolderStaysInTheCloudWhenItIsBackBeforeItsDeletionIsAdmitted() async throws {
		let itemIdentifier = try cacheItem(type: .folder)
		metadataManagerMock.cachedMetadata[2]?.isGoneFromTheCloud = true
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		let metadataManager = try XCTUnwrap(metadataManagerMock)
		provider.responses.cleanupMoveSource = { _ in
			metadataManager.cachedMetadata[2]?.isGoneFromTheCloud = false
			return .resolved
		}
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["cleanupMoveSource"], provider.calls)
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
		XCTAssertEqual([[.rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	/// - Parameter folderIsLost: The file is in the folder then, so its deletion doesn't reach the cloud.
	private func assertFolderDeleteIsRefused(folderIsLost: Bool = false, configuring configure: (VaultProviderMock) -> Void, file: StaticString = #filePath, line: UInt = #line) async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isGoneFromTheCloud: folderIsLost)
		let fileMetadata = ItemMetadata(id: 3, name: "test.txt", type: .file, size: nil, parentID: folderIsLost ? 2 : NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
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
		XCTAssertEqual(folderIsLost ? [] : ["deleteFile /test.txt"], Array(provider.calls.dropFirst(callsBeforeFileDelete)), file: file, line: line)
		XCTAssertEqual([3], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem), file: file, line: line)
	}

	func testUnlockedBoundVaultDeletesFolder() async throws {
		let itemIdentifier = try cacheItem(type: .folder)
		let provider = VaultProviderMock()
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		XCTAssertEqual(["deleteFolder /Item"], provider.calls)
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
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

	/// A move can fail before the deletion gets its turn on the main actor.
	func testDeletionIsRefusedFromItsRequestOn() async throws {
		let itemIdentifier = try cacheItem(type: .folder)
		let dependencyFactory = WorkflowDependencyFactory()
		let adapter = createAdapter(provider: CloudProviderErrorMock(), dependencyFactory: dependencyFactory)
		let results = MoveResults()

		await MainActor.run {
			adapter.deleteItem(withIdentifier: itemIdentifier) { error in
				XCTAssertEqual(LocalizedString.getValue("fileProvider.error.deletionRefused.title"), error?.localizedDescription)
				results.handler(nil, error)
			}
			dependencyFactory.waitingDeletions.refuse(ofItemsWithIDs: [2])
		}
		await drainMainQueue()
		await adapter.awaitWorkflows()

		XCTAssertEqual([MoveResults.describe(CocoaError(.fileWriteNoPermission))], results.all)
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
		XCTAssertEqual([[folderIdentifier, childIdentifier], [folderIdentifier, childIdentifier]], fileProviderItemUpdateDelegateMock.forgetItemsWithIdentifiersReceivedInvocations)
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
		XCTAssertNil(metadataManagerMock.cachedMetadata[3])
		assertNoDeletionInFlight(forItemWithID: 2)
	}

	func testFailedAdmissionChangesAndForgetsNothing() async throws {
		let folderIdentifier = try cacheItem(type: .folder)
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		deletionTaskManagerMock.createTaskThrowableError = CloudTaskTestError.correctPassthrough
		let dependencyFactory = WorkflowDependencyFactory()
		let adapter = createAdapter(provider: CloudProviderErrorMock(), dependencyFactory: dependencyFactory)

		await XCTAssertThrowsAsyncError(try await adapter.deleteItem(withIdentifier: folderIdentifier))
		await adapter.awaitWorkflows()

		XCTAssertFalse(fileProviderItemUpdateDelegateMock.forgetItemsWithIdentifiersCalled)
		XCTAssertNotNil(metadataManagerMock.cachedMetadata[3])
		XCTAssertEqual(folderIdentifier, try adapter.item(for: folderIdentifier).itemIdentifier)
		XCTAssertTrue(InFlightDeletions.shared.claim(itemID: 2, in: .test), "The failed admission left its in-flight entry behind")
		InFlightDeletions.shared.release(itemID: 2, in: .test)
		XCTAssert(dependencyFactory.holdsNoLocks, "Whatever comes next for the item would wait forever")
	}

	func testDeletionWhoseLocksCannotBeReadIsRefused() async throws {
		let itemIdentifier = try cacheItem(type: .file)
		metadataManagerMock.getLockScopeThrowableError = CloudTaskTestError.correctPassthrough
		let adapter = createAdapter(provider: CloudProviderErrorMock())

		await XCTAssertThrowsAsyncError(try await adapter.deleteItem(withIdentifier: itemIdentifier)) { error in
			XCTAssertEqual(.correctPassthrough, error as? CloudTaskTestError)
		}

		XCTAssert(deletionTaskManagerMock.deletionTasks.isEmpty)
		XCTAssertEqual(itemIdentifier, try adapter.item(for: itemIdentifier).itemIdentifier)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.forgetItemsWithIdentifiersCalled)
		assertNoDeletionInFlight(forItemWithID: 2)
	}

	func testRefusedFolderDeleteKeepsDescendants() async throws {
		let folderIdentifier = try cacheItem(type: .folder)
		let childMetadata = ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false, favoriteRank: 7, tagData: Data("Tag".utf8))
		try metadataManagerMock.cacheMetadata(childMetadata)
		try cachedFileManagerMock.cacheLocalFileInfo(for: 3, localURL: tmpDirectory.appendingPathComponent("Child"), lastModifiedDate: nil)
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: folderIdentifier)
		await adapter.awaitWorkflows()

		let restoredChild = try XCTUnwrap(metadataManagerMock.cachedMetadata[3])
		XCTAssertEqual(.uploadError, restoredChild.statusCode)
		XCTAssertEqual(7, restoredChild.favoriteRank)
		XCTAssertEqual(Data("Tag".utf8), restoredChild.tagData)
		XCTAssertNotNil(cachedFileManagerMock.cachedLocalFileInfo[3])
		XCTAssert(cachedFileManagerMock.removeCachedFile.isEmpty)
		XCTAssertEqual([[folderIdentifier]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3), try adapter.item(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)).itemIdentifier)
	}

	/// An unlock during the deletion registers an edit below the folder, but leaves its upload to the restore.
	func testRefusedFolderDeleteResumesTheInterruptedUploadsBelow() async throws {
		for restoreFails in [false, true] {
			let folderIdentifier = try cacheItem(type: .folder)
			try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false))
			let localURL = tmpDirectory.appendingPathComponent("Child")
			try Data("Edit".utf8).write(to: localURL)
			let cloudDate = Date(timeIntervalSince1970: 10)
			try cachedFileManagerMock.cacheLocalFileInfo(for: 3, localURL: localURL, lastModifiedDate: cloudDate)
			uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = [UploadTaskRecord(correspondingItem: 3, uploadStartedAt: Date(), attemptID: UUID())]
			uploadTaskManagerMock.getTaskRecordForClosure = { [uploadTaskManagerMock] id in
				if restoreFails, id == 2 {
					throw CloudTaskTestError.correctPassthrough
				}
				return uploadTaskManagerMock?.taskRecords[id]
			}
			let uploads = OSAllocatedUnfairLock(initialState: [String]())
			let provider = CloudProviderErrorMock()
			provider.reportFiles(from: cloudDate)
			provider.deleteFolderResponse = { _ in
				throw CloudProviderError.noInternetConnection
			}
			provider.uploadFileResponse = { _, cloudPath, _ in
				uploads.withLock { $0.append(cloudPath.path) }
				return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 4)
			}
			let adapter = createAdapter(provider: provider)

			try await adapter.deleteItem(withIdentifier: folderIdentifier)
			await adapter.awaitWorkflows()
			// The restore submits the resumed upload, which the first wait can miss.
			await adapter.awaitWorkflows()

			XCTAssertEqual(["/Item/Child"], uploads.withLock { $0 }, "Rebuilding the item failed: \(restoreFails)")
		}
	}

	func testRefusedFolderDeleteFailsTheInterruptedCreationsBelow() async throws {
		let folderIdentifier = try cacheItem(type: .folder)
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "New Folder", type: .folder, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true))
		let provider = CloudProviderErrorMock()
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: folderIdentifier)
		await adapter.awaitWorkflows()
		// The restore submits the marking, which the first wait can miss.
		await drainMainQueue()

		XCTAssertEqual(.uploadError, metadataManagerMock.cachedMetadata[3]?.statusCode, "Files would show Waiting until the next unlock")
		let signalledItem = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.last as? FileProviderItem
		XCTAssertEqual(3, signalledItem?.metadata.id)
		XCTAssertNotNil(signalledItem?.uploadingError)
	}

	/// Earlier versions could turn a file into a folder while an editor still had it open.
	func testItemChangedOnAFolderRowRegistersNothing() async throws {
		_ = try cacheItem(type: .folder)
		let itemDirectory = tmpDirectory.appendingPathComponent("2")
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		let url = itemDirectory.appendingPathComponent("Item")
		try Data("Edited".utf8).write(to: url)
		let adapter = createAdapter(provider: CloudProviderErrorMock())

		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled)
		XCTAssertFalse(uploadTaskManagerMock.recordFailureCalled)
	}

	func testFolderDeleteWaitsForDescendantUpload() async throws {
		let folderIdentifier = try cacheItem(type: .folder)
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false))
		let localURL = tmpDirectory.appendingPathComponent("Child")
		try Data("Content".utf8).write(to: localURL)
		let cloudDate = Date(timeIntervalSince1970: 10)
		try cachedFileManagerMock.cacheLocalFileInfo(for: 3, localURL: localURL, lastModifiedDate: cloudDate)
		let events = OSAllocatedUnfairLock(initialState: [String]())
		let uploadStarted = XCTestExpectation(description: "Upload started")
		let uploadRelease = OneShotSignal<Void>()
		let provider = CloudProviderErrorMock()
		provider.reportFiles(from: cloudDate)
		provider.uploadFileResponse = { _, cloudPath, _ in
			uploadStarted.fulfill()
			try await uploadRelease.value
			events.withLock { $0.append("upload \(cloudPath.path)") }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 7)
		}
		provider.deleteFolderResponse = { cloudPath in
			events.withLock { $0.append("deleteFolder \(cloudPath.path)") }
		}
		let adapter = createAdapter(provider: provider)
		let childIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)

		adapter.uploadFile(taskRecord: UploadTaskRecord(correspondingItem: 3, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date()), itemIdentifier: childIdentifier)
		await fulfillment(of: [uploadStarted], timeout: 120.0)
		try await adapter.deleteItem(withIdentifier: folderIdentifier)
		XCTAssert(events.withLock { $0 }.isEmpty, "The deletion ran before the upload below it finished")
		uploadRelease.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["upload /Item/Child", "deleteFolder /Item"], events.withLock { $0 })
		XCTAssertNil(metadataManagerMock.cachedMetadata[2])
		XCTAssertNil(metadataManagerMock.cachedMetadata[3])
	}

	func testUploadLookupFailureSchedulesNoPut() async throws {
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 2, name: "Item", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false))
		deletionTaskManagerMock.hasPendingDeletionOnItemOrAncestorOfClosure = { _ in
			throw CloudTaskTestError.correctPassthrough
		}
		let uploads = OSAllocatedUnfairLock(initialState: [String]())
		let provider = CloudProviderErrorMock()
		provider.uploadFileResponse = { _, cloudPath, _ in
			uploads.withLock { $0.append(cloudPath.path) }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 0)
		}
		let adapter = createAdapter(provider: provider)

		adapter.uploadFile(taskRecord: UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date()), itemIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))
		await adapter.awaitWorkflows()

		XCTAssert(uploads.withLock { $0 }.isEmpty)
		XCTAssertTrue(uploadTaskManagerMock.recordFailureCalled)
		XCTAssertEqual(.uploadError, metadataManagerMock.cachedMetadata[2]?.statusCode)
	}

	func testItemChangedOnHiddenFileRecordsFailedUpload() async throws {
		let itemIdentifier = try cacheItem(type: .file)
		let itemDirectory = tmpDirectory.appendingPathComponent("2")
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		let url = itemDirectory.appendingPathComponent("Item")
		try Data("Edited".utf8).write(to: url)
		let deleteStarted = XCTestExpectation(description: "Delete started")
		let deleteRelease = OneShotSignal<Void>()
		let uploads = OSAllocatedUnfairLock(initialState: [String]())
		let provider = CloudProviderErrorMock()
		provider.deleteFileResponse = { _ in
			deleteStarted.fulfill()
			try await deleteRelease.value
			throw CloudProviderError.noInternetConnection
		}
		provider.uploadFileResponse = { _, cloudPath, _ in
			uploads.withLock { $0.append(cloudPath.path) }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 6)
		}
		let adapter = createAdapter(provider: provider)
		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await fulfillment(of: [deleteStarted], timeout: 120.0)

		adapter.itemChanged(at: url)
		await drainMainQueue()
		XCTAssertTrue(uploadTaskManagerMock.registerUploadCalled, "The edit was not registered")
		XCTAssertTrue(uploadTaskManagerMock.recordFailureCalled, "The upload was not recorded as failed")
		deleteRelease.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssert(uploads.withLock { $0 }.isEmpty)
		XCTAssertEqual([itemIdentifier], fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map(\.itemIdentifier))
		XCTAssertEqual(.uploadError, try XCTUnwrap(fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.last as? FileProviderItem).metadata.statusCode)
	}

	// MARK: - Hidden Items

	func testHiddenItemRefusesLookupsAndChanges() async throws {
		_ = try cacheItem(type: .folder)
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "Subfolder", type: .folder, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 4, name: "Grandchild", type: .file, size: nil, parentID: 3, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		hideItemsBelowPendingDeletions()
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())
		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))
		let grandchildIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 4)

		XCTAssertThrowsError(try adapter.item(for: grandchildIdentifier)) { assertNoSuchItem($0) }
		adapter.setTagData(Data("Tag".utf8), forItemIdentifier: grandchildIdentifier) { item, error in
			XCTAssertNil(item)
			self.assertNoSuchItem(error)
		}
		adapter.setFavoriteRank(1, forItemIdentifier: grandchildIdentifier) { item, error in
			XCTAssertNil(item)
			self.assertNoSuchItem(error)
		}
		XCTAssertNil(metadataManagerMock.cachedMetadata[4]?.tagData)
		XCTAssertNil(metadataManagerMock.cachedMetadata[4]?.favoriteRank)
		await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: grandchildIdentifier, toName: "Renamed")) { assertNoSuchItem($0) }
		XCTAssertEqual("Grandchild", metadataManagerMock.cachedMetadata[4]?.name)
		XCTAssert(reparentTaskManagerMock.reparentTasks.isEmpty)
		let itemDirectory = tmpDirectory.appendingPathComponent("4")
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: itemDirectory.appendingPathComponent("Grandchild"))) { assertNoSuchItem($0) }
	}

	func testEvictionSignalOfHiddenOrRemovedItemIsDropped() async throws {
		let itemIdentifier = try cacheItem(type: .file)
		let adapter = createAdapter(provider: CloudProviderErrorMock())

		adapter.signalUpdate(forItemWithIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		XCTAssertEqual([itemIdentifier], fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map(\.itemIdentifier))

		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Item"))
		adapter.signalUpdate(forItemWithIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		deletionTaskManagerMock.deletionTasks[2] = nil
		metadataManagerMock.cachedMetadata[2] = nil
		adapter.signalUpdate(forItemWithIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()

		XCTAssertEqual(1, fileProviderItemUpdateDelegateMock.signalUpdateForCallsCount)
	}

	func testDownloadFinishingBehindDeleteDoesNotSignal() async throws {
		let itemIdentifier = try cacheItem(type: .file)
		let itemDirectory = tmpDirectory.appendingPathComponent("2")
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		let url = itemDirectory.appendingPathComponent("Item")
		let downloadStarted = XCTestExpectation(description: "Download started")
		let downloadRelease = OneShotSignal<Void>()
		let provider = CloudProviderErrorMock()
		provider.downloadFileResponse = { cloudPath, localURL in
			downloadStarted.fulfill()
			try await downloadRelease.value
			try Data("Content".utf8).write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 7)
		}
		provider.deleteFileResponse = { _ in }
		let adapter = createAdapter(provider: provider)

		adapter.startProvidingItem(at: url, kind: .byIdentifier) { _ in }
		await fulfillment(of: [downloadStarted], timeout: 120.0)
		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		downloadRelease.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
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
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
	}

	/// Another device can have replaced the folder of the file.
	func testFileThatTheCloudHoldsAlthoughItsDeletionDidNotFindItIsRestored() async throws {
		try await assertFileNotFoundByItsDeletionIsRestored { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: nil)
		}
	}

	func testFileWhoseAbsenceCannotBeConfirmedIsRestored() async throws {
		try await assertFileNotFoundByItsDeletionIsRestored { _ in
			throw CloudProviderError.noInternetConnection
		}
	}

	private func assertFileNotFoundByItsDeletionIsRestored(fetchItemMetadata: @escaping @Sendable (CloudPath) async throws -> CloudItemMetadata, file: StaticString = #filePath, line: UInt = #line) async throws {
		let itemIdentifier = try cacheItem(type: .file)
		let provider = CloudProviderErrorMock()
		provider.deleteFileResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		provider.fetchItemMetadataResponse = fetchItemMetadata
		let adapter = createAdapter(provider: provider)

		try await adapter.deleteItem(withIdentifier: itemIdentifier)
		await adapter.awaitWorkflows()
		try assertRestored(itemIdentifier, by: adapter, file: file, line: line)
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

	func testDeleteOfItemWhoseDeletionIsInFlightIsRefused() throws {
		let itemIdentifier = try cacheItem(type: .file)
		XCTAssert(InFlightDeletions.shared.claim(itemID: 2, in: .test))
		defer {
			InFlightDeletions.shared.release(itemID: 2, in: .test)
		}
		let adapter = createAdapter(provider: CloudProviderErrorMock())

		XCTAssertThrowsError(try adapter.deleteItemLocally(withIdentifier: itemIdentifier, wasLostWhenRequested: false)) { error in
			guard case FileProviderAdapterError.deletionInProgress = error else {
				return XCTFail("Unexpected error: \(error)")
			}
		}
		let expectation = XCTestExpectation()
		adapter.deleteItem(withIdentifier: itemIdentifier) { error in
			XCTAssertNotNil(error, "Reported a refused deletion as done, so Files drops an item that still exists")
			expectation.fulfill()
		}
		wait(for: [expectation], timeout: 120.0)
		XCTAssert(deletionTaskManagerMock.deletionTasks.isEmpty, "Admitted a second deletion")
		XCTAssertFalse(InFlightDeletions.shared.claim(itemID: 2, in: .test), "The refusal released the other deletion's claim")
	}

	// MARK: - Interrupted Deletions

	func testConfirmationOfAbsentItemReleasesItsClaim() async throws {
		let itemIdentifier = try cacheItem(type: .file)
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Item"))
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { _ in
			throw CloudProviderError.itemNotFound
		}
		let adapter = createAdapter(provider: provider)

		adapter.confirmInterruptedDeletions()
		await adapter.awaitWorkflows()

		XCTAssertEqual([2], deletionTaskManagerMock.finishDeletionReceivedInvocations.map(\.correspondingItem))
		XCTAssertThrowsError(try adapter.item(for: itemIdentifier))
		assertNoDeletionInFlight(forItemWithID: 2)
	}

	func testConfirmationOfRecordRemovedAfterTheSnapshotDoesNothing() async throws {
		_ = try cacheItem(type: .file)
		let taskRecord = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Item")).taskRecord
		let fetches = OSAllocatedUnfairLock(initialState: 0)
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { cloudPath in
			fetches.withLock { $0 += 1 }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: nil)
		}
		// Lets a wrongful restore reach the assertions, because it looks up the item's upload.
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = { ids in ids.map { _ in nil } }
		let adapter = createAdapter(provider: provider)

		adapter.confirmInterruptedDeletions()
		// An older adapter's workflow restores the item between the snapshot and the start of its confirmation.
		try deletionTaskManagerMock.removeTaskRecord(taskRecord)
		await adapter.awaitWorkflows()

		XCTAssertEqual(0, fetches.withLock { $0 })
		XCTAssertEqual([taskRecord], deletionTaskManagerMock.removedTaskRecords, "Restored the item a second time")
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.requestRelistOfCalled)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
		assertNoDeletionInFlight(forItemWithID: 2)
	}

	/// Recovery runs before the confirmations, so a creation outside the restored folder that is still unfinished was started after it and has its own workflow.
	func testRestoreLeavesTheCreationsOutsideTheItemAlone() async throws {
		_ = try cacheItem(type: .folder)
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Item"))
		let insidePlaceholder = ItemMetadata(id: 3, name: "Inside", type: .folder, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		let outsidePlaceholder = ItemMetadata(id: 4, name: "Outside", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata([insidePlaceholder, outsidePlaceholder])
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
		}
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = { ids in ids.map { _ in nil } }
		let adapter = createAdapter(provider: provider)

		adapter.confirmInterruptedDeletions()
		await adapter.awaitWorkflows()
		// The restore submits the folder's marking, which the first wait can miss.
		await adapter.awaitWorkflows()

		XCTAssertEqual([2], deletionTaskManagerMock.removedTaskRecords.map(\.correspondingItem))
		XCTAssertEqual(.uploadError, metadataManagerMock.persistedSnapshots[3]?.statusCode)
		XCTAssertEqual(.isUploading, metadataManagerMock.persistedSnapshots[4]?.statusCode, "Failed a creation outside the restored item")
		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled)
	}

	/// Mirrors `DeletionTaskDBManager.hasPendingDeletion(onItemOrAncestorOf:)`, so that a record hides every item below it.
	private func hideItemsBelowPendingDeletions() {
		let metadataManagerMock = metadataManagerMock!
		let deletionTaskManagerMock = deletionTaskManagerMock!
		deletionTaskManagerMock.hasPendingDeletionOnItemOrAncestorOfClosure = { [unowned metadataManagerMock, unowned deletionTaskManagerMock] id in
			var currentID = id
			while let metadata = metadataManagerMock.cachedMetadata[currentID] {
				if deletionTaskManagerMock.deletionTasks[currentID] != nil {
					return true
				}
				guard metadata.parentID != currentID else {
					return false
				}
				currentID = metadata.parentID
			}
			return false
		}
	}

	private func makeRecordingDeleteProvider() -> (CloudProviderErrorMock, OSAllocatedUnfairLock<[String]>) {
		let deletedFiles = OSAllocatedUnfairLock(initialState: [String]())
		let provider = CloudProviderErrorMock()
		provider.deleteFileResponse = { cloudPath in
			deletedFiles.withLock { $0.append(cloudPath.path) }
		}
		provider.deleteFolderResponse = { cloudPath in
			deletedFiles.withLock { $0.append(cloudPath.path) }
		}
		return (provider, deletedFiles)
	}

	private func assertNoDeletionInFlight(forItemWithID itemID: Int64, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssert(InFlightDeletions.shared.claim(itemID: itemID, in: .test), "Left the deletion's in-flight entry behind", file: file, line: line)
		InFlightDeletions.shared.release(itemID: itemID, in: .test)
	}

	private func assertNoSuchItem(_ error: Error?, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(NSFileProviderErrorDomain, (error as NSError?)?.domain, file: file, line: line)
		XCTAssertEqual(NSFileProviderError.noSuchItem.rawValue, (error as NSError?)?.code, file: file, line: line)
	}

	private func cacheItem(type: CloudItemType) throws -> NSFileProviderItemIdentifier {
		let itemMetadata = ItemMetadata(id: 2, name: "Item", type: type, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)
	}

	private func assertRestored(_ itemIdentifier: NSFileProviderItemIdentifier, by adapter: FileProviderAdapter, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertNil(deletionTaskManagerMock.deletionTasks[2], file: file, line: line)
		XCTAssertEqual([2], deletionTaskManagerMock.removedTaskRecords.map { $0.correspondingItem }, file: file, line: line)
		XCTAssert(deletionTaskManagerMock.finishDeletionReceivedInvocations.isEmpty, file: file, line: line)
		XCTAssertEqual([itemIdentifier], fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map { $0.itemIdentifier }, file: file, line: line)
		XCTAssertEqual(itemIdentifier, try adapter.item(for: itemIdentifier).itemIdentifier, file: file, line: line)
	}
}
