//
//  FileProviderAdapterCreateDirectoryTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 07.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import os
import XCTest
@testable import CryptomatorFileProvider

class FileProviderAdapterCreateDirectoryTests: FileProviderAdapterTestCase {
	func testCreateDirectory() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		// A pending creation, because a failed one marks the folder as failed through the instance the mock shares with the returned item, while the assertions below read it.
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())

		let item = try await adapter.createDirectory(withName: "TestFolder", inParentItemIdentifier: .rootContainer)

		let fileProviderItem = try XCTUnwrap(item, "FileProviderItem is nil")
		XCTAssertEqual("TestFolder", fileProviderItem.filename)
		XCTAssert(fileProviderItem.isUploading)
		XCTAssertFalse(fileProviderItem.isUploaded)
		XCTAssertEqual("public.folder", fileProviderItem.typeIdentifier)
		XCTAssert(fileProviderItem.metadata.isPlaceholderItem)
		XCTAssertEqual("TestFolder", fileProviderItem.metadata.name)
		XCTAssertNotNil(fileProviderItem.metadata.id)

		XCTAssertEqual(2, metadataManagerMock.cachedMetadata.count)
		XCTAssertEqual(fileProviderItem.metadata, try metadataManagerMock.cachedMetadata[XCTUnwrap(fileProviderItem.metadata.id)])
	}

	func testCreateDirectoryInPendingDeleteFolderIsRefused() async throws {
		let folderIdentifier = try cacheRootAndFolder(named: "Folder")
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Folder"))
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())

		await XCTAssertThrowsAsyncError(try await adapter.createDirectory(withName: "Child", inParentItemIdentifier: folderIdentifier)) { error in
			guard case FileProviderAdapterError.parentFolderNotFound = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssertEqual(2, metadataManagerMock.cachedMetadata.count)
	}

	func testCloudPathFailureRemovesPlaceholder() async throws {
		metadataManagerMock = UnresolvablePathMetadataManagerMock()
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())

		await XCTAssertThrowsAsyncError(try await adapter.createDirectory(withName: "Folder", inParentItemIdentifier: .rootContainer))

		XCTAssertEqual([rootID], Array(metadataManagerMock.cachedMetadata.keys), "Left the placeholder row behind")
	}

	func testCreateDirectoryWithPendingDeletionNameGetsOwnRow() async throws {
		_ = try cacheRootAndFolder(named: "Notes")
		let deletedMetadata = try XCTUnwrap(metadataManagerMock.cachedMetadata[2])
		_ = try deletionTaskManagerMock.createTask(for: deletedMetadata, cloudPath: CloudPath("/Notes"))
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())

		let item = try await adapter.createDirectory(withName: "Notes", inParentItemIdentifier: .rootContainer)

		let createdID = try XCTUnwrap(item?.metadata.id)
		XCTAssertNotEqual(2, createdID)
		XCTAssertEqual("Notes", metadataManagerMock.cachedMetadata[createdID]?.name)
		XCTAssertEqual(deletedMetadata, metadataManagerMock.cachedMetadata[2])
	}

	private func cacheRootAndFolder(named name: String) throws -> NSFileProviderItemIdentifier {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 2, name: name, type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)
	}

	func testFailedCreationMarksTheCollisionRenameItSavedAsFailed() async throws {
		metadataManagerMock = CopyingMetadataManagerMock()
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let attempts = OSAllocatedUnfairLock(initialState: 0)
		let provider = CloudProviderErrorMock()
		provider.createFolderResponse = { _ in
			let attempt = attempts.withLock { attempts in
				attempts += 1
				return attempts
			}
			throw attempt == 1 ? CloudProviderError.itemAlreadyExists : CloudProviderError.noInternetConnection
		}
		let adapter = createAdapter(provider: provider)

		let createdItem = try await adapter.createDirectory(withName: "Reports", inParentItemIdentifier: .rootContainer)
		let placeholderItem = try XCTUnwrap(createdItem)
		await adapter.awaitWorkflows()

		XCTAssertEqual(2, attempts.withLock { $0 })
		let signalledItem = try XCTUnwrap(fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.last as? FileProviderItem)
		XCTAssertEqual(placeholderItem.itemIdentifier, signalledItem.itemIdentifier)
		XCTAssertEqual("Reports", placeholderItem.filename)
		XCTAssert(signalledItem.filename.hasPrefix("Reports ("), "Signalled the name \(signalledItem.filename) instead of the saved rename")
		XCTAssertEqual(.uploadError, signalledItem.metadata.statusCode)
		XCTAssertNotNil(signalledItem.uploadingError)
		let savedRow = try XCTUnwrap(metadataManagerMock.getCachedMetadata(for: XCTUnwrap(signalledItem.metadata.id)))
		XCTAssertEqual(.uploadError, savedRow.statusCode)
		XCTAssertEqual(signalledItem.filename, savedRow.name)
	}

	func testNameHeldByAnItemWithAPendingDeletionIsNotRequested() async throws {
		_ = try cacheRootAndFolder(named: "Notes")
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Notes"))
		let createdPaths = OSAllocatedUnfairLock(initialState: [String]())
		let provider = CloudProviderErrorMock()
		provider.createFolderResponse = { cloudPath in
			createdPaths.withLock { $0.append(cloudPath.path) }
		}
		let adapter = createAdapter(provider: provider)

		let createdItem = try await adapter.createDirectory(withName: "Notes", inParentItemIdentifier: .rootContainer)
		await adapter.awaitWorkflows()

		let createdMetadata = try XCTUnwrap(metadataManagerMock.getCachedMetadata(for: XCTUnwrap(createdItem?.metadata.id)))
		XCTAssert(createdMetadata.name.hasPrefix("Notes ("))
		XCTAssertEqual(["/\(createdMetadata.name)"], createdPaths.withLock { $0 })
		XCTAssertEqual(.isUploaded, createdMetadata.statusCode)
	}

	func testFolderRenamedDuringItsCollidingCreationEndsUnderTheTypedName() async throws {
		let creation = try await startCollidingCreation()
		_ = try await creation.adapter.renameItem(withIdentifier: creation.folderItem.itemIdentifier, toName: "Notes")
		creation.collisionRelease.fulfill(())
		await creation.adapter.awaitWorkflows()

		let folderMetadata = try XCTUnwrap(metadataManagerMock.getCachedMetadata(for: XCTUnwrap(creation.folderItem.metadata.id)))
		XCTAssertEqual("Notes", folderMetadata.name)
		XCTAssertFalse(folderMetadata.isPlaceholderItem)
		XCTAssertEqual([:], reparentTaskManagerMock.reparentTasks)
		let sentRequests = creation.requests.withLock { $0 }
		XCTAssertEqual(3, sentRequests.count)
		let suffixedPath = try XCTUnwrap(sentRequests.dropFirst().first?.dropFirst("create ".count))
		XCTAssert(suffixedPath.hasPrefix("/untitled folder ("))
		XCTAssertEqual(["create /untitled folder", "create \(suffixedPath)", "move \(suffixedPath) to /Notes"], sentRequests)
	}

	func testFileImportedDuringACollidingCreationLandsInTheNewFolder() async throws {
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { [tmpDirectory] identifier in
			identifier.databaseValue.map { tmpDirectory!.appendingPathComponent("\($0)", isDirectory: true) }
		}
		let importedURL = tmpDirectory.appendingPathComponent("File")
		try Data("Imported".utf8).write(to: importedURL)
		for isRenamed in [false, true] {
			let creation = try await startCollidingCreation()
			if isRenamed {
				_ = try await creation.adapter.renameItem(withIdentifier: creation.folderItem.itemIdentifier, toName: "Notes")
			}
			_ = try await creation.adapter.importDocument(at: importedURL, toParentItemIdentifier: creation.folderItem.itemIdentifier)
			creation.collisionRelease.fulfill(())
			await creation.adapter.awaitWorkflows()

			let folderMetadata = try XCTUnwrap(metadataManagerMock.getCachedMetadata(for: XCTUnwrap(creation.folderItem.metadata.id)))
			XCTAssert(folderMetadata.name.hasPrefix(isRenamed ? "Notes" : "untitled folder ("))
			XCTAssertEqual("upload /\(folderMetadata.name)/File", creation.requests.withLock { $0 }.last)
		}
	}

	private struct CollidingCreation {
		let adapter: FileProviderAdapter
		let folderItem: FileProviderItem
		let requests: OSAllocatedUnfairLock<[String]>
		/// Holds the request until it is fulfilled.
		let collisionRelease: OneShotSignal<Void>
	}

	/// Creates a folder whose name another item has in the cloud.
	private func startCollidingCreation() async throws -> CollidingCreation {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		let requests = OSAllocatedUnfairLock(initialState: [String]())
		let collisionRelease = OneShotSignal<Void>()
		let creationStarted = XCTestExpectation(description: "Creation started")
		let provider = CloudProviderErrorMock()
		provider.createFolderResponse = { cloudPath in
			requests.withLock { $0.append("create \(cloudPath.path)") }
			if cloudPath == CloudPath("/untitled folder") {
				creationStarted.fulfill()
				try await collisionRelease.value
				throw CloudProviderError.itemAlreadyExists
			}
		}
		provider.moveFolderResponse = { source, target in
			requests.withLock { $0.append("move \(source.path) to \(target.path)") }
		}
		provider.uploadFileResponse = { localURL, cloudPath, _ in
			requests.withLock { $0.append("upload \(cloudPath.path)") }
			return try CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: Data(contentsOf: localURL).count)
		}
		let adapter = createAdapter(provider: provider)
		let createdItem = try await adapter.createDirectory(withName: "untitled folder", inParentItemIdentifier: .rootContainer)
		let folderItem = try XCTUnwrap(createdItem)
		await fulfillment(of: [creationStarted], timeout: 120.0)
		return CollidingCreation(adapter: adapter, folderItem: folderItem, requests: requests, collisionRelease: collisionRelease)
	}

	func testCreationSignalsNothingWhileItsFolderIsBeingDeleted() async throws {
		try await deleteFolderWhileItsCreationIsPending(failingTheCreation: false)

		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
	}

	func testFailedCreationSignalsNothingWhileItsFolderIsBeingDeleted() async throws {
		try await deleteFolderWhileItsCreationIsPending(failingTheCreation: true)

		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
	}

	/// Creates the folder Reports in the root, deletes it while its creation is pending, then lets the creation finish.
	private func deleteFolderWhileItsCreationIsPending(failingTheCreation: Bool) async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let (creationMayFinish, letCreationFinish) = AsyncStream<Void>.makeStream()
		let creationStarted = XCTestExpectation(description: "Creation started")
		let provider = CloudProviderErrorMock()
		provider.createFolderResponse = { _ in
			creationStarted.fulfill()
			for await _ in creationMayFinish {
				break
			}
			if failingTheCreation {
				throw CloudProviderError.noInternetConnection
			}
		}
		provider.deleteFolderResponse = { _ in }
		let adapter = createAdapter(provider: provider)

		let createdItem = try await adapter.createDirectory(withName: "Reports", inParentItemIdentifier: .rootContainer)
		let folderItem = try XCTUnwrap(createdItem)
		await fulfillment(of: [creationStarted], timeout: 120.0)
		try await adapter.deleteItem(withIdentifier: folderItem.itemIdentifier)
		XCTAssertNotNil(try deletionTaskManagerMock.deletionTasks[XCTUnwrap(folderItem.metadata.id)], "The deletion must be pending when the creation finishes")
		letCreationFinish.yield()
		await adapter.awaitWorkflows()
	}

	/// Resolves only the root's path, so the lookup fails for a new placeholder after it was written.
	/// @unchecked Sendable: test double, never touched concurrently
	private final class UnresolvablePathMetadataManagerMock: MetadataManagerMock, @unchecked Sendable {
		override func getCloudPath(for id: Int64) throws -> CloudPath {
			guard id == NSFileProviderItemIdentifier.rootContainerDatabaseValue else {
				throw CloudTaskTestError.correctPassthrough
			}
			return try super.getCloudPath(for: id)
		}
	}

	/// Stores and hands out copies, as the database decodes a fresh row for every read, so that a rename saved through one instance doesn't show through another.
	/// @unchecked Sendable: test double, never touched concurrently
	private final class CopyingMetadataManagerMock: MetadataManagerMock, @unchecked Sendable {
		override func cacheListedMetadata(_ itemMetadataList: [ItemMetadata], caseMatching: CaseMatching, mayReturnLostFolders: Bool) throws -> ListingCacheResult {
			let result = try super.cacheListedMetadata(itemMetadataList, caseMatching: caseMatching, mayReturnLostFolders: mayReturnLostFolders)
			for id in itemMetadataList.compactMap(\.id) {
				cachedMetadata[id] = try getCachedMetadata(for: id)
			}
			return result
		}

		override func getCachedMetadata(for identifier: Int64) throws -> ItemMetadata? {
			return try super.getCachedMetadata(for: identifier).map(Self.copy)
		}
	}

	func testCreateDirectoryFailsIfParentDoesNotExist() async {
		let adapter = FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, downloadTaskManager: downloadTaskManagerMock, scheduler: WorkflowSchedulerMock(), maxParallelUploads: 1, maxParallelDownloads: 1, provider: cloudProviderMock, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, localURLProvider: LocalURLProviderMock(), taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil)

		await XCTAssertThrowsAsyncError(try await adapter.createDirectory(withName: "TestFolder", inParentItemIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))) { error in
			guard case FileProviderAdapterError.parentFolderNotFound = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.cachedMetadata.isEmpty, "Unexpected change of cached metadata.")
		XCTAssert(metadataManagerMock.persistedSnapshots.isEmpty, "Unexpected change of cached metadata.")
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected change of cached metadata.")
	}

	// MARK: Create Placeholder

	func testCreatePlaceholderItemForFolder() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let placeholderItem = try adapter.createPlaceholderItemForFolder(withName: "TestFolder", in: .rootContainer)
		XCTAssertEqual("TestFolder", placeholderItem.filename)
		XCTAssert(placeholderItem.isUploading)
		XCTAssertFalse(placeholderItem.isUploaded)
		XCTAssertEqual("public.folder", placeholderItem.typeIdentifier)
		XCTAssert(placeholderItem.metadata.isPlaceholderItem)
		XCTAssertEqual("TestFolder", placeholderItem.metadata.name)
		XCTAssertNotNil(placeholderItem.metadata.id)

		XCTAssertEqual(2, metadataManagerMock.cachedMetadata.count)
		XCTAssertEqual(placeholderItem.metadata, try metadataManagerMock.cachedMetadata[XCTUnwrap(placeholderItem.metadata.id)])
	}

	func testCreatePlaceholderItemForFolderNormalizesNameToNFC() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		// Foundation's normalization would turn the second name into "Ä".
		for (name, nfcName) in [("Anha\u{308}nge", "Anh\u{E4}nge"), ("\u{10041}\u{308}", "\u{10041}\u{308}")] {
			let placeholderItem = try adapter.createPlaceholderItemForFolder(withName: name, in: .rootContainer)

			XCTAssertEqual(Array(nfcName.utf8), Array(placeholderItem.filename.utf8))
		}
	}

	func testCreatePlaceholderItemForFolderFailsIfParentDoesNotExist() throws {
		XCTAssertThrowsError(try adapter.createPlaceholderItemForFolder(withName: "TestFolder", in: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))) { error in
			guard case FileProviderAdapterError.parentFolderNotFound = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssert(self.metadataManagerMock.cachedMetadata.isEmpty, "Unexpected change of cached metadata.")
			XCTAssert(self.metadataManagerMock.persistedSnapshots.isEmpty, "Unexpected change of cached metadata.")
			XCTAssert(self.metadataManagerMock.removedMetadataID.isEmpty, "Unexpected change of cached metadata.")
		}
	}
}
