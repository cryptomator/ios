//
//  ItemEnumerationTaskTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 26.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class ItemEnumerationTaskTests: CloudTaskExecutorTestCase {
	override func setUp() async throws {
		try await super.setUp()
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = {
			return $0.map { _ in nil }
		}
	}

	// MARK: File

	func testFileEnumeration() async throws {
		let path = CloudPath("/File 1")
		let fileMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(fileMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(fileMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: fileMetadata, cloudPath: CloudPath("/").appendingPathComponent(fileMetadata.name))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(1, itemList.items.count)
		XCTAssertNil(itemList.nextPageToken)
		guard let fetchedItemMetadata = try metadataManagerMock.getCachedMetadata(for: 2) else {
			XCTFail("No Metadata in DB")
			return
		}
		XCTAssertEqual("File 1", fetchedItemMetadata.name)
		XCTAssertEqual(CloudItemType.file, fetchedItemMetadata.type)
		XCTAssertEqual(14, fetchedItemMetadata.size)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, fetchedItemMetadata.parentID)
		XCTAssertNotNil(fetchedItemMetadata.lastModifiedDate)
		XCTAssertEqual(ItemStatus.isUploaded, fetchedItemMetadata.statusCode)
		XCTAssertEqual("File 1", fetchedItemMetadata.name)
		XCTAssertFalse(fetchedItemMetadata.isPlaceholderItem)
		XCTAssertFalse(fetchedItemMetadata.isMaybeOutdated)

		let item = itemList.items[0]
		XCTAssertEqual(fetchedItemMetadata, item.metadata)
		XCTAssertNil(item.error)
		XCTAssertFalse(item.newestVersionLocallyCached)
		XCTAssertNil(item.localURL)
		XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
	}

	func testFileEnumerationPreservesUploadError() async throws {
		let path = CloudPath("/File 1")
		let id: Int64 = 2
		let fileMetadata = ItemMetadata(id: id, name: "File 1", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(fileMetadata)

		uploadTaskManagerMock.getTaskRecordForClosure = {
			guard fileMetadata.id == $0 else {
				return nil
			}
			return UploadTaskRecord(correspondingItem: fileMetadata.id!, lastFailedUploadDate: Date(), uploadErrorCode: NSFileProviderError(.insufficientQuota).errorCode, uploadErrorDomain: NSFileProviderError.errorDomain, uploadStartedAt: nil)
		}

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(fileMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: fileMetadata, cloudPath: CloudPath("/").appendingPathComponent(fileMetadata.name))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(1, itemList.items.count)
		XCTAssertNil(itemList.nextPageToken)
		guard let fetchedItemMetadata = try metadataManagerMock.getCachedMetadata(for: id) else {
			XCTFail("No Metadata in DB")
			return
		}
		XCTAssertEqual(ItemStatus.uploadError, fetchedItemMetadata.statusCode)

		guard let uploadTask = try uploadTaskManagerMock.getTaskRecord(for: id) else {
			XCTFail("No UploadTask found for id")
			return
		}
		XCTAssertEqual(-1003, uploadTask.uploadErrorCode)
		XCTAssertEqual(NSFileProviderErrorDomain, uploadTask.uploadErrorDomain)
		XCTAssertNotNil(uploadTask.lastFailedUploadDate)

		let item = itemList.items[0]
		XCTAssertEqual(NSFileProviderError(.insufficientQuota)._nsError, item.uploadingError as NSError?)
		XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
	}

	func testFileEnumerationPreservesLocalCachedFileInfo() async throws {
		let path = CloudPath("/File 1")
		let id: Int64 = 2
		let fileMetadata = ItemMetadata(id: id, name: "File 1", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(fileMetadata)

		let localURL = URL(fileURLWithPath: "/LocalFile 1")
		let lastModifiedDate = Date(timeIntervalSince1970: 0)
		try cachedFileManagerMock.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(fileMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: fileMetadata, cloudPath: CloudPath("/").appendingPathComponent(fileMetadata.name))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(1, itemList.items.count)
		XCTAssertNil(itemList.nextPageToken)
		guard let fetchedLocalFileInfo = try cachedFileManagerMock.getLocalCachedFileInfo(for: id) else {
			XCTFail("No LocalCachedFileInfo in DB")
			return
		}
		XCTAssertEqual(lastModifiedDate, fetchedLocalFileInfo.lastModifiedDate)
		XCTAssertEqual(localURL, fetchedLocalFileInfo.localURL)

		guard let fetchedItemMetadata = try metadataManagerMock.getCachedMetadata(for: id) else {
			XCTFail("No Metadata in DB")
			return
		}
		XCTAssertEqual("File 1", fetchedItemMetadata.name)
		XCTAssertEqual(CloudItemType.file, fetchedItemMetadata.type)
		XCTAssertEqual(14, fetchedItemMetadata.size)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, fetchedItemMetadata.parentID)
		XCTAssertNotNil(fetchedItemMetadata.lastModifiedDate)
		XCTAssertEqual(ItemStatus.isUploaded, fetchedItemMetadata.statusCode)
		XCTAssertEqual("File 1", fetchedItemMetadata.name)
		XCTAssertFalse(fetchedItemMetadata.isPlaceholderItem)
		XCTAssertFalse(fetchedItemMetadata.isMaybeOutdated)

		let item = itemList.items[0]
		XCTAssertEqual(fetchedItemMetadata, item.metadata)
		XCTAssert(item.newestVersionLocallyCached)
		XCTAssertEqual(localURL, item.localURL)
		XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
	}

	func testFileEnumerationFailWithSameErrorAsProvider() async throws {
		let cloudPath = CloudPath("/Test")
		let id: Int64 = 2
		let itemMetadata = ItemMetadata(id: id, name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemMetadataResponse = { _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: enumerationTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
			XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
			XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
			XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
		}
	}

	// MARK: Folder

	func testFolderEnumeration() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let expectedItemMetadataInsideRootFolder = [ItemMetadata(id: 2, name: "Directory 1", type: .folder, size: 0, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false),
		                                            ItemMetadata(id: 3, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false),
		                                            ItemMetadata(id: 4, name: "File 2", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false),
		                                            ItemMetadata(id: 5, name: "File 3", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false),
		                                            ItemMetadata(id: 6, name: "File 4", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)]

		let expectedItemMetadataInsideSubFolder = [ItemMetadata(id: 7, name: "Directory 2", type: .folder, size: 0, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false),
		                                           ItemMetadata(id: 8, name: "File 5", type: .file, size: 14, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)]

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		let permissionProviderMock = PermissionProviderMock()
		try await withDependencies({
			$0.permissionProvider = permissionProviderMock
		}, operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
			let expectedRootFolderFileProviderItems = expectedItemMetadataInsideRootFolder.map { FileProviderItem(metadata: $0, domainIdentifier: .test) }
			let expectedSubFolderFileProviderItems = expectedItemMetadataInsideSubFolder.map { FileProviderItem(metadata: $0, domainIdentifier: .test) }

			let rootFolderItemList = try await taskExecutor.execute(task: enumerationTask)
			XCTAssertEqual(5, rootFolderItemList.items.count)
			XCTAssertEqual(expectedRootFolderFileProviderItems, rootFolderItemList.items)
			XCTAssertEqual(expectedRootFolderFileProviderItems.map(\.metadata.name), rootFolderItemList.items.map(\.metadata.name))
			XCTAssertEqual(6, self.metadataManagerMock.cachedMetadata.count)

			// Check cached metadata equals expected metadata, except the last modified date
			let expectedItemMetadata = [rootItemMetadata] + expectedItemMetadataInsideRootFolder
			XCTAssert(expectedItemMetadata.allSatisfy { expectedMetadata in
				self.metadataManagerMock.cachedMetadata.contains(where: { key, value in
					key == expectedMetadata.id && value.name == expectedMetadata.name && value.type == expectedMetadata.type && value.size == expectedMetadata.size && value.parentID == expectedMetadata.parentID && value.statusCode == expectedMetadata.statusCode && value.parentID == expectedMetadata.parentID && value.isPlaceholderItem == expectedMetadata.isPlaceholderItem
				})
			})
			XCTAssertEqual(1, self.itemEnumerationTaskManagerMock.removedTaskRecords.count)
			XCTAssert(self.itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))

			let subfolderMetadata = rootFolderItemList.items[0].metadata
			let subfolderEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(subfolderMetadata.id), pageToken: nil)
			let subfolderEnumerationTask = ItemEnumerationTask(taskRecord: subfolderEnumerationTaskRecord, itemMetadata: subfolderMetadata, cloudPath: CloudPath("/").appendingPathComponent(subfolderMetadata.name))
			let subfolderItemList = try await taskExecutor.execute(task: subfolderEnumerationTask)

			XCTAssertEqual(2, self.itemEnumerationTaskManagerMock.removedTaskRecords.count)
			XCTAssert(self.itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == subfolderEnumerationTaskRecord }))
			XCTAssertEqual(2, subfolderItemList.items.count)
			XCTAssertEqual(expectedSubFolderFileProviderItems, subfolderItemList.items)
			XCTAssertEqual(expectedSubFolderFileProviderItems.map(\.metadata.name), subfolderItemList.items.map(\.metadata.name))
			XCTAssertEqual(8, self.metadataManagerMock.cachedMetadata.count)

			// Check cached metadata equals expected metadata, except the last modified date
			XCTAssert(expectedItemMetadataInsideSubFolder.allSatisfy { expectedMetadata in
				self.metadataManagerMock.cachedMetadata.contains(where: { key, value in
					key == expectedMetadata.id && value.name == expectedMetadata.name && value.type == expectedMetadata.type && value.size == expectedMetadata.size && value.parentID == expectedMetadata.parentID && value.statusCode == expectedMetadata.statusCode && value.parentID == expectedMetadata.parentID && value.isPlaceholderItem == expectedMetadata.isPlaceholderItem
				})
			})
		})
	}

	func testFolderEnumerationSameFolderTwice() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let permissionProviderMock = PermissionProviderMock()
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		try await withDependencies({
			$0.permissionProvider = permissionProviderMock
		}, operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
			let expectedRootFolderFileProviderItems = [FileProviderItem(metadata: ItemMetadata(id: 2, name: "Directory 1", type: .folder, size: 0, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                           FileProviderItem(metadata: ItemMetadata(id: 3, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                           FileProviderItem(metadata: ItemMetadata(id: 4, name: "File 2", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                           FileProviderItem(metadata: ItemMetadata(id: 5, name: "File 3", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                           FileProviderItem(metadata: ItemMetadata(id: 6, name: "File 4", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test)]
			let expectedChangedRootFolderFileProviderItems = [FileProviderItem(metadata: ItemMetadata(id: 2, name: "Directory 1", type: .folder, size: 0, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                                  FileProviderItem(metadata: ItemMetadata(id: 4, name: "File 2", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                                  FileProviderItem(metadata: ItemMetadata(id: 5, name: "File 3", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                                  FileProviderItem(metadata: ItemMetadata(id: 6, name: "File 4", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
			                                                  FileProviderItem(metadata: ItemMetadata(id: 7, name: "NewFileFromCloud", type: .file, size: 24, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test)]

			let firstEnumerationItemList = try await taskExecutor.execute(task: enumerationTask)
			XCTAssertEqual(5, firstEnumerationItemList.items.count)
			XCTAssertEqual(expectedRootFolderFileProviderItems, firstEnumerationItemList.items)
			XCTAssertEqual(expectedRootFolderFileProviderItems.map(\.metadata.name), firstEnumerationItemList.items.map(\.metadata.name))
			XCTAssertEqual(1, self.itemEnumerationTaskManagerMock.removedTaskRecords.count)
			XCTAssert(self.itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))

			self.cloudProviderMock.files["/File 1"] = nil
			self.cloudProviderMock.files["/NewFileFromCloud"] = Data("NewFileFromCloud content".utf8)
			let secondEnumerationTaskRecord = ItemEnumerationTaskRecord(correspondingItem: rootItemMetadata.id!, pageToken: nil)
			let secondEnumerationTask = ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))
			let secondEnumerationItemList = try await taskExecutor.execute(task: secondEnumerationTask)

			XCTAssertEqual(2, self.itemEnumerationTaskManagerMock.removedTaskRecords.count)
			XCTAssert(self.itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == secondEnumerationTaskRecord }))
			XCTAssertEqual(5, secondEnumerationItemList.items.count)
			XCTAssertEqual(expectedChangedRootFolderFileProviderItems, secondEnumerationItemList.items)
			XCTAssertEqual(expectedChangedRootFolderFileProviderItems.map(\.metadata.name), secondEnumerationItemList.items.map(\.metadata.name))
		})
	}

	func testFolderEnumerationPreservesUploadError() async throws {
		let id: Int64 = 3
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let lastFailedUploadDate = Date()
		_ = try await taskExecutor.execute(task: enumerationTask)
		metadataManagerMock.cachedMetadata[id]?.statusCode = .uploadError
		let uploadTask = UploadTaskRecord(correspondingItem: id, lastFailedUploadDate: lastFailedUploadDate, uploadErrorCode: NSFileProviderError(.insufficientQuota).errorCode, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = {
			return $0.map {
				if $0 == id {
					return uploadTask
				} else {
					return nil
				}
			}
		}
		let secondEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let secondEnumerationTask = ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))
		let fileProviderItemList = try await taskExecutor.execute(task: secondEnumerationTask)
		XCTAssertEqual(2, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssertEqual(5, fileProviderItemList.items.count)
		let errorItem = fileProviderItemList.items[1]
		guard let fetchedItemMetadata = try metadataManagerMock.getCachedMetadata(for: id) else {
			XCTFail("No Metadata in DB")
			return
		}
		XCTAssertEqual(ItemStatus.uploadError, fetchedItemMetadata.statusCode)
		XCTAssertFalse(uploadTaskManagerMock.removeTaskRecordForCalled)
		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled)

		XCTAssertNotNil(errorItem.uploadingError)
		XCTAssertEqual(NSFileProviderError(.insufficientQuota)._nsError, errorItem.uploadingError as NSError?)
	}

	func testCleanUpKeepsOutdatedItemWithPendingDeletion() throws {
		let pendingDeletionMetadata = ItemMetadata(id: 2, name: "Pending Deletion", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let outdatedMetadata = ItemMetadata(id: 3, name: "Outdated", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([pendingDeletionMetadata, outdatedMetadata])
		try metadataManagerMock.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		_ = try deletionTaskManagerMock.createTask(for: pendingDeletionMetadata, cloudPath: CloudPath("/Pending Deletion"))
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		try taskExecutor.cleanUpNoLongerInTheCloudExistingItems(insideParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssertEqual([3], metadataManagerMock.removedMetadataID)
		XCTAssertNotNil(metadataManagerMock.cachedMetadata[2])
	}

	/// Runs on a real database, because only its `parentID` cascade would take the deletion record away.
	func testCleanUpKeepsOutdatedFolderHoldingAPendingDeletion() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let reparentTaskManager = try ReparentTaskDBManager(database: database)
		let deletionTaskManager = createDeletionTaskManager(database: database)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let outdatedFile = ItemMetadata(name: "Outdated", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([folder, outdatedFile])
		let subfolder = try ItemMetadata(name: "Subfolder", type: .folder, size: nil, parentID: XCTUnwrap(folder.id), lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(subfolder)
		let deletedFile = try ItemMetadata(name: "Deleted", type: .file, size: nil, parentID: XCTUnwrap(subfolder.id), lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(deletedFile)
		_ = try deletionTaskManager.createTask(for: deletedFile, cloudPath: CloudPath("/Folder/Subfolder/Deleted"))
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		try taskExecutor.cleanUpNoLongerInTheCloudExistingItems(insideParentID: rootID)

		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: XCTUnwrap(outdatedFile.id)))
		XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: XCTUnwrap(folder.id)))
		XCTAssertEqual(try [XCTUnwrap(deletedFile.id)], try deletionTaskManager.getAllTaskRecords().map(\.correspondingItem))
	}

	// MARK: Deletion Admitted During the Fetch

	func testFileFetchOfItemDeletedMeanwhileCachesNothing() async throws {
		let fileMetadata = ItemMetadata(id: 2, name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(fileMetadata)
		let provider = CloudProviderErrorMock()
		let fetchStarted = XCTestExpectation(description: "Fetch started")
		let releaseFetch = OneShotSignal<Void>()
		provider.fetchItemMetadataResponse = { cloudPath in
			fetchStarted.fulfill()
			try await releaseFetch.value
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: Date(), size: 42)
		}

		try await assertEnumerationRefused(of: fileMetadata, at: CloudPath("/File"), provider: provider, fetchStarted: fetchStarted, releaseFetch: releaseFetch)
		XCTAssertEqual([2], Array(metadataManagerMock.cachedMetadata.keys))
		XCTAssertNil(metadataManagerMock.cachedMetadata[2]?.size)
	}

	func testFolderListingOfFolderDeletedMeanwhileCachesNothing() async throws {
		try await assertNothingCachedForAFolderDeletedMeanwhile(pageToken: nil)
	}

	func testLaterPageOfFolderDeletedMeanwhileCachesNothing() async throws {
		try await assertNothingCachedForAFolderDeletedMeanwhile(pageToken: cloudPageToken("2"))
	}

	private func assertNothingCachedForAFolderDeletedMeanwhile(pageToken: String?, file: StaticString = #filePath, line: UInt = #line) async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(folderMetadata)
		let provider = CloudProviderErrorMock()
		let fetchStarted = XCTestExpectation(description: "Fetch started")
		let releaseFetch = OneShotSignal<Void>()
		provider.fetchItemListResponse = { cloudPath, _ in
			fetchStarted.fulfill()
			try await releaseFetch.value
			return CloudItemList(items: [CloudItemMetadata(name: "Child", cloudPath: cloudPath.appendingPathComponent("Child"), itemType: .file, lastModifiedDate: nil, size: 1)])
		}

		try await assertEnumerationRefused(of: folderMetadata, at: CloudPath("/Folder"), pageToken: pageToken, provider: provider, fetchStarted: fetchStarted, releaseFetch: releaseFetch, file: file, line: line)
		XCTAssertEqual([2], Array(metadataManagerMock.cachedMetadata.keys), "Cached a child under a hidden folder", file: file, line: line)
	}

	func testOfflineListingOfFolderDeletedMeanwhileReturnsNothing() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, lastEnumeratedAt: Date())
		try metadataManagerMock.cacheMetadata([folderMetadata, ItemMetadata(id: 3, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)])
		let provider = CloudProviderErrorMock()
		let fetchStarted = XCTestExpectation(description: "Fetch started")
		let releaseFetch = OneShotSignal<Void>()
		provider.fetchItemListResponse = { _, _ in
			fetchStarted.fulfill()
			try await releaseFetch.value
			throw CloudProviderError.noInternetConnection
		}

		try await assertEnumerationRefused(of: folderMetadata, at: CloudPath("/Folder"), provider: provider, fetchStarted: fetchStarted, releaseFetch: releaseFetch)
	}

	/// Runs on a real database, because its query leaves the children out of the cached list, which the metadata mock only imitates.
	func testListingsLeaveOutChildrenWithPendingDeletion() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let reparentTaskManager = try ReparentTaskDBManager(database: database)
		let deletionTaskManager = createDeletionTaskManager(database: database)
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, lastEnumeratedAt: Date())
		try itemMetadataManager.cacheMetadata(folder)
		let folderID = try XCTUnwrap(folder.id)
		let visible = ItemMetadata(name: "Visible", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let deletedCached = ItemMetadata(name: "Deleted", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let deletedPlaceholder = ItemMetadata(name: "Deleted Placeholder", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		let deletedMovedIn = ItemMetadata(name: "Deleted Moved In", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		let deletedElsewhere = ItemMetadata(name: "Deleted Elsewhere", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata([visible, deletedCached, deletedPlaceholder, deletedMovedIn, deletedElsewhere])
		for (deleted, name) in [(deletedCached, "Deleted"), (deletedPlaceholder, "Deleted Placeholder"), (deletedMovedIn, "Deleted Moved In")] {
			_ = try deletionTaskManager.createTask(for: deleted, cloudPath: CloudPath("/Folder").appendingPathComponent(name))
		}
		try database.inDatabase { db in
			try ReparentTaskRecord(correspondingItem: XCTUnwrap(deletedMovedIn.id), sourceCloudPath: CloudPath("/Deleted Moved In"), targetCloudPath: CloudPath("/Folder/Deleted Moved In"), oldParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newParentID: folderID).insert(db)
			// A record that names another parent than the row's, so only a filter keyed on the row's id leaves it out.
			try DeletionTaskRecord(correspondingItem: XCTUnwrap(deletedElsewhere.id), cloudPath: CloudPath("/Deleted Elsewhere"), parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, itemType: .file).insert(db)
		}
		let provider = CloudProviderErrorMock()
		let isOffline = OSAllocatedUnfairLock(initialState: false)
		provider.fetchItemListResponse = { cloudPath, _ in
			if isOffline.withLock({ $0 }) {
				throw CloudProviderError.noInternetConnection
			}
			return CloudItemList(items: [CloudItemMetadata(name: "Visible", cloudPath: cloudPath.appendingPathComponent("Visible"), itemType: .file, lastModifiedDate: nil, size: nil)])
		}
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		let task = ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: folderID, pageToken: nil), itemMetadata: folder, cloudPath: CloudPath("/Folder"))

		let onlineItems = try await taskExecutor.execute(task: task).items
		isOffline.withLock { $0 = true }
		let offlineItems = try await taskExecutor.execute(task: task).items

		XCTAssertEqual(["Visible"], onlineItems.map(\.filename))
		XCTAssertEqual(["Visible"], offlineItems.map(\.filename))
	}

	func testListingServesTheFolderBeingCreatedOnceInsteadOfTheListedItem() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		let folderID = try XCTUnwrap(folder.id)
		let sibling = ItemMetadata(name: "Sibling", type: .file, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let placeholder = ItemMetadata(name: "Photos", type: .folder, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(sibling)
		try itemMetadataManager.cacheMetadata(placeholder)
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { cloudPath, _ in
			CloudItemList(items: ["Photos", "Sibling"].map { CloudItemMetadata(name: $0, cloudPath: cloudPath.appendingPathComponent($0), itemType: $0 == "Photos" ? .folder : .file, lastModifiedDate: nil, size: nil) })
		}
		let deferredPlaceholderIDs = OSAllocatedUnfairLock(initialState: [Set<Int64>]())
		let reparentTaskManager = try ReparentTaskDBManager(database: database)
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManager, deletionTaskManager: createDeletionTaskManager(database: database), itemEnumerationTaskManager: itemEnumerationTaskManagerMock, onListingDeferred: { ids in deferredPlaceholderIDs.withLock { $0.append(ids) } })
		let task = ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: folderID, pageToken: nil), itemMetadata: folder, cloudPath: CloudPath("/Folder"))

		let items = try await taskExecutor.execute(task: task).items

		XCTAssertEqual([placeholder.id, sibling.id].map { $0! }.sorted(), items.map { $0.metadata.id! }.sorted())
		XCTAssertEqual(try [[XCTUnwrap(placeholder.id)]], deferredPlaceholderIDs.withLock { $0 })
		XCTAssertEqual([placeholder.id, sibling.id].map { $0! }.sorted(), try itemMetadataManager.getVisibleCachedMetadata(withParentID: folderID).map { $0.id! }.sorted())
	}

	/// Admits a deletion of the item while its fetch is held, then lets the fetch finish.
	private func assertEnumerationRefused(of itemMetadata: ItemMetadata, at cloudPath: CloudPath, pageToken: String? = nil, provider: CloudProviderErrorMock, fetchStarted: XCTestExpectation, releaseFetch: OneShotSignal<Void>, file: StaticString = #filePath, line: UInt = #line) async throws {
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		let task = ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: itemMetadata.id!, pageToken: pageToken), itemMetadata: itemMetadata, cloudPath: cloudPath)
		let enumeration = Task { @MainActor in
			try await taskExecutor.execute(task: task)
		}
		await fulfillment(of: [fetchStarted], timeout: 120.0)
		_ = try deletionTaskManagerMock.createTask(for: itemMetadata, cloudPath: cloudPath)
		releaseFetch.fulfill(())

		do {
			_ = try await enumeration.value
			XCTFail("Enumerated an item whose deletion is pending", file: file, line: line)
		} catch {
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError, file: file, line: line)
		}
	}

	func testCleanUpKeepsOutdatedItemWithPendingMoveIntoFolder() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let pendingMoveMetadata = ItemMetadata(id: 2, name: "Pending Move", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		let outdatedMetadata = ItemMetadata(id: 3, name: "Outdated", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([pendingMoveMetadata, outdatedMetadata])
		try metadataManagerMock.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		reparentTaskManagerMock.reparentTasks[2] = ReparentTaskRecord(correspondingItem: 2, sourceCloudPath: CloudPath("/Folder/Pending Move"), targetCloudPath: CloudPath("/Pending Move"), oldParentID: 4, newParentID: rootID)
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		try taskExecutor.cleanUpNoLongerInTheCloudExistingItems(insideParentID: rootID)
		XCTAssertEqual([3], metadataManagerMock.removedMetadataID)
		XCTAssertNotNil(metadataManagerMock.cachedMetadata[2])
	}

	/// Runs on a real database, because only its subtree query knows the descendants.
	func testCleanUpReportsEveryRemovedItemIncludingDescendants() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let outdatedFolderID = try cacheItem(named: "Outdated Folder", type: .folder, parentID: rootID, in: itemMetadataManager)
		let outdatedFileID = try cacheItem(named: "Outdated File", type: .file, parentID: rootID, in: itemMetadataManager)
		let childFileID = try cacheItem(named: "Child File", type: .file, parentID: outdatedFolderID, in: itemMetadataManager)
		let childFolderID = try cacheItem(named: "Child Folder", type: .folder, parentID: outdatedFolderID, in: itemMetadataManager)
		let grandchildID = try cacheItem(named: "Grandchild", type: .file, parentID: childFolderID, in: itemMetadataManager)
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let keptID = try cacheItem(named: "Kept", type: .file, parentID: rootID, in: itemMetadataManager)
		let reportedIDs = OSAllocatedUnfairLock(initialState: [[Int64]]())

		try createCleanUpExecutor(database: database, reportingTo: reportedIDs).cleanUpNoLongerInTheCloudExistingItems(insideParentID: rootID)

		let reports = reportedIDs.withLock { $0 }
		XCTAssertEqual(1, reports.count)
		XCTAssertEqual([outdatedFolderID, outdatedFileID, childFileID, childFolderID, grandchildID], reports.first?.sorted())
		XCTAssertEqual([keptID], try itemMetadataManager.getVisibleCachedMetadata(withParentID: rootID).map(\.id))
	}

	func testFileWithAFailedUploadThatTheCloudDoesNotListStaysOnTheLastPage() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		// Its row says uploaded, as an older version could leave it.
		let editedID = try cacheItem(named: "Edited", type: .file, parentID: rootID, in: itemMetadataManager)
		let outdatedID = try cacheItem(named: "Outdated", type: .file, parentID: rootID, in: itemMetadataManager)
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID, in: itemMetadataManager)
		let childID = try cacheItem(named: "Child", type: .file, parentID: folderID, in: itemMetadataManager)
		for id in [editedID, childID] {
			try database.insertUploadTaskRecord(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id)), error: NSFileProviderError(.insufficientQuota) as NSError)
		}
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, pageToken in
			let name = pageToken == nil ? "First" : "Second"
			return CloudItemList(items: [CloudItemMetadata(name: name, cloudPath: CloudPath("/\(name)"), itemType: .file, lastModifiedDate: nil, size: nil)], nextPageToken: pageToken == nil ? "2" : nil)
		}
		let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))
		let rootMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: rootID))

		let firstPage = try await enumerate(rootMetadata, with: taskExecutor)
		let lastPage = try await enumerate(rootMetadata, after: firstPage, with: taskExecutor)

		XCTAssertEqual(["First"], firstPage.items.map(\.filename))
		XCTAssertEqual(["Second", "Edited", "Folder"], lastPage.items.map(\.filename))
		let editedItem = try XCTUnwrap(lastPage.items.first { $0.metadata.id == editedID })
		XCTAssertEqual(NSFileProviderError(.insufficientQuota) as NSError, editedItem.uploadingError as NSError?)
		XCTAssertEqual(true, editedItem.userInfo?["enableRetryFailedUploadAction"] as? Bool)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: outdatedID))
	}

	func testFolderInPlaceOfAnEditedFileShowsBoth() async throws {
		let folder = CloudItemMetadata(name: "Report", cloudPath: CloudPath("/Report"), itemType: .folder, lastModifiedDate: nil, size: nil)
		let file = CloudItemMetadata(name: "Other", cloudPath: CloudPath("/Other"), itemType: .file, lastModifiedDate: nil, size: nil)
		for (description, pages, folderIsKnown) in [
			("one page", [[file, folder]], false),
			("folder on the first page", [[folder], [file]], false),
			("folder on the last page", [[file], [folder]], false),
			("known folder", [[folder, file]], true)
		] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
			let fileID = try cacheItem(named: "Report", type: .file, parentID: rootID, in: itemMetadataManager)
			let folderID = folderIsKnown ? try cacheItem(named: "Report", type: .folder, parentID: rootID, in: itemMetadataManager) : nil
			try database.insertUploadTaskRecord(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID)), error: NSFileProviderError(.serverUnreachable) as NSError)
			let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: pages), reportingTo: OSAllocatedUnfairLock(initialState: []))

			for listing in ["first listing", "next listing"] {
				let itemsPerPage = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: pages.count)

				for items in itemsPerPage {
					XCTAssertEqual(items.count, Set(items.map(\.itemIdentifier)).count, "\(description), \(listing): reported an ID twice")
				}
				let lastItems = try XCTUnwrap(itemsPerPage.last)
				let fileItem = try XCTUnwrap(lastItems.first { $0.metadata.id == fileID }, "\(description), \(listing)")
				XCTAssertEqual(.file, fileItem.metadata.type)
				XCTAssertEqual(NSFileProviderError(.filenameCollision) as NSError, fileItem.uploadingError as NSError?, "\(description), \(listing)")
				XCTAssertEqual(true, fileItem.userInfo?["enableRetryFailedUploadAction"] as? Bool, "\(description), \(listing)")
				let folderItem = try XCTUnwrap(itemsPerPage.joined().first { $0.metadata.type == .folder }, "\(description), \(listing)")
				if let folderID = folderID {
					XCTAssertEqual(folderID, folderItem.metadata.id)
				}
			}
			XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: fileID)?.isPlaceholderItem, "\(description): a deletion of the file would take the folder with it")
		}
	}

	/// Vault format 6 allows a file and a folder of one name.
	func testFileAndFolderOfOneNameKeepTheirRows() async throws {
		let folder = CloudItemMetadata(name: "Report", cloudPath: CloudPath("/Report"), itemType: .folder, lastModifiedDate: nil, size: nil)
		let file = CloudItemMetadata(name: "Report", cloudPath: CloudPath("/Report"), itemType: .file, lastModifiedDate: nil, size: nil)
		for pages in [[[file, folder]], [[folder, file]], [[file], [folder]], [[folder], [file]]] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let fileID = try cacheItem(named: "Report", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, in: itemMetadataManager)
			_ = try UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager).recordFailure(forItemWithID: fileID, savedFileURL: nil, error: NSFileProviderError(.serverUnreachable) as NSError)
			let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: pages), reportingTo: OSAllocatedUnfairLock(initialState: []))

			let firstItems = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: pages.count).joined()
			let nextItems = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: pages.count).joined()

			// The last page repeats a file that holds an unsent edit.
			XCTAssertEqual(2, Set(firstItems.map(\.itemIdentifier)).count)
			XCTAssertEqual([.file, .folder], Set(firstItems.map(\.metadata.type)))
			XCTAssertEqual(firstItems.map(\.itemIdentifier), nextItems.map(\.itemIdentifier))
			let fileItem = try XCTUnwrap(firstItems.first { $0.metadata.id == fileID })
			XCTAssertEqual(.file, fileItem.metadata.type)
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, fileItem.uploadingError as NSError?, "The file still has its own cloud file")
			XCTAssertFalse(fileItem.metadata.isPlaceholderItem)
		}
	}

	func testFolderInPlaceOfAnUneditedFileRemains() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let fileID = try cacheItem(named: "Report", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, in: itemMetadataManager)
		let folder = CloudItemMetadata(name: "Report", cloudPath: CloudPath("/Report"), itemType: .folder, lastModifiedDate: nil, size: nil)
		let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: [[folder]]), reportingTo: OSAllocatedUnfairLock(initialState: []))

		let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1).joined()

		XCTAssertEqual([.folder], items.map(\.metadata.type))
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: fileID))
	}

	func testFileInPlaceOfAFolderRemovesTheFolderWithItsChildren() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let folderID = try cacheItem(named: "Report", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, in: itemMetadataManager)
		let childID = try cacheItem(named: "Child", type: .file, parentID: folderID, in: itemMetadataManager)
		let file = CloudItemMetadata(name: "Report", cloudPath: CloudPath("/Report"), itemType: .file, lastModifiedDate: nil, size: nil)
		let reportedIDs = OSAllocatedUnfairLock(initialState: [[Int64]]())
		let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: [[file]]), reportingTo: reportedIDs)

		let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1).joined()

		XCTAssertEqual([.file], items.map(\.metadata.type))
		XCTAssertEqual([[childID, folderID]], reportedIDs.withLock { $0 }.map(Set.init))
	}

	/// A folder that waits for a file below it isn't in the cloud either.
	func testEditedFileBesideAFolderThatIsGoneAsWellKeepsItsUpload() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let fileID = try cacheItem(named: "Report", type: .file, parentID: rootID, in: itemMetadataManager)
		let folderID = try cacheItem(named: "Report", type: .folder, parentID: rootID, in: itemMetadataManager)
		let childID = try cacheItem(named: "Child", type: .file, parentID: folderID, in: itemMetadataManager)
		for id in [fileID, childID] {
			try database.insertUploadTaskRecord(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id)), error: NSFileProviderError(.serverUnreachable) as NSError)
		}
		let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: [[]]), reportingTo: OSAllocatedUnfairLock(initialState: []))

		let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1).joined()

		XCTAssertEqual([fileID, folderID], items.map(\.metadata.id))
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, items.first?.uploadingError as NSError?)
		XCTAssertEqual(false, try itemMetadataManager.getCachedMetadata(for: fileID)?.isPlaceholderItem)
	}

	/// Earlier versions could turn a file into a folder and leave its cached file.
	func testParentOfAFormerFileIsListedOnceItsFolderIsGone() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let folderID = try cacheItem(named: "Report", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, in: itemMetadataManager)
		let localURL = tmpDirectory.appendingPathComponent("Report")
		try Data("Content".utf8).write(to: localURL)
		try await database.write { db in
			try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: folderID, localLastModifiedDate: Date(), localURL: localURL).insert(db)
		}
		let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: [[]]), reportingTo: OSAllocatedUnfairLock(initialState: []))

		let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1).joined()

		XCTAssert(items.isEmpty)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: folderID))
		XCTAssertFalse(FileManager.default.fileExists(atPath: localURL.path), "Left a decrypted file behind")
	}

	func testRefreshOfAFileThatIsNoLongerItsOwnCachesNothing() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for (cloudType, isPlaceholderItem) in [(.folder, false), (.file, true)] as [(CloudItemType, Bool)] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let fileID = try cacheItem(named: "Report", type: .file, parentID: rootID, in: itemMetadataManager)
			let taskMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID))
			if isPlaceholderItem {
				_ = try UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager).recordFailure(forItemWithID: fileID, savedFileURL: nil, error: NSFileProviderError(.filenameCollision) as NSError)
			}
			let provider = CloudProviderErrorMock()
			provider.fetchItemMetadataResponse = { cloudPath in
				CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: cloudType, lastModifiedDate: nil, size: nil)
			}
			let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

			await XCTAssertThrowsAsyncError(try await taskExecutor.fetchItemMetadata(fileMetadata: taskMetadata, fileCloudPath: CloudPath("/Report"))) { error in
				XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
			}
			XCTAssertEqual([fileID], try itemMetadataManager.getCachedMetadata(withParentID: rootID, matching: ["Report"]).map(\.id))
		}
	}

	func testRefreshOfAFileMovedMeanwhileReturnsItAtItsNewPlace() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for targetCloudPath in [CloudPath("/Renamed"), CloudPath("/Folder/Report")] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let fileID = try cacheItem(named: "Report", type: .file, parentID: rootID, in: itemMetadataManager)
			let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID, in: itemMetadataManager)
			let newParentID = targetCloudPath.deletingLastPathComponent() == CloudPath("/Folder") ? folderID : rootID
			let newName = targetCloudPath.lastPathComponent
			let taskMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID))
			let reparentTaskManager = try ReparentTaskDBManager(database: database)
			let provider = CloudProviderErrorMock()
			provider.fetchItemMetadataResponse = { cloudPath in
				let currentMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID))
				_ = try reparentTaskManager.admitMove(currentMetadata, sourceCloudPath: cloudPath, targetCloudPath: targetCloudPath, newParentID: newParentID, newName: newName)
				return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: nil)
			}
			let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

			let items = try await taskExecutor.fetchItemMetadata(fileMetadata: taskMetadata, fileCloudPath: CloudPath("/Report")).items

			XCTAssertEqual([fileID], items.map(\.metadata.id))
			XCTAssertEqual([newName], items.map(\.metadata.name))
			XCTAssertEqual([newParentID], items.map(\.metadata.parentID))
			XCTAssertEqual([], try itemMetadataManager.getCachedMetadata(withParentID: rootID, matching: ["Report"]).map(\.id))
		}
	}

	private func createListingProvider(pages: [[CloudItemMetadata]]) -> CloudProviderErrorMock {
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, pageToken in
			let index = pageToken.flatMap { Int($0) } ?? 0
			return CloudItemList(items: pages[index], nextPageToken: index + 1 < pages.count ? String(index + 1) : nil)
		}
		return provider
	}

	private func listRoot(with taskExecutor: ItemEnumerationTaskExecutor, itemMetadataManager: ItemMetadataManager, pageCount: Int) async throws -> [[FileProviderItem]] {
		let rootMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue))
		var pages = [FileProviderItemList]()
		for _ in 0 ..< pageCount {
			try await pages.append(enumerate(rootMetadata, after: pages.last, with: taskExecutor))
		}
		return pages.map(\.items)
	}

	func testCleanUpReportsTheRemovalsCommittedBeforeOneFailed() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let firstID = try cacheItem(named: "First", type: .file, parentID: rootID, in: itemMetadataManager)
		let secondID = try cacheItem(named: "Second", type: .file, parentID: rootID, in: itemMetadataManager)
		try cacheDownloadedFile(at: tmpDirectory.appendingPathComponent("First"), forItemWithID: firstID, database: database)
		let lockedFolderURL = tmpDirectory.appendingPathComponent("Locked", isDirectory: true)
		try FileManager.default.createDirectory(at: lockedFolderURL, withIntermediateDirectories: false)
		try cacheDownloadedFile(at: lockedFolderURL.appendingPathComponent("Second"), forItemWithID: secondID, database: database)
		try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedFolderURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedFolderURL.path)
		}
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let reportedIDs = OSAllocatedUnfairLock(initialState: [[Int64]]())

		XCTAssertThrowsError(try createCleanUpExecutor(database: database, reportingTo: reportedIDs).cleanUpNoLongerInTheCloudExistingItems(insideParentID: rootID))
		XCTAssertEqual([[firstID]], reportedIDs.withLock { $0 })
		XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: secondID))
	}

	func testCleanUpKeepsTheContentsOfAFolderWhoseRowRemovalFailed() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folderID = try cacheItem(named: "Outdated Folder", type: .folder, parentID: rootID, in: itemMetadataManager)
		let childID = try cacheItem(named: "Child", type: .file, parentID: folderID, in: itemMetadataManager)
		try database.write { db in
			try db.execute(sql: "CREATE TRIGGER refuseFolderRemoval BEFORE DELETE ON itemMetadata WHEN OLD.id = \(folderID) BEGIN SELECT RAISE(ABORT, 'Refused'); END")
		}
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let reportedIDs = OSAllocatedUnfairLock(initialState: [[Int64]]())

		XCTAssertThrowsError(try createCleanUpExecutor(database: database, reportingTo: reportedIDs).cleanUpNoLongerInTheCloudExistingItems(insideParentID: rootID))
		XCTAssertEqual([], reportedIDs.withLock { $0 })
		XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: childID))
	}

	func testFilesWithAnUnsentEditComeOnTheLastPageOfAListingThatDoesNotCleanUp() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let failedID = try fixture.cacheFile(named: "Failed")
		try fixture.database.insertUploadTaskRecord(for: XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: failedID)), error: NSFileProviderError(.insufficientQuota) as NSError)
		let editedID = try fixture.cacheFile(named: "Edited")
		let editedURL = tmpDirectory.appendingPathComponent("Edited")
		try cacheDownloadedFile(at: editedURL, forItemWithID: editedID, database: fixture.database)
		try editedURL.saveEdit()
		let cleanID = try fixture.cacheFile(named: "Clean")
		try cacheDownloadedFile(at: tmpDirectory.appendingPathComponent("Clean"), forItemWithID: cleanID, database: fixture.database)
		let hiddenID = try fixture.cacheFile(named: "Hidden")
		let hiddenFile = try XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: hiddenID))
		try fixture.database.insertUploadTaskRecord(for: hiddenFile)
		_ = try createDeletionTaskManager(database: fixture.database).createTask(for: hiddenFile, cloudPath: CloudPath("/Hidden"))
		fixture.cloud.withLock { $0 = [["First"], ["Second"]] }

		let olderFirstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		let newerFirstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		let olderLastPage = try await enumerate(fixture.root, after: olderFirstPage, with: fixture.taskExecutor)

		XCTAssertEqual(["Second", "Failed", "Edited"], olderLastPage.items.map(\.filename))
		XCTAssertNotNil(try fixture.itemMetadataManager.getCachedMetadata(for: cleanID), "Only the newer listing may clean up")
		let failedItem = try XCTUnwrap(olderLastPage.items.first { $0.filename == "Failed" })
		XCTAssertEqual(NSFileProviderError(.insufficientQuota) as NSError, failedItem.uploadingError as NSError?)
		XCTAssertEqual(true, failedItem.userInfo?["enableRetryFailedUploadAction"] as? Bool)

		// An older listing whose page still contains the file clears its flag, so the clean-up no longer meets it.
		try fixture.itemMetadataManager.clearMaybeOutdatedFlag(forItemWithID: failedID)
		let newerLastPage = try await enumerate(fixture.root, after: newerFirstPage, with: fixture.taskExecutor)
		XCTAssertEqual(["Second", "Failed", "Edited"], newerLastPage.items.map(\.filename))
		XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: cleanID))
	}

	func testFileWithAnUnsentEditThatThePageAlreadyHoldsComesOnce() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let placeholder = try ItemMetadata(name: "Placeholder", type: .file, size: nil, parentID: XCTUnwrap(fixture.root.id), lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try fixture.itemMetadataManager.cacheMetadata(placeholder)
		let movingID = try fixture.cacheFile(named: "Moving In")
		let movingFile = try XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: movingID))
		for file in [placeholder, movingFile] {
			try fixture.database.insertUploadTaskRecord(for: file, error: NSFileProviderError(.serverUnreachable) as NSError)
		}
		let rootID = try XCTUnwrap(fixture.root.id)
		try await fixture.database.write { db in
			try ReparentTaskRecord(correspondingItem: movingID, sourceCloudPath: CloudPath("/Folder/Moving In"), targetCloudPath: CloudPath("/Moving In"), oldParentID: 99, newParentID: rootID).insert(db)
		}

		let page = try await enumerate(fixture.root, with: fixture.taskExecutor)

		XCTAssertEqual(["Moving In", "Placeholder"], page.items.map(\.filename).sorted())
	}

	func testFileWhoseEditIsRegisteredWhileTheLastPageCollectsItIsListed() async throws {
		let root = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let editedFile = ItemMetadata(id: 2, name: "Edited", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([root, editedFile])
		metadataManagerMock.cachedFileItemIDs = { [2] }
		let localURL = tmpDirectory.appendingPathComponent("Edited")
		try Data("Original".utf8).write(to: localURL)
		let cachedFileManager = LookupReportingCachedFileManagerMock()
		var cachedFile = try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL, generationIdentifier: localURL.generationIdentifier())
		cachedFileManager.cachedLocalFileInfo[2] = cachedFile
		try localURL.saveEdit()
		cachedFile.generationIdentifier = try localURL.generationIdentifier()
		var taskRecord: UploadTaskRecord?
		let registerEdit = {
			cachedFileManager.cachedLocalFileInfo[2] = cachedFile
			taskRecord = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		}
		// Whichever of the two lookups comes first, the edit is registered before the other one.
		cachedFileManager.afterLookup = registerEdit
		defer { cachedFileManager.afterLookup = nil }
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = { ids in
			defer { registerEdit() }
			return ids.map { _ in taskRecord }
		}
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: [], nextPageToken: nil) }
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let lastPage = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(root.id), pageToken: cloudPageToken("2")), itemMetadata: root, cloudPath: CloudPath("/")))

		XCTAssertEqual(["Edited"], lastPage.items.map(\.filename))
	}

	/// Looking for an unreported edit reads the attributes of every local file, and the listing delivers a listed item anyway.
	func testListingLooksForUnreportedEditsOnlyInFilesThatItDoesNotDeliver() async throws {
		let rootMetadata = ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let files = [(2, "Listed"), (3, "Unlisted")].map { ItemMetadata(id: $0, name: $1, type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		try metadataManagerMock.cacheMetadata([rootMetadata] + files)
		metadataManagerMock.cachedFileItemIDs = { [2, 3] }
		let provider = createListingProvider(pages: [[], [file("Listed")]])
		let cachedFileManager = LookupReportingCachedFileManagerMock()
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		// A page of a listing that began before the known ones doesn't clean up, so the file that isn't listed stays.
		let lastPage = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: rootID, pageToken: cloudPageToken("1")), itemMetadata: rootMetadata, cloudPath: CloudPath("/")))

		XCTAssertEqual([2], lastPage.items.map(\.metadata.id))
		XCTAssertEqual([3], cachedFileManager.lookedUpIDs)
	}

	func testPendingDeletionHidesNoFileOfTheSameNameInAnotherFolder() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let listedID = try fixture.cacheFile(named: "Notes")
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: XCTUnwrap(fixture.root.id), in: fixture.itemMetadataManager)
		let deletedID = try cacheItem(named: "Notes", type: .file, parentID: folderID, in: fixture.itemMetadataManager)
		_ = try createDeletionTaskManager(database: fixture.database).createTask(for: XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: deletedID)), cloudPath: CloudPath("/Folder/Notes"))
		fixture.cloud.withLock { $0 = [["Notes"]] }

		let page = try await enumerate(fixture.root, with: fixture.taskExecutor)

		XCTAssertEqual([listedID], page.items.map(\.metadata.id))
		XCTAssertNotNil(try fixture.itemMetadataManager.getCachedMetadata(for: listedID))
	}

	func testOnlyTheLastPageMakesAFolderAvailableOffline() async throws {
		for isOvertaken in [false, true] {
			let fixture = try OverlappingListingsFixture(test: self)
			fixture.cloud.withLock { $0 = [["First"], ["Last"]] }
			let rootID = try XCTUnwrap(fixture.root.id)

			let firstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
			if isOvertaken {
				_ = try await enumerate(fixture.root, with: fixture.taskExecutor)
			}
			XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: rootID)?.lastEnumeratedAt, "Overtaken: \(isOvertaken)")
			_ = try await enumerate(fixture.root, after: firstPage, with: fixture.taskExecutor)
			XCTAssertNotNil(try fixture.itemMetadataManager.getCachedMetadata(for: rootID)?.lastEnumeratedAt, "Overtaken: \(isOvertaken)")
		}
	}

	// MARK: Overlapping Listings

	func testOlderListingKeepsRowsThatANewerOneFlagged() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		fixture.cloud.withLock { $0 = [["A"], ["B"], ["C"]] }
		let outdatedID = try fixture.cacheFile(named: "Outdated")

		let olderFirstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		let olderSecondPage = try await enumerate(fixture.root, after: olderFirstPage, with: fixture.taskExecutor)
		let listedID = try XCTUnwrap(olderSecondPage.items.first?.metadata.id)
		let newerFirstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		_ = try await enumerate(fixture.root, after: olderSecondPage, with: fixture.taskExecutor)

		XCTAssertNotNil(try fixture.itemMetadataManager.getCachedMetadata(for: listedID), "The older listing removed a file that the cloud holds")

		let newerSecondPage = try await enumerate(fixture.root, after: newerFirstPage, with: fixture.taskExecutor)
		_ = try await enumerate(fixture.root, after: newerSecondPage, with: fixture.taskExecutor)
		XCTAssertEqual(["A", "B", "C"], try fixture.itemMetadataManager.getVisibleCachedMetadata(withParentID: XCTUnwrap(fixture.root.id)).map(\.name).sorted())
		XCTAssertEqual(listedID, newerSecondPage.items.first?.metadata.id)
		XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: outdatedID))
	}

	func testFirstPageThatAnotherListingOvertookNeitherFlagsNorCleansUp() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		fixture.cloud.withLock { $0 = [["A"]] }
		let fetchStarted = XCTestExpectation(description: "Fetch started")
		let releaseFetch = OneShotSignal<Void>()
		let slowProvider = CloudProviderErrorMock()
		slowProvider.fetchItemListResponse = { _, _ in
			fetchStarted.fulfill()
			try await releaseFetch.value
			return CloudItemList(items: [CloudItemMetadata(name: "A", cloudPath: CloudPath("/A"), itemType: .file, lastModifiedDate: nil, size: nil)], nextPageToken: nil)
		}
		let slowExecutor = try createCleanUpExecutor(database: fixture.database, provider: slowProvider, reportingTo: OSAllocatedUnfairLock(initialState: []))
		let root = fixture.root
		let slowListing = Task { @MainActor in
			try await self.enumerate(root, with: slowExecutor)
		}
		await fulfillment(of: [fetchStarted], timeout: 120.0)
		fixture.cloud.withLock { $0 = [["A", "Added Meanwhile"]] }
		_ = try await enumerate(root, with: fixture.taskExecutor)
		releaseFetch.fulfill(())
		_ = try await slowListing.value

		let children = try fixture.itemMetadataManager.getVisibleCachedMetadata(withParentID: XCTUnwrap(root.id))
		XCTAssertEqual(["A", "Added Meanwhile"], children.map(\.name).sorted())
		XCTAssertFalse(children.contains { $0.isMaybeOutdated })
	}

	// MARK: Case Variants on Different Pages

	func testNewCaseVariantOnAnotherPageLeavesTheKnownRow() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for type in [CloudItemType.file, .folder] {
			for names in [["Report", "report"], ["report", "Report"]] {
				let database = try DatabaseQueue()
				try DatabaseHelper.migrate(database)
				let itemMetadataManager = ItemMetadataDBManager(database: database)
				let knownID = try cacheItem(named: "report", type: type, parentID: rootID, in: itemMetadataManager)
				try decorate(knownID, database: database)
				let childID = type == .folder ? try cacheItem(named: "Child", type: .file, parentID: knownID, in: itemMetadataManager) : nil
				let pages = names.map { [CloudItemMetadata(name: $0, cloudPath: CloudPath("/\($0)"), itemType: type, lastModifiedDate: nil, size: nil)] }
				let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: pages), reportingTo: OSAllocatedUnfairLock(initialState: []))

				let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: pages.count).joined()

				XCTAssertEqual(["Report", "report"], items.map(\.filename).sorted(), "\(type), \(names)")
				XCTAssertEqual([knownID], items.filter { $0.filename == "report" }.map(\.metadata.id), "\(type), \(names)")
				try assertDecorated(knownID, name: "report", database: database)
				if let childID = childID {
					XCTAssertEqual(CloudPath("/report/Child"), try itemMetadataManager.getCloudPath(for: childID), "\(names)")
				}
			}
		}
	}

	func testCaseOnlyRenameKeepsItsRowAndComesWithTheLastPage() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let knownID = try fixture.cacheFile(named: "report")
		try decorate(knownID, database: fixture.database)
		fixture.cloud.withLock { $0 = [["Report", "First"], ["Second"], ["Last"]] }

		let pages = try await listRoot(with: fixture.taskExecutor, itemMetadataManager: fixture.itemMetadataManager, pageCount: 3)

		XCTAssertEqual([["First"], ["Second"], ["Report", "Last"]], pages.map { $0.map(\.filename) })
		XCTAssertEqual(knownID, pages.last?.first?.metadata.id)
		try assertDecorated(knownID, name: "Report", database: fixture.database)
	}

	func testCompetingNewSpellingsOnDifferentPagesGetRowsOfTheirOwn() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let knownID = try fixture.cacheFile(named: "REPORT")
		fixture.cloud.withLock { $0 = [["Report"], ["report"]] }

		let items = try await listRoot(with: fixture.taskExecutor, itemMetadataManager: fixture.itemMetadataManager, pageCount: 2).joined()

		XCTAssertEqual(["Report", "report"], items.map(\.filename))
		XCTAssertFalse(items.contains { $0.metadata.id == knownID })
		XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: knownID))
	}

	func testItemListedAgainReplacesItsWaitingCopy() async throws {
		func file(_ name: String, size: Int) -> CloudItemMetadata {
			return CloudItemMetadata(name: name, cloudPath: CloudPath("/\(name)"), itemType: .file, lastModifiedDate: Date(timeIntervalSince1970: TimeInterval(size)), size: size)
		}
		for (pages, deliveringPage, keepsRow) in [
			([[file("Report", size: 1)], [file("Report", size: 2)]], 1, true),
			([[file("Report", size: 1), file("Report", size: 2)]], 0, true),
			([[file("Report", size: 1), file("Report", size: 2)], [file("Last", size: 1)]], 1, true),
			([[file("Report", size: 1)], [file("report", size: 1)], [file("Report", size: 2)], [file("Last", size: 1)]], 2, false)
		] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let knownID = try cacheItem(named: "report", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, in: itemMetadataManager)
			let taskExecutor = try createCleanUpExecutor(database: database, provider: createListingProvider(pages: pages), reportingTo: OSAllocatedUnfairLock(initialState: []))

			let itemsPerPage = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: pages.count)

			XCTAssertEqual(pages.indices.map { $0 == deliveringPage ? 1 : 0 }, itemsPerPage.map { $0.filter { $0.filename == "Report" }.count })
			let item = try XCTUnwrap(itemsPerPage[deliveringPage].first { $0.filename == "Report" })
			XCTAssertEqual(2, item.metadata.size)
			XCTAssertEqual(Date(timeIntervalSince1970: 2), item.metadata.lastModifiedDate)
			XCTAssertEqual(keepsRow, item.metadata.id == knownID)
		}
	}

	func testOvertakenListingDeliversItsWaitingItem() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let knownID = try fixture.cacheFile(named: "report")
		fixture.cloud.withLock { $0 = [["Report"], ["Last"]] }

		let olderFirstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		let newerFirstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		let olderLastPage = try await enumerate(fixture.root, after: olderFirstPage, with: fixture.taskExecutor)
		let newerLastPage = try await enumerate(fixture.root, after: newerFirstPage, with: fixture.taskExecutor)

		XCTAssertEqual(["Report", "Last"], olderLastPage.items.map(\.filename))
		XCTAssertNotEqual(knownID, olderLastPage.items.first?.metadata.id, "Only the newer listing may claim the row")
		XCTAssertEqual(olderLastPage.items.map(\.metadata.id), newerLastPage.items.map(\.metadata.id))
		XCTAssertEqual(["Last", "Report"], try fixture.itemMetadataManager.getVisibleCachedMetadata(withParentID: XCTUnwrap(fixture.root.id)).map(\.name).sorted())
	}

	func testWaitingItemDeletedOrRenamedMeanwhileStaysHidden() async throws {
		for isDeleted in [true, false] {
			let fixture = try OverlappingListingsFixture(test: self)
			let knownID = try fixture.cacheFile(named: "report")
			fixture.cloud.withLock { $0 = [["Report"], ["Last"]] }

			let olderFirstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
			_ = try await listRoot(with: fixture.taskExecutor, itemMetadataManager: fixture.itemMetadataManager, pageCount: 2)
			let itemMetadata = try XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: knownID))
			XCTAssertEqual("Report", itemMetadata.name)
			if isDeleted {
				_ = try createDeletionTaskManager(database: fixture.database).createTask(for: itemMetadata, cloudPath: CloudPath("/Report"))
			} else {
				_ = try admitRename(ofItemWithID: knownID, to: "Renamed", in: fixture, with: ReparentTaskDBManager(database: fixture.database))
			}
			let olderLastPage = try await enumerate(fixture.root, after: olderFirstPage, with: fixture.taskExecutor)

			let expectedNames = isDeleted ? ["Last"] : ["Last", "Renamed"]
			XCTAssertEqual(expectedNames, olderLastPage.items.map(\.filename).sorted())
			XCTAssertEqual(expectedNames, try fixture.itemMetadataManager.getVisibleCachedMetadata(withParentID: rootID).map(\.name).sorted())
		}
	}

	func testRepeatedLastPageReturnsTheSameItems() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let knownID = try fixture.cacheFile(named: "report")
		fixture.cloud.withLock { $0 = [["Report"], ["Last"]] }

		let firstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		let lastPage = try await enumerate(fixture.root, after: firstPage, with: fixture.taskExecutor)
		let repeatedLastPage = try await enumerate(fixture.root, after: firstPage, with: fixture.taskExecutor)

		XCTAssertEqual(knownID, lastPage.items.first?.metadata.id)
		XCTAssertEqual(lastPage.items.map(\.metadata.id), repeatedLastPage.items.map(\.metadata.id))
	}

	func testListingAfterAnAbandonedOneKeepsTheRowOfARenamedFile() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let knownID = try fixture.cacheFile(named: "report")
		fixture.cloud.withLock { $0 = [["Report"], ["Last"]] }
		_ = try await enumerate(fixture.root, with: fixture.taskExecutor)

		let pages = try await listRoot(with: fixture.taskExecutor, itemMetadataManager: fixture.itemMetadataManager, pageCount: 2)

		XCTAssertEqual([knownID], pages.joined().filter { $0.filename == "Report" }.map(\.metadata.id))
	}

	func testRowOfARefusedRenameKeepsItsNameInTheRunningListing() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let knownID = try fixture.cacheFile(named: "report")
		let reparentTaskManager = try ReparentTaskDBManager(database: fixture.database)
		let taskRecord = try admitRename(ofItemWithID: knownID, to: "Renamed", in: fixture, with: reparentTaskManager)
		fixture.cloud.withLock { $0 = [["report"], ["Report"]] }

		let firstPage = try await enumerate(fixture.root, with: fixture.taskExecutor)
		_ = try reparentTaskManager.restoreItem(afterRejectedMove: taskRecord)
		let lastPage = try await enumerate(fixture.root, after: firstPage, with: fixture.taskExecutor)

		XCTAssertEqual("report", try fixture.itemMetadataManager.getCachedMetadata(for: knownID)?.name)
		XCTAssertEqual(["Report"], lastPage.items.map(\.filename))
	}

	func testRowBeingRenamedIsNotClaimedByACaseVariantOfItsNewName() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let knownID = try fixture.cacheFile(named: "Notes")
		_ = try admitRename(ofItemWithID: knownID, to: "report", in: fixture, with: ReparentTaskDBManager(database: fixture.database))
		fixture.cloud.withLock { $0 = [["Notes", "Report"]] }

		let page = try await enumerate(fixture.root, with: fixture.taskExecutor)

		XCTAssertEqual("report", try fixture.itemMetadataManager.getCachedMetadata(for: knownID)?.name)
		XCTAssertEqual(["Report", "report"], page.items.map(\.filename).sorted())
	}

	func testFurtherCaseMatchesGetRowsAtOnceWhenTooManyItemsWait() async throws {
		let fixture = try OverlappingListingsFixture(test: self)
		let names = (0 ... 1000).map { "file \($0)" }
		let known = try names.map { try ItemMetadata(name: $0, type: .file, size: nil, parentID: XCTUnwrap(fixture.root.id), lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		try fixture.itemMetadataManager.cacheMetadata(known)
		fixture.cloud.withLock { $0 = [names[..<1000].map { $0.uppercased() }, ["FILE 1000"], ["Last"]] }

		let pages = try await listRoot(with: fixture.taskExecutor, itemMetadataManager: fixture.itemMetadataManager, pageCount: 3)

		XCTAssertEqual([0, 1, 1001], pages.map(\.count))
		XCTAssertNotEqual(known.last?.id, pages[1].first?.metadata.id)
		XCTAssertEqual(known.dropLast().map(\.id), pages[2].dropLast().map(\.metadata.id))
	}

	// MARK: Failed Item Lookups

	func testItemsThatCanBeTheMissingOneStayAfterAFailedLookup() async throws {
		for failingPage in [0, 1] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let longFileID = try cacheItem(named: Self.longName, type: .file, parentID: rootID, in: itemMetadataManager)
			let longFolderID = try cacheItem(named: String(repeating: "f", count: 60), type: .folder, parentID: rootID, in: itemMetadataManager)
			// 59 bytes in its composed form, which the vault encrypts.
			let shortID = try cacheItem(named: String(repeating: "s", count: 57) + "e\u{301}", type: .file, parentID: rootID, in: itemMetadataManager)
			let renamedID = try cacheItem(named: "report", type: .file, parentID: rootID, in: itemMetadataManager)
			try decorate(longFileID, database: database)
			let variant = file(Self.longName.uppercased())
			let pages = [[file("Report"), variant], [file("Other")]].enumerated().map { CloudItemList(items: $1, nextPageToken: $0 == 0 ? "1" : nil, hasItemLookupFailures: $0 == failingPage) }
			let provider = CloudProviderErrorMock()
			provider.fetchItemListResponse = { _, pageToken in pages[pageToken == nil ? 0 : 1] }
			let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

			let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 2).joined()

			try assertDecorated(longFileID, name: Self.longName, database: database)
			XCTAssertEqual(1, items.filter { $0.filename == variant.name && $0.metadata.id != longFileID }.count, "Failure on page \(failingPage)")
			XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: longFolderID), "Failure on page \(failingPage)")
			XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: shortID), "Failure on page \(failingPage)")
			XCTAssertEqual([renamedID], items.filter { $0.filename == "Report" }.map(\.metadata.id), "Failure on page \(failingPage)")
		}
	}

	func testNoItemClaimsTheRowOfAnItemThatCanBeTheMissingOne() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let knownID = try cacheItem(named: Self.longName, type: .file, parentID: rootID, in: itemMetadataManager)
		let provider = CloudProviderErrorMock()
		let hasFailure = OSAllocatedUnfairLock(initialState: true)
		let variant = file(Self.longName.uppercased())
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: [variant], hasItemLookupFailures: hasFailure.withLock { $0 }) }
		let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

		let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1).joined()

		XCTAssertEqual([variant.name], items.map(\.filename))
		XCTAssertEqual(Self.longName, try itemMetadataManager.getCachedMetadata(for: knownID)?.name)

		hasFailure.withLock { $0 = false }
		_ = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: knownID), "A complete listing shows that the item is gone")
	}

	func testOnlyARowThatCanBeTheMissingItemIsNotClaimed() async throws {
		// Both spellings are equal in lowercase, but "ẞ" takes three bytes and "ß" two.
		let (longSpelling, shortSpelling) = ("ẞ" + String(repeating: "a", count: 57), "ß" + String(repeating: "a", count: 57))
		XCTAssertEqual([60, 59], [longSpelling.utf8.count, shortSpelling.utf8.count])
		for (knownName, listedName, hasFailure, isClaimed) in [
			(longSpelling, shortSpelling, true, false),
			(shortSpelling, longSpelling, true, true),
			(Self.longName, Self.longName.uppercased(), false, true)
		] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let knownID = try cacheItem(named: knownName, type: .file, parentID: rootID, in: itemMetadataManager)
			try decorate(knownID, database: database)
			let listedFile = file(listedName)
			let provider = CloudProviderErrorMock()
			provider.fetchItemListResponse = { _, _ in CloudItemList(items: [listedFile], hasItemLookupFailures: hasFailure) }
			let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

			let items = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1).joined()

			XCTAssertEqual([listedName], items.map(\.filename))
			XCTAssertEqual(isClaimed, items.first?.metadata.id == knownID)
			try assertDecorated(knownID, name: isClaimed ? listedName : knownName, database: database)
		}
	}

	func testOnlyAListedItemOfTheExactNameRulesOutTheMissingOne() async throws {
		let folder = CloudItemMetadata(name: Self.longName.uppercased(), cloudPath: CloudPath("/\(Self.longName.uppercased())"), itemType: .folder, lastModifiedDate: nil, size: nil)
		for listedItems in [[folder], []] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadataManager = ItemMetadataDBManager(database: database)
			let fileID = try cacheItem(named: Self.longName, type: .file, parentID: rootID, in: itemMetadataManager)
			let folderID = listedItems.isEmpty ? try cacheItem(named: Self.longName, type: .folder, parentID: rootID, in: itemMetadataManager) : nil
			let provider = CloudProviderErrorMock()
			provider.fetchItemListResponse = { _, _ in CloudItemList(items: listedItems, hasItemLookupFailures: true) }
			let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

			_ = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1)

			XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: fileID), "Listed: \(listedItems.map(\.name))")
			if let folderID = folderID {
				XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: folderID))
			}
		}
	}

	/// Otherwise deleting the file would take the folder with it.
	func testEditedFileWhoseLongNameAFolderTookIsMarkedDespiteAFailedLookup() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let fileID = try cacheItem(named: Self.longName, type: .file, parentID: rootID, in: itemMetadataManager)
		try database.insertUploadTaskRecord(for: XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID)), error: NSFileProviderError(.serverUnreachable) as NSError)
		let folder = CloudItemMetadata(name: Self.longName, cloudPath: CloudPath("/\(Self.longName)"), itemType: .folder, lastModifiedDate: nil, size: nil)
		let listedItems = OSAllocatedUnfairLock(initialState: [folder])
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: listedItems.withLock { $0 }, hasItemLookupFailures: true) }
		let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

		let folderID = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1).joined().first { $0.metadata.type == .folder }?.metadata.id

		XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: fileID)?.isPlaceholderItem)

		listedItems.withLock { $0 = [] }
		_ = try await listRoot(with: taskExecutor, itemMetadataManager: itemMetadataManager, pageCount: 1)
		XCTAssertNotNil(try itemMetadataManager.getCachedMetadata(for: XCTUnwrap(folderID)), "The marked file counts as listed")
	}

	private static let longName = String(repeating: "a", count: 60)
	private let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue

	private func file(_ name: String) -> CloudItemMetadata {
		return CloudItemMetadata(name: name, cloudPath: CloudPath("/\(name)"), itemType: .file, lastModifiedDate: nil, size: nil)
	}

	/// Gives the item a tag and a favorite rank, and a file also a cached file entry.
	private func decorate(_ id: Int64, database: DatabaseWriter) throws {
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		try itemMetadataManager.setTagData(to: Data("Tag".utf8), forItemWithID: id)
		try itemMetadataManager.setFavoriteRank(to: 42, forItemWithID: id)
		if try itemMetadataManager.getCachedMetadata(for: id)?.type == .file {
			try database.write { db in
				try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: id, localLastModifiedDate: Date(), localURL: URL(fileURLWithPath: "/\(id)")).insert(db)
			}
		}
	}

	private func assertDecorated(_ id: Int64, name: String, database: DatabaseWriter, file: StaticString = #filePath, line: UInt = #line) throws {
		let row = try XCTUnwrap(ItemMetadataDBManager(database: database).getCachedMetadata(for: id), file: file, line: line)
		XCTAssertEqual(name, row.name, file: file, line: line)
		XCTAssertEqual(Data("Tag".utf8), row.tagData, file: file, line: line)
		XCTAssertEqual(42, row.favoriteRank, file: file, line: line)
		if row.type == .file {
			let cachedFileURL = try database.read { try LocalCachedFileInfo.fetchOne($0, key: id)?.localURL }
			XCTAssertEqual(URL(fileURLWithPath: "/\(id)"), cachedFileURL, file: file, line: line)
		}
	}

	private func admitRename(ofItemWithID id: Int64, to newName: String, in fixture: OverlappingListingsFixture, with reparentTaskManager: ReparentTaskManager) throws -> ReparentTaskRecord {
		let itemMetadata = try XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: id))
		return try reparentTaskManager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/\(itemMetadata.name)"), targetCloudPath: CloudPath("/\(newName)"), newParentID: itemMetadata.parentID, newName: newName).taskRecord
	}

	/// A root folder in a real database, next to a cloud that answers with one array of names per page.
	@MainActor
	private struct OverlappingListingsFixture {
		let database: DatabaseQueue
		let itemMetadataManager: ItemMetadataDBManager
		let root: ItemMetadata
		let cloud = OSAllocatedUnfairLock(initialState: [[String]()])
		let taskExecutor: ItemEnumerationTaskExecutor

		init(test: ItemEnumerationTaskTests) throws {
			self.database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			self.itemMetadataManager = ItemMetadataDBManager(database: database)
			self.root = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue))
			let provider = CloudProviderErrorMock()
			let cloud = cloud
			provider.fetchItemListResponse = { cloudPath, pageToken in
				let pages = cloud.withLock { $0 }
				let index = try pageToken.map { try XCTUnwrap(Int($0)) } ?? 0
				let items = pages[index].map { CloudItemMetadata(name: $0, cloudPath: cloudPath.appendingPathComponent($0), itemType: .file, lastModifiedDate: nil, size: nil) }
				return CloudItemList(items: items, nextPageToken: index + 1 < pages.count ? "\(index + 1)" : nil)
			}
			self.taskExecutor = try test.createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))
		}

		func cacheFile(named name: String) throws -> Int64 {
			let itemMetadata = ItemMetadata(name: name, type: .file, size: nil, parentID: root.id!, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			try itemMetadataManager.cacheMetadata(itemMetadata)
			return try XCTUnwrap(itemMetadata.id)
		}
	}

	func testCleanUpGoesThroughEveryBatchOfFlaggedRows() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let files = (1 ... 1100).map { ItemMetadata(name: "File \($0)", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		try itemMetadataManager.cacheMetadata(files)
		let keptFiles = [files[0], files[499], files[500], files[1099]]
		for file in keptFiles {
			try database.insertUploadTaskRecord(for: file)
		}
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

		try createCleanUpExecutor(database: database, reportingTo: OSAllocatedUnfairLock(initialState: [])).cleanUpNoLongerInTheCloudExistingItems(insideParentID: rootID)

		XCTAssertEqual(keptFiles.map(\.id), try itemMetadataManager.getVisibleCachedMetadata(withParentID: rootID).map(\.id))
	}

	func testCleanUpRemovesVanishedFilesInOneCommitPerBatch() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		try itemMetadataManager.cacheMetadata((1 ... 1100).map { ItemMetadata(name: "File \($0)", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) })
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let commitCounter = DeletionCommitCounter()
		database.add(transactionObserver: commitCounter)

		try createCleanUpExecutor(database: database, reportingTo: OSAllocatedUnfairLock(initialState: [])).cleanUpNoLongerInTheCloudExistingItems(insideParentID: rootID)

		XCTAssertEqual(0, try itemMetadataManager.getVisibleCachedMetadata(withParentID: rootID).count)
		XCTAssertEqual(3, commitCounter.commitCount)
	}

	/// Counts the commits that removed item rows.
	private final class DeletionCommitCounter: TransactionObserver {
		private(set) var commitCount = 0
		private var hasDeletion = false

		func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
			guard case .delete(tableName: ItemMetadata.databaseTableName) = eventKind else {
				return false
			}
			return true
		}

		func databaseDidChange(with event: DatabaseEvent) {
			hasDeletion = true
		}

		func databaseDidCommit(_ db: Database) {
			if hasDeletion {
				commitCount += 1
			}
			hasDeletion = false
		}

		func databaseDidRollback(_ db: Database) {
			hasDeletion = false
		}
	}

	// MARK: Lost Folders

	func testLostFolderIsListedReadOnlyByEveryListing() async throws {
		let fixture = try LostFolderFixture(test: self)

		for listing in ["first listing", "next listing"] {
			let items = try await fixture.list(rootID)

			XCTAssertEqual([fixture.folderID], items.map(\.metadata.id), listing)
			let folderItem = try XCTUnwrap(items.first)
			XCTAssertNotNil(folderItem.uploadingError, listing)
			XCTAssertEqual([.allowsReading, .allowsDeleting], PermissionProviderImpl().getPermissions(for: folderItem.metadata, at: .test), listing)
		}
	}

	func testContentsOfALostFolderAreListedWithoutAskingTheCloud() async throws {
		let fixture = try LostFolderFixture(test: self)
		let package = ItemMetadata(name: "Package", type: .folder, size: nil, parentID: fixture.folderID, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try fixture.itemMetadataManager.cacheMetadata(package)
		let packageID = try XCTUnwrap(package.id)
		let importedID = try fixture.importFile(named: "Imported", parentID: packageID)
		_ = try await fixture.list(rootID)
		fixture.requests.withLock { $0.removeAll() }

		for (id, contents) in [(fixture.folderID, [fixture.subfolderID, packageID]), (fixture.subfolderID, [fixture.fileID]), (fixture.fileID, [fixture.fileID]), (packageID, [importedID]), (importedID, [importedID])] {
			let items = try await fixture.list(id)
			XCTAssertEqual(contents, items.map(\.metadata.id))
		}
		await XCTAssertThrowsAsyncError(try await fixture.list(fixture.folderID, pageToken: cloudPageToken("2"))) { error in
			XCTAssertEqual(.pageTokenInvalid, error as? CloudProviderError)
		}

		XCTAssertEqual([], fixture.requests.withLock { $0 })
		let packageRow = try XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: packageID))
		XCTAssertFalse(packageRow.isGoneFromTheCloud)
	}

	/// The answer belongs to another folder or an earlier state by then.
	func testAnswerForAFolderThatIsFoundLostMeanwhileIsNotStored() async throws {
		for requestFails in [false, true] {
			for (listsFile, pageToken) in try [(false, nil), (false, cloudPageToken("2")), (true, nil)] as [(Bool, String?)] {
				let fixture = try LostFolderFixture(test: self)
				let id = listsFile ? fixture.fileID : fixture.folderID
				let vanishedFile = file("Vanished")
				fixture.cloud.withLock { $0["/Folder"] = [vanishedFile] }
				fixture.onNextRequest {
					_ = try await fixture.list(NSFileProviderItemIdentifier.rootContainerDatabaseValue)
					if requestFails {
						throw CloudProviderError.itemNotFound
					}
				}

				if pageToken == nil {
					let items = try await fixture.list(id)
					XCTAssertEqual([listsFile ? fixture.fileID : fixture.subfolderID], items.map(\.metadata.id))
					XCTAssertNil(items.first?.metadata.size, "The answer's size")
				} else {
					await XCTAssertThrowsAsyncError(try await fixture.list(id, pageToken: pageToken)) { error in
						XCTAssertEqual(.pageTokenInvalid, error as? CloudProviderError)
					}
				}

				XCTAssert(try fixture.isMarked(fixture.folderID))
				XCTAssertEqual([fixture.subfolderID], try fixture.itemMetadataManager.getVisibleCachedMetadata(withParentID: fixture.folderID).map(\.id))
				XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: fixture.fileID)?.size, "The answer's size")
			}
		}
	}

	/// The deletion can wait for an upload in the folder.
	func testLostFolderWhoseDeletionIsPendingStaysHidden() async throws {
		let fixture = try LostFolderFixture(test: self)
		_ = try await fixture.list(rootID)
		let folder = try XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: fixture.folderID))
		let deletionTaskManager = createDeletionTaskManager(database: fixture.database)
		_ = try deletionTaskManager.createTask(for: folder, cloudPath: CloudPath("/Folder"))

		let items = try await fixture.list(rootID)

		XCTAssertEqual([], items)
		XCTAssert(try fixture.isMarked(fixture.folderID))
	}

	func testFolderThatIsRemovedDuringItsListingIsNotFound() async throws {
		for pageToken in try [nil, cloudPageToken("2")] {
			let fixture = try LostFolderFixture(test: self, hasFailedUpload: false)
			let vanishedFile = file("Vanished")
			fixture.cloud.withLock { $0["/Folder"] = [vanishedFile] }
			fixture.onNextRequest {
				_ = try await fixture.list(NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			}

			await XCTAssertThrowsAsyncError(try await fixture.list(fixture.folderID, pageToken: pageToken)) { error in
				XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
			}
		}
	}

	func testFolderThatIsLostAndDeletedDuringItsListingStaysHidden() async throws {
		let fixture = try LostFolderFixture(test: self)
		let deletionTaskManager = createDeletionTaskManager(database: fixture.database)
		fixture.onNextRequest {
			_ = try await fixture.list(NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			_ = try deletionTaskManager.createTask(for: XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: fixture.folderID)), cloudPath: CloudPath("/Folder"))
			throw CloudProviderError.itemNotFound
		}

		await XCTAssertThrowsAsyncError(try await fixture.list(fixture.folderID)) { error in
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
		}

		XCTAssert(try fixture.isMarked(fixture.folderID))
	}

	func testFolderThatTheCloudListsAgainIsNormal() async throws {
		for name in ["Folder", "FOLDER"] {
			let fixture = try LostFolderFixture(test: self)
			_ = try await fixture.list(rootID)
			XCTAssertEqual([[fixture.folderID, fixture.subfolderID]], fixture.changedFolderIDs.withLock { $0 })
			fixture.cloud.withLock { $0["/"] = [CloudItemMetadata(name: name, cloudPath: CloudPath("/\(name)"), itemType: .folder, lastModifiedDate: nil, size: nil)] }

			let items = try await fixture.list(rootID)

			XCTAssertEqual([fixture.folderID], items.map(\.metadata.id))
			XCTAssertEqual([name], items.map(\.filename))
			XCTAssertNil(items.first?.uploadingError)
			XCTAssertFalse(try fixture.isMarked(fixture.folderID))
			XCTAssertEqual([[fixture.folderID, fixture.subfolderID], [fixture.folderID]], fixture.changedFolderIDs.withLock { $0 })
			XCTAssertEqual(true, try fixture.uploadTaskManager.getTaskRecord(for: fixture.fileID)?.failed(with: .serverUnreachable))
		}
	}

	func testListingWithoutAChangeReportsNoFolder() async throws {
		let fixture = try LostFolderFixture(test: self)
		_ = try await fixture.list(rootID)
		fixture.changedFolderIDs.withLock { $0.removeAll() }

		_ = try await fixture.list(rootID)

		XCTAssertEqual([], fixture.changedFolderIDs.withLock { $0 })
	}

	func testFolderKeptForItsOwnRowOrASaveIsNotReported() async throws {
		let savingFixture = try LostFolderFixture(test: self, hasFailedUpload: false, fileManagerHelper: SavingFileManagerHelper())
		_ = try await savingFixture.list(rootID)
		XCTAssertNotNil(try savingFixture.itemMetadataManager.getCachedMetadata(for: savingFixture.fileID))
		XCTAssertEqual([], savingFixture.changedFolderIDs.withLock { $0 })

		// An earlier version made the folder out of a file.
		let fixture = try LostFolderFixture(test: self, hasFailedUpload: false)
		let folder = try XCTUnwrap(fixture.itemMetadataManager.getCachedMetadata(for: fixture.folderID))
		try fixture.database.insertUploadTaskRecord(for: folder, error: NSFileProviderError(.noSuchItem) as NSError)
		_ = try await fixture.list(rootID)
		XCTAssertFalse(try fixture.isMarked(fixture.folderID))
		XCTAssertEqual([], fixture.changedFolderIDs.withLock { $0 })
	}

	func testOlderListingThatStillContainsTheFolderLeavesItLost() async throws {
		let fixture = try LostFolderFixture(test: self)
		fixture.cloud.withLock { $0["/"] = [CloudItemMetadata(name: "Folder", cloudPath: CloudPath("/Folder"), itemType: .folder, lastModifiedDate: nil, size: nil)] }
		fixture.onNextRequest {
			fixture.cloud.withLock { $0["/"] = [] }
			_ = try await fixture.list(NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		}

		let items = try await fixture.list(rootID)

		XCTAssertEqual([fixture.folderID], items.map(\.metadata.id))
		XCTAssert(try fixture.isMarked(fixture.folderID))
		XCTAssertNotNil(items.first?.uploadingError)
	}

	func testLostFolderGoesOnceNothingInItIsUnsent() async throws {
		let fixture = try LostFolderFixture(test: self)
		_ = try await fixture.list(rootID)
		try fixture.uploadTaskManager.removeTaskRecord(for: fixture.fileID)

		let items = try await fixture.list(rootID)

		XCTAssertEqual([], items)
		for id in [fixture.folderID, fixture.subfolderID, fixture.fileID] {
			XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: id))
		}
	}

	/// An app that still held the evicted file open saved it into the locked vault.
	func testVanishedFileWithASaveThatHasNoEntryStays() async throws {
		let fixture = try LostFolderFixture(test: self, hasFailedUpload: false)
		let evictedID = try cacheItem(named: "Evicted", type: .file, parentID: rootID, in: fixture.itemMetadataManager)
		let savedID = try cacheItem(named: "Saved", type: .file, parentID: rootID, in: fixture.itemMetadataManager)
		for id in [evictedID, savedID, fixture.fileID] {
			try fixture.evictFile(ofItemWithID: id)
		}
		let savedURLs = try [savedID, fixture.fileID].map { try saveItemFile(ofItemWithID: $0) }

		let rootItems = try await fixture.list(rootID)
		let subfolderItems = try await fixture.list(fixture.subfolderID)

		XCTAssertEqual([fixture.folderID, savedID], Set(rootItems.map(\.metadata.id)))
		XCTAssertEqual([fixture.fileID], subfolderItems.map(\.metadata.id))
		XCTAssertNotNil(subfolderItems.first?.uploadingError)
		XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: evictedID))
		for url in savedURLs {
			XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
		}
	}

	func testVanishedFileStaysWhileItsFolderCannotBeRead() async throws {
		let fixture = try LostFolderFixture(test: self, hasFailedUpload: false)
		let evictedID = try cacheItem(named: "Evicted", type: .file, parentID: rootID, in: fixture.itemMetadataManager)
		let unreadableID = try cacheItem(named: "Unreadable", type: .file, parentID: rootID, in: fixture.itemMetadataManager)
		for id in [evictedID, unreadableID] {
			try fixture.evictFile(ofItemWithID: id)
		}
		let folderURL = try saveItemFile(ofItemWithID: unreadableID).deletingLastPathComponent()
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folderURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folderURL.path)
		}

		_ = try await fixture.list(rootID)

		XCTAssertNotNil(try fixture.itemMetadataManager.getCachedMetadata(for: unreadableID))
		XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: evictedID))
	}

	func testVanishedFileWithAnEditUnderAnotherNameStays() async throws {
		let fixture = try LostFolderFixture(test: self, hasFailedUpload: false)
		let id = try cacheItem(named: "New", type: .file, parentID: rootID, in: fixture.itemMetadataManager)
		let url = try saveItemFile(ofItemWithID: id)
		try fixture.trackEdit(at: url, ofItemWithID: id)

		let items = try await fixture.list(rootID)

		XCTAssertEqual([id], items.map(\.metadata.id))
		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	/// At the place that `LocalURLProvider` gives the item's file.
	private func saveItemFile(ofItemWithID id: Int64) throws -> URL {
		let folderURL = tmpDirectory.appendingPathComponent("\(id)", isDirectory: true)
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
		let url = folderURL.appendingPathComponent("File")
		try Data("Edit".utf8).write(to: url)
		return url
	}

	func testVanishedFolderWithAnImportedFileStays() async throws {
		let fixture = try LostFolderFixture(test: self, hasFailedUpload: false)
		let importedID = try fixture.importFile(named: "Imported", parentID: fixture.folderID)

		let rootItems = try await fixture.list(rootID)
		let folderItems = try await fixture.list(fixture.folderID)

		XCTAssertEqual([fixture.folderID], rootItems.map(\.metadata.id))
		XCTAssertEqual([importedID], folderItems.map(\.metadata.id))
		let localURL = try XCTUnwrap(folderItems.first?.localURL)
		XCTAssertEqual("Content", try String(contentsOf: localURL, encoding: .utf8))
	}

	/// @unchecked Sendable: adds no state to `CachedFileManagerHelper`
	private final class SavingFileManagerHelper: CachedFileManagerHelper, @unchecked Sendable {
		init() {
			super.init(fileCoordinatorPurposeIdentifier: "ItemEnumerationTaskTests")
		}

		override func removeItem(at url: URL, check: (URL) throws -> Void) throws {
			try url.saveEdit()
			try super.removeItem(at: url, check: check)
		}
	}

	/// The folder "Folder" with the subfolder "Subfolder" and the downloaded file "File" in it, next to a cloud whose root is empty at first.
	@MainActor
	private struct LostFolderFixture {
		let database: DatabaseQueue
		let itemMetadataManager: ItemMetadataDBManager
		let uploadTaskManager: UploadTaskDBManager
		let folderID: Int64
		let subfolderID: Int64
		let fileID: Int64
		let cloud = OSAllocatedUnfairLock(initialState: ["/": [CloudItemMetadata]()])
		let requests = OSAllocatedUnfairLock(initialState: [String]())
		let changedFolderIDs = OSAllocatedUnfairLock(initialState: [Set<Int64>]())
		private let requestHandler = OSAllocatedUnfairLock<(@Sendable () async throws -> Void)?>(initialState: nil)
		private let taskExecutor: ItemEnumerationTaskExecutor
		private let test: ItemEnumerationTaskTests

		init(test: ItemEnumerationTaskTests, hasFailedUpload: Bool = true, fileManagerHelper: CachedFileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "ItemEnumerationTaskTests")) throws {
			self.test = test
			self.database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			self.itemMetadataManager = ItemMetadataDBManager(database: database)
			self.uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
			self.folderID = try test.cacheItem(named: "Folder", type: .folder, parentID: test.rootID, in: itemMetadataManager)
			self.subfolderID = try test.cacheItem(named: "Subfolder", type: .folder, parentID: folderID, in: itemMetadataManager)
			self.fileID = try test.cacheItem(named: "File", type: .file, parentID: subfolderID, in: itemMetadataManager)
			try test.cacheDownloadedFile(at: test.tmpDirectory.appendingPathComponent(UUID().uuidString), forItemWithID: fileID, database: database)
			if hasFailedUpload {
				_ = try uploadTaskManager.recordFailure(forItemWithID: fileID, savedFileURL: nil, error: NSFileProviderError(.serverUnreachable) as NSError)
			}
			let (cloud, requests, changedFolderIDs, requestHandler) = (cloud, requests, changedFolderIDs, requestHandler)
			let receive: @Sendable (String) async throws -> Void = { request in
				requests.withLock { $0.append(request) }
				let handler = requestHandler.withLock { handler in
					defer { handler = nil }
					return handler
				}
				try await handler?()
			}
			let provider = CloudProviderErrorMock()
			provider.fetchItemListResponse = { cloudPath, _ in
				let items = cloud.withLock { $0[cloudPath.path] }
				try await receive("list \(cloudPath.path)")
				return try CloudItemList(items: XCTUnwrap(items))
			}
			provider.fetchItemMetadataResponse = { cloudPath in
				try await receive("fetch \(cloudPath.path)")
				return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 42)
			}
			self.taskExecutor = try test.createCleanUpExecutor(database: database, provider: provider, fileManagerHelper: fileManagerHelper, reportingTo: OSAllocatedUnfairLock(initialState: []), onFoldersChanged: { ids in
				changedFolderIDs.withLock { $0.append(ids) }
			})
		}

		/// Runs before the next request is answered. The answer holds what the cloud held when the request arrived.
		func onNextRequest(_ handler: @escaping @Sendable () async throws -> Void) {
			requestHandler.withLock { $0 = handler }
		}

		func list(_ id: Int64, pageToken: String? = nil) async throws -> [FileProviderItem] {
			let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
			let task = try ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: id, pageToken: pageToken), itemMetadata: itemMetadata, cloudPath: itemMetadataManager.getCloudPath(for: id))
			return try await taskExecutor.execute(task: task).items
		}

		/// Leaves the item as it is after Clear from Cache.
		func evictFile(ofItemWithID id: Int64) throws {
			try database.write { db in
				try LocalCachedFileInfo.deleteOne(db, key: id)
				try EvictedVersion(correspondingItem: id, name: "File", lastModifiedDate: nil).insert(db)
			}
		}

		func trackEdit(at url: URL, ofItemWithID id: Int64) throws {
			try database.write { try CachedFileDBManager.trackWaitingEdit(at: url, ofItemWithID: id, $0) }
		}

		func isMarked(_ id: Int64) throws -> Bool {
			return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id)).isGoneFromTheCloud
		}

		/// As a package import leaves it until the package's folder exists in the cloud.
		func importFile(named name: String, parentID: Int64) throws -> Int64 {
			let itemMetadata = ItemMetadata(name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
			try itemMetadataManager.cacheMetadata(itemMetadata)
			let id = try XCTUnwrap(itemMetadata.id)
			try test.cacheDownloadedFile(at: test.tmpDirectory.appendingPathComponent(UUID().uuidString), forItemWithID: id, database: database)
			return id
		}
	}

	// MARK: Page Token

	func testListingPageTokenKeepsTheProvidersTokenUnchanged() throws {
		for pageToken in [ListingPageToken.cloud(CloudScan(id: "12345678"), token: "https://example.com/items?$skiptoken=a:b::c"), .cloud(CloudScan(id: "12345678"), token: ""), .cloud(CloudScan(id: "12345678", hasItemLookupFailures: true), token: "a:b"), .cached(afterID: 42)] {
			XCTAssertEqual(pageToken, try ListingPageToken(pageToken.stringValue))
		}
	}

	func testListingPageTokenKeepsWaitingItemsUnchanged() throws {
		let date = Date(timeIntervalSince1970: 1_798_222_333.123456)
		let waitingItems = [
			ItemMetadata(name: "a:b \"quoted\" \\ {n}", type: .file, size: 42, parentID: 1, lastModifiedDate: date, statusCode: .isUploaded, isPlaceholderItem: false),
			ItemMetadata(name: "Cafe\u{301} \u{1F468}\u{200D}\u{1F469} \u{130}", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		].map(WaitingItem.init)
		let pageToken = ListingPageToken.cloud(CloudScan(id: "12345678", waitingItems: waitingItems), token: "https://example.com/items?$skiptoken=a:b::c")

		let readPageToken = try ListingPageToken(pageToken.stringValue)

		XCTAssertEqual(pageToken, readPageToken)
		guard case let .cloud(readScan, _) = readPageToken else {
			XCTFail("Read another kind of page token")
			return
		}
		// Swift compares names as equal that differ in their normalization.
		XCTAssertEqual(waitingItems.map { Array($0.name.unicodeScalars) }, readScan.waitingItems.map { Array($0.name.unicodeScalars) })
	}

	func testUnreadablePageTokenIsInvalid() async throws {
		let provider = CloudProviderErrorMock()
		for pageToken in ["", "Foo", "{}", #"{"cloud":{}}"#, #"{"cached":{"afterID":"x"}}"#] {
			let taskExecutor = createSignInStatusExecutor(provider: provider, signInStatusManager: CloudAccountSignInStatusManagerMock())
			await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: createFolderEnumerationTask(pageToken: pageToken))) { error in
				XCTAssertEqual(.pageTokenInvalid, error as? CloudProviderError, pageToken)
			}
		}
	}

	private func enumerate(_ folderMetadata: ItemMetadata, after previousPage: FileProviderItemList? = nil, with taskExecutor: ItemEnumerationTaskExecutor) async throws -> FileProviderItemList {
		let pageToken = try previousPage.map { try XCTUnwrap($0.nextPageToken) }
		return try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: folderMetadata.id!, pageToken: pageToken), itemMetadata: folderMetadata, cloudPath: CloudPath("/")))
	}

	private func cacheItem(named name: String, type: CloudItemType, parentID: Int64, in itemMetadataManager: ItemMetadataManager) throws -> Int64 {
		let itemMetadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		return try XCTUnwrap(itemMetadata.id)
	}

	private func cacheDownloadedFile(at url: URL, forItemWithID id: Int64, database: DatabaseWriter) throws {
		try Data("Content".utf8).write(to: url)
		try database.write { db in
			try CachedFileDBManager.makeMain(CachedFileDBManager.makeLocalFileInfo(for: id, localURL: url, lastModifiedDate: nil), in: db)
		}
	}

	private func createCleanUpExecutor(database: DatabaseWriter, provider: CloudProvider? = nil, fileManagerHelper: CachedFileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "ItemEnumerationTaskTests"), reportingTo reportedIDs: OSAllocatedUnfairLock<[[Int64]]>, onFoldersChanged: (@Sendable (Set<Int64>) -> Void)? = nil) throws -> ItemEnumerationTaskExecutor {
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirectory))
		return try ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider ?? cloudProviderMock, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), reparentTaskManager: ReparentTaskDBManager(database: database), deletionTaskManager: createDeletionTaskManager(database: database, fileManagerHelper: fileManagerHelper), itemEnumerationTaskManager: itemEnumerationTaskManagerMock, onItemsRemoved: { ids in
			reportedIDs.withLock { $0.append(ids) }
		}, onFoldersChanged: onFoldersChanged)
	}

	private func createDeletionTaskManager(database: DatabaseWriter, fileManagerHelper: CachedFileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "ItemEnumerationTaskTests")) -> DeletionTaskDBManager {
		return DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirectory))
	}

	/// @unchecked Sendable: test double, never touched concurrently
	private final class LookupReportingCachedFileManagerMock: CachedFileManagerMock, @unchecked Sendable {
		var afterLookup: (() -> Void)?
		private(set) var lookedUpIDs = [Int64]()

		override func getIDsOfItemsThatMayHoldUnreportedEdit(among ids: [Int64]) throws -> Set<Int64> {
			lookedUpIDs += ids
			defer { afterLookup?() }
			return try super.getIDsOfItemsThatMayHoldUnreportedEdit(among: ids)
		}
	}

	func testPartialFolderEnumerationMarksMetadataAsMaybeOutdated() async throws {
		let paginatedMockedProvider = CloudProviderPaginationMock()

		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: paginatedMockedProvider, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		let id: Int64 = 2
		let itemMetadata = ItemMetadata(id: 2, name: "TestItem", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cachedMetadata[XCTUnwrap(itemMetadata.id)] = itemMetadata

		let fileProviderItemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertNotNil(fileProviderItemList.nextPageToken)
		XCTAssertEqual(2, fileProviderItemList.items.count)
		XCTAssertEqual(0, fileProviderItemList.items.filter { $0.metadata.id == itemMetadata.id }.count)
		guard let markedAsMaybeOutdatedCachedMetadata = try metadataManagerMock.getCachedMetadata(for: id) else {
			XCTFail("No ItemMetadata for id found")
			return
		}
		XCTAssert(markedAsMaybeOutdatedCachedMetadata.isMaybeOutdated)
	}

	func testFullFolderEnumerationRemovesInvalidatedCachedMetadata() async throws {
		let paginatedMockedProvider = CloudProviderPaginationMock()

		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		// Add some items to the ItemMetadataManager to simulate a previous folder enumeration on the root folder
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 2, name: "OutdatedFile", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false))
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: 3, name: "OutdatedFolder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false))

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: paginatedMockedProvider, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let firstItemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(2, firstItemList.items.count)
		// Check that a next page exists
		let nextPageToken = try XCTUnwrap(firstItemList.nextPageToken)
		// Check that the (possible) old items have been marked as maybe outdated
		XCTAssert(metadataManagerMock.cachedMetadata[2]?.isMaybeOutdated ?? false)
		XCTAssert(metadataManagerMock.cachedMetadata[3]?.isMaybeOutdated ?? false)

		XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))

		let secondEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nextPageToken)
		let secondEnumerationTask = ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))
		let secondItemList = try await taskExecutor.execute(task: secondEnumerationTask)
		XCTAssertEqual(2, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssertEqual(4, secondItemList.items.count)

		// Check that the whole folder has been enumerated
		XCTAssertNil(secondItemList.nextPageToken)

		// Check that the old items has been removed
		XCTAssertEqual(2, metadataManagerMock.removedMetadataID.count)
		XCTAssert(metadataManagerMock.removedMetadataID.contains { $0 == 2 })
		XCTAssert(metadataManagerMock.removedMetadataID.contains { $0 == 3 })
	}

	func testFolderEnumerationDidNotOverwriteReparentTask() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let newCloudPath = CloudPath("/RenamedItem")
		let firstItemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(5, firstItemList.items.count)
		XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
		// Simulate a local rename, i.e. update name, status code and create a reparent task, which renames the item with filename File 1 to RenamedItem
		let item = firstItemList.items[1]
		XCTAssertEqual("File 1", item.filename)
		try reparentTaskManagerMock.reparentTasks[XCTUnwrap(item.metadata.id)] = try ReparentTaskRecord(correspondingItem: XCTUnwrap(item.metadata.id), sourceCloudPath: CloudPath("/").appendingPathComponent(item.metadata.name), targetCloudPath: newCloudPath, oldParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

		try metadataManagerMock.cachedMetadata[XCTUnwrap(item.metadata.id)]?.name = "RenamedItem"
		try metadataManagerMock.cachedMetadata[XCTUnwrap(item.metadata.id)]?.statusCode = .isUploading

		// Enumerate the Root folder again, File 1 has not been renamed in the cloud yet
		let secondEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let secondEnumerationTask = ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))
		let secondItemList = try await taskExecutor.execute(task: secondEnumerationTask)
		XCTAssertEqual(2, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssertEqual(5, secondItemList.items.count)
		// Check that the item has the new name (RenamedItem) and there is no duplicate item with the old name (File 1)
		let renamedItem = secondItemList.items.first(where: { $0.filename == "RenamedItem" })
		let oldItem = secondItemList.items.first(where: { $0.filename == "File 1" })
		XCTAssertNil(oldItem)
		XCTAssertNotNil(renamedItem)
		XCTAssertEqual(ItemStatus.isUploading, renamedItem?.metadata.statusCode)
		XCTAssertEqual(newCloudPath.lastPathComponent, renamedItem?.metadata.name)
	}

	func testFolderEnumerationDidNotOverwriteDeletionTask() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let firstItemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
		XCTAssertEqual(5, firstItemList.items.count)
		XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
		// Simulate a local item deletion, i.e. update the status code and create a deletion task.
		let item = firstItemList.items[1]
		XCTAssertEqual("File 1", item.filename)
		try deletionTaskManagerMock.deletionTasks[XCTUnwrap(item.metadata.id)] = try DeletionTaskRecord(correspondingItem: XCTUnwrap(item.metadata.id), cloudPath: CloudPath("/").appendingPathComponent(item.metadata.name), parentID: item.metadata.parentID, itemType: item.metadata.type)

		try metadataManagerMock.cachedMetadata[XCTUnwrap(item.metadata.id)]?.statusCode = .isUploading
		// Enumerate the Root folder again, File 1 has not been deleted in the cloud yet
		let secondEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let secondEnumerationTask = ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))
		let secondItemList = try await taskExecutor.execute(task: secondEnumerationTask)
		XCTAssertEqual(2, itemEnumerationTaskManagerMock.removedTaskRecords.count)
		// Check that the item is no longer returned in the FileProviderItemList.
		XCTAssertEqual(4, secondItemList.items.count)
		XCTAssertFalse(secondItemList.items.contains(where: { $0.filename == "File 1" }))
	}

	/// A refused move put the item back at its source after its deletion was recorded at the move's target.
	func testFolderListingKeepsRowWhoseDeletionRecordNamesAnotherFolder() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		let firstEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let firstItemList = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: firstEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/")))
		let file = try XCTUnwrap(firstItemList.items.first { $0.filename == "File 1" }?.metadata)
		let moveTarget = try XCTUnwrap(firstItemList.items.first { $0.filename == "Directory 1" }?.metadata)
		try deletionTaskManagerMock.deletionTasks[XCTUnwrap(file.id)] = DeletionTaskRecord(correspondingItem: XCTUnwrap(file.id), cloudPath: CloudPath("/Directory 1/File 1"), parentID: XCTUnwrap(moveTarget.id), itemType: .file)

		let secondEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let secondItemList = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/")))

		XCTAssertFalse(secondItemList.items.contains { $0.filename == "File 1" })
		XCTAssertEqual([file.id], metadataManagerMock.cachedMetadata.values.filter { $0.name == "File 1" }.map(\.id), "The listing replaced the row whose deletion is pending")
	}

	func testFolderListingKeepsCloudItemBesideFailedPlaceholderBeingDeleted() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		let firstEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let firstItemList = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: firstEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/")))
		let cloudFile = try XCTUnwrap(firstItemList.items.first { $0.filename == "File 1" }?.metadata)
		let failedPlaceholder = ItemMetadata(id: 100, name: "File 1", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		metadataManagerMock.cachedMetadata[100] = failedPlaceholder
		_ = try deletionTaskManagerMock.createTask(for: failedPlaceholder, cloudPath: CloudPath("/File 1"))

		let secondEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let secondItemList = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/")))

		XCTAssertEqual([cloudFile.id], secondItemList.items.filter { $0.filename == "File 1" }.map(\.metadata.id), "The cloud item was left out with the placeholder")
		try XCTAssertNotNil(metadataManagerMock.cachedMetadata[XCTUnwrap(cloudFile.id)], "The cleanup removed the cloud item's row")
	}

	func testFolderListingKeepsItemBeingDeletedHiddenAfterRenameOntoItsName() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		let firstEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let firstItemList = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: firstEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/")))
		let deletedFile = try XCTUnwrap(firstItemList.items.first { $0.filename == "File 1" }?.metadata)
		_ = try deletionTaskManagerMock.createTask(for: deletedFile, cloudPath: CloudPath("/File 1"))
		let renamedFile = ItemMetadata(id: 100, name: "File 1", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[100] = renamedFile
		reparentTaskManagerMock.reparentTasks[100] = ReparentTaskRecord(correspondingItem: 100, sourceCloudPath: CloudPath("/Renamed"), targetCloudPath: CloudPath("/File 1"), oldParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

		let secondEnumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		_ = try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: secondEnumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/")))

		let storedRenamedFile = try XCTUnwrap(metadataManagerMock.cachedMetadata[100], "The cleanup removed the renamed row")
		XCTAssertNil(storedRenamedFile.size, "The listing gave the renamed row the metadata of the item being deleted")
	}

	// MARK: Offline Fallback

	func testFolderEnumerationOfflineFallbackWithCachedItems() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, lastEnumeratedAt: Date())
		try metadataManagerMock.cacheMetadata(folderMetadata)

		let child1 = ItemMetadata(id: 3, name: "File 1", type: .file, size: 14, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let child2 = ItemMetadata(id: 4, name: "Directory 1", type: .folder, size: 0, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(child1)
		try metadataManagerMock.cacheMetadata(child2)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(folderMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/").appendingPathComponent(folderMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemListResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(2, itemList.items.count)
		XCTAssertNil(itemList.nextPageToken)
	}

	func testOfflineListComesInPagesWithoutPendingDeletions() async throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let deletionTaskManager = createDeletionTaskManager(database: database)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let files = (1 ... 1200).map { ItemMetadata(name: "File \($0)", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		try itemMetadataManager.cacheMetadata(files)
		for file in files[498 ... 501] {
			_ = try deletionTaskManager.createTask(for: file, cloudPath: CloudPath("/\(file.name)"))
		}
		try itemMetadataManager.setLastEnumeratedAt(Date(), forItemWithID: rootID)
		let root = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: rootID))
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in throw CloudProviderError.noInternetConnection }
		let taskExecutor = try createCleanUpExecutor(database: database, provider: provider, reportingTo: OSAllocatedUnfairLock(initialState: []))

		var pages = [FileProviderItemList]()
		try await pages.append(enumerate(root, with: taskExecutor))
		while let page = pages.last, page.nextPageToken != nil {
			try await pages.append(enumerate(root, after: page, with: taskExecutor))
		}

		XCTAssertEqual([500, 500, 196], pages.map(\.items.count))
		XCTAssertEqual((files[..<498] + files[502...]).map(\.id), pages.flatMap(\.items).map(\.metadata.id))
	}

	func testFolderEnumerationOfflineFallbackWithNoCachedItems() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "EmptyFolder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(folderMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(folderMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/").appendingPathComponent(folderMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemListResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: enumerationTask)) { error in
			guard let cloudProviderError = error as? CloudProviderError, cloudProviderError == .noInternetConnection else {
				XCTFail("Expected noInternetConnection error but got: \(error)")
				return
			}
		}
	}

	func testFolderEnumerationOfflineFallbackWithEmptyEnumeratedFolder() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "EmptyFolder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, lastEnumeratedAt: Date())
		try metadataManagerMock.cacheMetadata(folderMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(folderMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/").appendingPathComponent(folderMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemListResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(0, itemList.items.count)
		XCTAssertNil(itemList.nextPageToken)
	}

	func testFolderEnumerationOfflineFallbackWithPageToken() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(folderMetadata)

		let child1 = ItemMetadata(id: 3, name: "File 1", type: .file, size: 14, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(child1)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(folderMetadata.id), pageToken: cloudPageToken("somePageToken"))
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/").appendingPathComponent(folderMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemListResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: enumerationTask)) { error in
			guard let cloudProviderError = error as? CloudProviderError, cloudProviderError == .noInternetConnection else {
				XCTFail("Expected noInternetConnection error but got: \(error)")
				return
			}
		}
	}

	func testFolderEnumerationOfflineFallbackPreservesCachedFileInfo() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, lastEnumeratedAt: Date())
		try metadataManagerMock.cacheMetadata(folderMetadata)

		let lastModifiedDate = Date(timeIntervalSince1970: 0)
		let child1 = ItemMetadata(id: 3, name: "File 1", type: .file, size: 14, parentID: 2, lastModifiedDate: lastModifiedDate, statusCode: .isUploaded, isPlaceholderItem: false)
		let child2 = ItemMetadata(id: 4, name: "File 2", type: .file, size: 14, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(child1)
		try metadataManagerMock.cacheMetadata(child2)

		let localURL = URL(fileURLWithPath: "/LocalFile 1")
		try cachedFileManagerMock.cacheLocalFileInfo(for: 3, localURL: localURL, lastModifiedDate: lastModifiedDate)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(folderMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/").appendingPathComponent(folderMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemListResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(2, itemList.items.count)
		XCTAssertNil(itemList.nextPageToken)

		let cachedItem = itemList.items.first(where: { $0.metadata.id == 3 })
		XCTAssertNotNil(cachedItem)
		XCTAssert(try XCTUnwrap(cachedItem?.newestVersionLocallyCached))
		XCTAssertEqual(localURL, cachedItem?.localURL)

		let nonCachedItem = itemList.items.first(where: { $0.metadata.id == 4 })
		XCTAssertNotNil(nonCachedItem)
		XCTAssertFalse(try XCTUnwrap(nonCachedItem?.newestVersionLocallyCached))
		XCTAssertNil(nonCachedItem?.localURL)
	}

	// MARK: Placeholder

	/// A package folder whose creation failed holds the only copy of its contents, so it must stay browsable.
	func testPlaceholderFolderEnumerationServesLocalChildrenWithoutAskingTheCloud() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(folderMetadata)

		let child = ItemMetadata(id: 3, name: "File 1", type: .file, size: 14, parentID: 2, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(child)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(folderMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/").appendingPathComponent(folderMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemListResponse = { _, _ in
			XCTFail("Asked the cloud to list a folder that was never created there")
			throw CloudProviderError.itemNotFound
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(["File 1"], itemList.items.map { $0.filename })
		XCTAssertNil(itemList.nextPageToken)
	}

	func testCachedListGoesOnFromTheDatabaseAfterTheFolderWasCreated() async throws {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let children = [
			ItemMetadata(id: 3, name: "File 3", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false),
			ItemMetadata(id: 4, name: "File 4", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		]
		try metadataManagerMock.cacheMetadata([folderMetadata] + children)
		let taskExecutor = createSignInStatusExecutor(provider: CloudProviderErrorMock(), signInStatusManager: CloudAccountSignInStatusManagerMock())
		let task = try ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: 2, pageToken: ListingPageToken.cached(afterID: 3).stringValue), itemMetadata: folderMetadata, cloudPath: CloudPath("/Folder"))

		let page = try await taskExecutor.execute(task: task)

		XCTAssertEqual(["File 4"], page.items.map(\.filename))
	}

	func testPlaceholderFileEnumerationServesTheLocalItemWithoutAskingTheCloud() async throws {
		let fileMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(fileMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(fileMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: fileMetadata, cloudPath: CloudPath("/").appendingPathComponent(fileMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemMetadataResponse = { _ in
			XCTFail("Asked the cloud for a file that was never uploaded there")
			throw CloudProviderError.itemNotFound
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(["File 1"], itemList.items.map { $0.filename })
	}

	/// The initial migration stores the root with the placeholder flag set, but the root always exists in the cloud.
	func testRootEnumerationAsksTheCloudDespiteItsPlaceholderFlag() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootItemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: rootItemMetadata, cloudPath: CloudPath("/"))

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: cloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		let itemList = try await taskExecutor.execute(task: enumerationTask)
		XCTAssertEqual(5, itemList.items.count)
	}

	// MARK: Error Passthrough

	func testFolderEnumerationFailWithSameErrorAsProvider() async throws {
		let cloudPath = CloudPath("/Test")
		let id: Int64 = 2
		let itemMetadata = ItemMetadata(id: id, name: "Test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), pageToken: nil)
		let enumerationTask = ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemListResponse = { _, _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: errorCloudProviderMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: enumerationTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
			XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
			XCTAssertEqual(1, itemEnumerationTaskManagerMock.removedTaskRecords.count)
			XCTAssert(itemEnumerationTaskManagerMock.removedTaskRecords.contains(where: { $0 == enumerationTaskRecord }))
		}
	}

	// MARK: Sign-In Status

	func testFirstFolderPageClearsSignInRequired() async throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: [], nextPageToken: nil) }

		_ = try await createSignInStatusExecutor(provider: provider, signInStatusManager: signInStatusManagerMock).execute(task: createFolderEnumerationTask(pageToken: nil))
		XCTAssertEqual([NSFileProviderDomainIdentifier.test.rawValue], signInStatusManagerMock.clearSignInRequiredForVaultUIDReceivedInvocations)
	}

	func testContinuationPageDoesNotClearSignInRequired() async throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: [], nextPageToken: nil) }

		_ = try await createSignInStatusExecutor(provider: provider, signInStatusManager: signInStatusManagerMock).execute(task: createFolderEnumerationTask(pageToken: cloudPageToken("page2")))
		XCTAssertFalse(signInStatusManagerMock.clearSignInRequiredForVaultUIDCalled)
	}

	func testUnauthorizedListingDoesNotClearSignInRequired() async throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in throw CloudProviderError.unauthorized }

		await XCTAssertThrowsAsyncError(try await createSignInStatusExecutor(provider: provider, signInStatusManager: signInStatusManagerMock).execute(task: createFolderEnumerationTask(pageToken: nil)))
		XCTAssertFalse(signInStatusManagerMock.clearSignInRequiredForVaultUIDCalled)
	}

	func testOfflineFallbackDoesNotClearSignInRequired() async throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		let provider = CloudProviderErrorMock()
		provider.fetchItemListResponse = { _, _ in throw CloudProviderError.noInternetConnection }

		_ = try await createSignInStatusExecutor(provider: provider, signInStatusManager: signInStatusManagerMock).execute(task: createFolderEnumerationTask(pageToken: nil, lastEnumeratedAt: Date()))
		XCTAssertFalse(signInStatusManagerMock.clearSignInRequiredForVaultUIDCalled)
	}

	private func createSignInStatusExecutor(provider: CloudProvider, signInStatusManager: CloudAccountSignInStatusManager) -> ItemEnumerationTaskExecutor {
		return ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, signInStatusManager: signInStatusManager)
	}

	private func cloudPageToken(_ token: String) throws -> String {
		return try ListingPageToken.cloud(CloudScan(id: "12345678"), token: token).stringValue
	}

	private func createFolderEnumerationTask(pageToken: String?, lastEnumeratedAt: Date? = nil) throws -> ItemEnumerationTask {
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, lastEnumeratedAt: lastEnumeratedAt)
		try metadataManagerMock.cacheMetadata(folderMetadata)
		let enumerationTaskRecord = try ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(folderMetadata.id), pageToken: pageToken)
		return ItemEnumerationTask(taskRecord: enumerationTaskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/Folder"))
	}
}

extension FileProviderItem {
	override open func isEqual(_ object: Any?) -> Bool {
		let other = object as? FileProviderItem
		return filename == other?.filename && itemIdentifier == other?.itemIdentifier && parentItemIdentifier == other?.parentItemIdentifier && typeIdentifier == other?.typeIdentifier && capabilities == other?.capabilities && documentSize == other?.documentSize
	}
}
