//
//  FileProviderAdapterEnumerateItemTests.swift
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

class FileProviderAdapterEnumerateItemTests: FileProviderAdapterTestCase {
	override func setUp() async throws {
		try await super.setUp()
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = {
			return $0.map { _ in nil }
		}
	}

	// MARK: Error Handling

	func testEnumerateItemsFailedWithNoInternetConnection() async throws {
		let metadata = ItemMetadata(id: 2, name: "noInternetConnection", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false, favoriteRank: nil, tagData: Data())
		try metadataManagerMock.cacheMetadata(metadata)
		await XCTAssertThrowsAsyncError(try await adapter.enumerateItems(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), withPageToken: nil)) { error in
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, error as NSError)
		}
	}

	func testEnumeratingHiddenFolderThrowsItemNotFound() async throws {
		let metadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(metadata)
		_ = try deletionTaskManagerMock.createTask(for: metadata, cloudPath: CloudPath("/Folder"))

		await XCTAssertThrowsAsyncError(try await adapter.enumerateItems(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), withPageToken: nil)) { error in
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
		}
		XCTAssert(itemEnumerationTaskManagerMock.createdTasks.isEmpty)
	}

	func testListingWhoseLocksCannotBeReadLeavesNoRecord() async throws {
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		metadataManagerMock.getLockScopeThrowableError = CloudTaskTestError.correctPassthrough

		await XCTAssertThrowsAsyncError(try await adapter.enumerateItems(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), withPageToken: nil)) { error in
			XCTAssertEqual(.correctPassthrough, error as? CloudTaskTestError)
		}
		XCTAssertEqual([2], itemEnumerationTaskManagerMock.createdTasks.map(\.taskRecord.correspondingItem))
		XCTAssertEqual([2], itemEnumerationTaskManagerMock.removedTaskRecords.map(\.correspondingItem))
	}

	func testListingWhoseCloudPositionCannotBeReadLeavesNoRecord() async throws {
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		metadataManagerMock.getCloudPositionThrowableError = CloudTaskTestError.correctPassthrough

		await XCTAssertThrowsAsyncError(try await adapter.enumerateItems(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), withPageToken: nil)) { error in
			XCTAssertEqual(.correctPassthrough, error as? CloudTaskTestError)
		}
		XCTAssertEqual([2], itemEnumerationTaskManagerMock.createdTasks.map(\.taskRecord.correspondingItem))
		XCTAssertEqual([2], itemEnumerationTaskManagerMock.removedTaskRecords.map(\.correspondingItem))
	}

	func testFinishedListingLeavesNoRecord() async throws {
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		let provider = CloudProviderErrorMock()
		let itemEnumerationTaskManagerMock = try XCTUnwrap(itemEnumerationTaskManagerMock)
		let recordCountDuringRequest = OSAllocatedUnfairLock(initialState: 0)
		provider.fetchItemListResponse = { _, _ in
			recordCountDuringRequest.withLock { $0 = itemEnumerationTaskManagerMock.createdTasks.count - itemEnumerationTaskManagerMock.removedTaskRecords.count }
			return CloudItemList(items: [], nextPageToken: nil)
		}

		_ = try await createAdapter(provider: provider).enumerateItems(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), withPageToken: nil)

		XCTAssertEqual(1, recordCountDuringRequest.withLock { $0 }, "Nothing would show that the vault is busy")
		XCTAssertEqual([2], itemEnumerationTaskManagerMock.removedTaskRecords.map(\.correspondingItem))
	}

	func testEnumerateItemsOfflineFallbackToCache() async throws {
		let metadata = ItemMetadata(id: 2, name: "noInternetConnection", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false, favoriteRank: nil, tagData: Data(), lastEnumeratedAt: Date())
		try metadataManagerMock.cacheMetadata(metadata)

		let child = ItemMetadata(id: 3, name: "CachedFile", type: .file, size: 14, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(child)

		let permissionProviderMock = PermissionProviderMock()
		permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
		let itemList = try await withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			try await adapter.enumerateItems(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), withPageToken: nil)
		}
		XCTAssertEqual(1, itemList.items.count)
		XCTAssertEqual("CachedFile", itemList.items[0].metadata.name)
		XCTAssertNil(itemList.nextPageToken)
	}

	func testListingForgetsTheItemsItsCleanupRemoved() async throws {
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 2, name: "Gone", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: [], nextPageToken: nil) }
		let adapter = createAdapter(provider: provider)

		_ = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)

		XCTAssertEqual([2], metadataManagerMock.removedMetadataID)
		XCTAssertEqual([[NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)]], fileProviderItemUpdateDelegateMock.forgetItemsWithIdentifiersReceivedInvocations)
	}

	// MARK: Placeholder Being Created

	func testListingThatWaitedForAnUploadListsTheFolderAgainWhenTheUploadEnds() async throws {
		let placeholderID = try cacheRootAndPlaceholder(named: "Report.pdf", type: .file)
		let adapter = createAdapter(provider: listingProvider(listing: "Report.pdf", type: .file))

		let waitingListing = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)

		XCTAssertEqual([placeholderID], waitingListing.items.map(\.metadata.id))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.requestRelistOfCalled)

		// Without a cached file the upload executor returns an error-bearing item rather than throwing.
		adapter.uploadFile(taskRecord: UploadTaskRecord(correspondingItem: placeholderID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date()), itemIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: placeholderID))
		await adapter.awaitWorkflows()

		XCTAssertEqual([[.rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
		let relisting = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)
		XCTAssertEqual(2, Set(relisting.items.map(\.metadata.id)).count, "The failed upload's placeholder and the cloud item it collided with")
	}

	func testRecoveryMarksAnInterruptedFolderCreationAsFailed() async throws {
		let placeholderID = try cacheRootAndPlaceholder(named: "Photos", type: .folder)
		let adapter = createAdapter(provider: listingProvider(listing: "Photos", type: .folder))

		adapter.recoverStuckUploads()
		await adapter.awaitWorkflows()

		try assertPersisted(XCTUnwrap(metadataManagerMock.cachedMetadata[placeholderID]), statusCode: .uploadError)
		assertSignalledFailedCreation(ofItemWithID: placeholderID)
		let listing = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)
		XCTAssertEqual(2, Set(listing.items.map(\.metadata.id)).count, "A folder creation that nothing resumes kept the cloud item of its name out of Files")
	}

	func testRecoveryMarksAnInterruptedFileCreationAsFailed() async throws {
		let placeholderID = try cacheRootAndPlaceholder(named: "Report.pdf", type: .file)
		let adapter = createAdapter(provider: listingProvider(listing: "Report.pdf", type: .file))

		adapter.recoverStuckUploads()
		await adapter.awaitWorkflows()

		try assertPersisted(XCTUnwrap(metadataManagerMock.cachedMetadata[placeholderID]), statusCode: .uploadError)
		let recordedFailures = uploadTaskManagerMock.recordFailureReceivedInvocations
		XCTAssertEqual([placeholderID], recordedFailures.map(\.id))
		XCTAssertEqual([NSFileProviderError(.noSuchItem) as NSError], recordedFailures.map(\.error))
		assertSignalledFailedCreation(ofItemWithID: placeholderID)
		let listing = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)
		XCTAssertEqual(2, Set(listing.items.map(\.metadata.id)).count, "A file creation that nothing resumes kept the cloud item of its name out of Files")
	}

	func testRecoveryLeavesAnInterruptedCreationWhoseDeletionIsPendingAlone() async throws {
		let placeholderID = try cacheRootAndPlaceholder(named: "Report.pdf", type: .file)
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[placeholderID]), cloudPath: CloudPath("/Report.pdf"))

		adapter.recoverStuckUploads()
		await adapter.awaitWorkflows()

		XCTAssertEqual(.isUploading, metadataManagerMock.persistedSnapshots[placeholderID]?.statusCode, "Marked an item whose deletion is pending")
		XCTAssertFalse(uploadTaskManagerMock.recordFailureCalled)
	}

	func testRecoveryLeavesAPlaceholderWithARunningUploadToTheUpload() throws {
		let placeholderID = try cacheRootAndPlaceholder(named: "Report.pdf", type: .file)
		metadataManagerMock.uploadTaskRecords = {
			[UploadTaskRecord(correspondingItem: placeholderID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date())]
		}

		adapter.recoverStuckUploads()

		XCTAssertEqual(.isUploading, metadataManagerMock.cachedMetadata[placeholderID]?.statusCode)
		XCTAssertFalse(uploadTaskManagerMock.recordFailureCalled)
	}

	private func assertSignalledFailedCreation(ofItemWithID id: Int64, file: StaticString = #filePath, line: UInt = #line) {
		let signalledItems = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.compactMap { $0 as? FileProviderItem }.filter { $0.metadata.id == id }
		XCTAssertEqual([.uploadError], signalledItems.map(\.metadata.statusCode), "Files never learned that the creation failed", file: file, line: line)
		XCTAssert(signalledItems.allSatisfy { $0.uploadingError != nil }, file: file, line: line)
	}

	private func cacheRootAndPlaceholder(named name: String, type: CloudItemType) throws -> Int64 {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		let placeholder = ItemMetadata(id: 2, name: name, type: type, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(placeholder)
		return try XCTUnwrap(placeholder.id)
	}

	private func listingProvider(listing name: String, type: CloudItemType) -> CloudProviderErrorMock {
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { cloudPath, _ in
			CloudItemList(items: [CloudItemMetadata(name: name, cloudPath: cloudPath.appendingPathComponent(name), itemType: type, lastModifiedDate: nil, size: nil)])
		}
		return provider
	}

	// MARK: Enumerate Working Set

	func testWorkingSet() async throws {
		let mockMetadata = [
			ItemMetadata(id: 2, name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false, favoriteRank: nil, tagData: Data()),
			ItemMetadata(id: 3, name: "TestFolder", type: .file, size: nil, parentID: 4, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false, favoriteRank: 1, tagData: nil)
		]
		metadataManagerMock.workingSetMetadata = mockMetadata
		let permissionProviderMock = PermissionProviderMock()
		permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
		let itemList = try await withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			try await adapter.enumerateItems(for: .workingSet, withPageToken: nil)
		}
		XCTAssertEqual(mockMetadata, itemList.items.map(\.metadata))
		XCTAssertNil(itemList.nextPageToken)
	}

	func testEmptyWorkingSet() async throws {
		let itemList = try await adapter.enumerateItems(for: .workingSet, withPageToken: nil)
		XCTAssert(itemList.items.isEmpty)
		XCTAssertNil(itemList.nextPageToken)
	}

	func testWorkingSetReturnsEmptyItemListWithPageTokenSet() async throws {
		let itemList = try await adapter.enumerateItems(for: .workingSet, withPageToken: "PageToken")
		XCTAssert(itemList.items.isEmpty)
		XCTAssertNil(itemList.nextPageToken)
	}
}
