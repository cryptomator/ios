//
//  WorkflowSignInStatusTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

/**
 Only folder listings and downloads mark the account. S3 also reports a policy that refuses a single object as unauthorized, which signing in again can't fix, thus writes and a file's metadata check don't mark.
 */
class WorkflowSignInStatusTests: CloudTaskExecutorTestCase {
	var provider: CloudProviderErrorMock!
	var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!
	var workflowFactory: WorkflowFactory!
	let providerReached = OSAllocatedUnfairLock(initialState: false)
	let relistedFolderIDs = OSAllocatedUnfairLock(initialState: [Int64]())

	override func setUp() async throws {
		try await super.setUp()
		provider = CloudProviderErrorMock()
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		workflowFactory = WorkflowFactory(provider: provider,
		                                  uploadTaskManager: uploadTaskManagerMock,
		                                  cachedFileManager: cachedFileManagerMock,
		                                  itemMetadataManager: metadataManagerMock,
		                                  reparentTaskManager: reparentTaskManagerMock,
		                                  deletionTaskManager: deletionTaskManagerMock,
		                                  downloadTaskManager: downloadTaskManagerMock,
		                                  maxParallelUploads: 1,
		                                  maxParallelDownloads: 1,
		                                  domainIdentifier: .test,
		                                  moveLeftoverLock: nil,
		                                  signInStatusManager: signInStatusManagerMock,
		                                  onServerKeyChanged: { [relistedFolderIDs] id in relistedFolderIDs.withLock { $0.append(id) } })
	}

	func testRefusedListingMarksAccount() async throws {
		provider.fetchItemListResponse = { [providerReached] _, _ in
			providerReached.withLock { $0 = true }
			throw CloudProviderError.unauthorized
		}
		let folderMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(folderMetadata)
		let taskRecord = ItemEnumerationTaskRecord(correspondingItem: 2, pageToken: nil)

		await XCTAssertThrowsAsyncError(try await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: ItemEnumerationTask(taskRecord: taskRecord, itemMetadata: folderMetadata, cloudPath: CloudPath("/Folder")))))
		assertMarked()
	}

	func testRefusedFileMetadataCheckReportsUnreadableFileWithoutMarkingAccount() async throws {
		provider.fetchItemMetadataResponse = { [providerReached] _ in
			providerReached.withLock { $0 = true }
			throw CloudProviderError.unauthorized
		}
		let fileMetadata = ItemMetadata(id: 2, name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(fileMetadata)
		let taskRecord = ItemEnumerationTaskRecord(correspondingItem: 2, pageToken: nil)

		await XCTAssertThrowsAsyncError(try await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: ItemEnumerationTask(taskRecord: taskRecord, itemMetadata: fileMetadata, cloudPath: CloudPath("/File"))))) { error in
			XCTAssertEqual(CocoaError(.fileReadNoPermission), error as? CocoaError)
		}
		assertNotMarked()
	}

	func testRefusedDownloadMarksAccount() async {
		provider.downloadFileResponse = { [providerReached] _, _ in
			providerReached.withLock { $0 = true }
			throw CloudProviderError.unauthorized
		}
		let itemMetadata = ItemMetadata(id: 2, name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let taskRecord = DownloadTaskRecord(correspondingItem: 2, localURL: tmpDirectory.appendingPathComponent("File", isDirectory: false))

		await XCTAssertThrowsAsyncError(try await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: DownloadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: CloudPath("/File"), onURLSessionTaskCreation: nil), onFinish: { _ in })))
		assertMarked()
	}

	func testRefusedDeletionDoesNotMarkAccount() async {
		provider.deleteFolderResponse = { [providerReached] _ in
			providerReached.withLock { $0 = true }
			throw CloudProviderError.unauthorized
		}
		let itemMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata

		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: deletionTaskManagerMock.createTask(for: itemMetadata, cloudPath: CloudPath("/Folder"))))
		assertNotMarked()
	}

	func testRefusedMoveDoesNotMarkAccount() async {
		provider.moveFileResponse = { [providerReached] _, _ in
			providerReached.withLock { $0 = true }
			throw CloudProviderError.unauthorized
		}
		let itemMetadata = ItemMetadata(id: 2, name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		cacheRoot()
		metadataManagerMock.cachedMetadata[2] = itemMetadata

		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: admitRename(of: itemMetadata)))
		assertNotMarked()
	}

	func testRefusedFolderCreationDoesNotMarkAccount() async {
		provider.createFolderResponse = { [providerReached] _ in
			providerReached.withLock { $0 = true }
			throw CloudProviderError.unauthorized
		}
		let itemMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		metadataManagerMock.cachedMetadata[2] = itemMetadata

		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: FolderCreationTask(itemMetadata: itemMetadata, cloudPath: CloudPath("/Folder"))))
		assertNotMarked()
	}

	func testRefusedUploadDoesNotMarkAccount() async throws {
		provider.uploadFileResponse = { [providerReached] _, _, _ in
			providerReached.withLock { $0 = true }
			throw CloudProviderError.unauthorized
		}
		let localURL = tmpDirectory.appendingPathComponent("2", isDirectory: false)
		try Data().write(to: localURL)
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)
		let itemMetadata = ItemMetadata(id: 2, name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let taskRecord = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)

		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: UploadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: CloudPath("/File"), onURLSessionTaskCreation: nil)))
		assertNotMarked()
	}

	/// The new key can first show up in any operation.
	func testChangedServerKeyIsMarkedByEveryOperation() async {
		provider.moveFileResponse = { _, _ in throw serverKeyChangedErrorMock }
		provider.createFolderResponse = { _ in throw serverKeyChangedErrorMock }
		provider.deleteFolderResponse = { _ in throw serverKeyChangedErrorMock }
		provider.fetchItemListResponse = { _, _ in throw serverKeyChangedErrorMock }
		provider.downloadFileResponse = { _, _ in throw serverKeyChangedErrorMock }
		let itemMetadata = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let fileMetadata = ItemMetadata(id: 3, name: "File", type: .file, size: nil, parentID: itemMetadata.parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[3] = fileMetadata
		let newFolderMetadata = ItemMetadata(id: 4, name: "New Folder", type: .folder, size: nil, parentID: itemMetadata.parentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		metadataManagerMock.cachedMetadata[4] = newFolderMetadata
		cacheRoot()

		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: admitRename(of: fileMetadata)))
		XCTAssertEqual(1, signInStatusManagerMock.markServerKeyChangedForVaultUIDReceivedInvocations.count, "move")
		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: 2, pageToken: nil), itemMetadata: itemMetadata, cloudPath: CloudPath("/Folder"))))
		XCTAssertEqual(2, signInStatusManagerMock.markServerKeyChangedForVaultUIDReceivedInvocations.count, "listing")
		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: FolderCreationTask(itemMetadata: newFolderMetadata, cloudPath: CloudPath("/New Folder"))))
		XCTAssertEqual(3, signInStatusManagerMock.markServerKeyChangedForVaultUIDReceivedInvocations.count, "creation")
		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: deletionTaskManagerMock.createTask(for: itemMetadata, cloudPath: CloudPath("/Folder"))))
		XCTAssertEqual(4, signInStatusManagerMock.markServerKeyChangedForVaultUIDReceivedInvocations.count, "deletion")
		let downloadRecord = DownloadTaskRecord(correspondingItem: 3, localURL: tmpDirectory.appendingPathComponent("File", isDirectory: false))
		_ = try? await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: DownloadTask(taskRecord: downloadRecord, itemMetadata: fileMetadata, cloudPath: CloudPath("/File"), onURLSessionTaskCreation: nil), onFinish: { _ in }))
		XCTAssertEqual(5, signInStatusManagerMock.markServerKeyChangedForVaultUIDReceivedInvocations.count, "download")
		XCTAssertEqual([], relistedFolderIDs.withLock { $0 })
	}

	/// The listing names the reason in Files. It meets the same key, so another one for every upload would never end.
	func testOnlyTheFirstUploadThatMeetsAChangedServerKeyListsItsFolderAgain() async throws {
		provider.uploadFileResponse = { _, _, _ in throw serverKeyChangedErrorMock }
		provider.fetchItemMetadataResponse = { _ in throw CloudProviderError.itemNotFound }
		let localURL = tmpDirectory.appendingPathComponent("2", isDirectory: false)
		try Data().write(to: localURL)
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)
		let itemMetadata = ItemMetadata(id: 2, name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		metadataManagerMock.cachedMetadata[2] = itemMetadata

		for isNewMarker in [true, false] {
			signInStatusManagerMock.markServerKeyChangedForVaultUIDReturnValue = isNewMarker
			let task = UploadTask(taskRecord: UploadTaskRecord(correspondingItem: 2), itemMetadata: itemMetadata, cloudPath: CloudPath("/File"), onURLSessionTaskCreation: nil)
			_ = try await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: task))
		}

		XCTAssertEqual([itemMetadata.parentID], relistedFolderIDs.withLock { $0 })
		XCTAssertEqual([NSFileProviderError(.serverUnreachable) as NSError, NSFileProviderError(.serverUnreachable) as NSError], uploadTaskManagerMock.recordFailureReceivedInvocations.map(\.error), "The upload would not be tried again once the key is trusted")
	}

	/// The target folder of a move needs a row.
	private func cacheRoot() {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		metadataManagerMock.cachedMetadata[rootID] = ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
	}

	private func admitRename(of itemMetadata: ItemMetadata) throws -> ReparentTask {
		return try reparentTaskManagerMock.admitMove(itemMetadata, sourceCloudPath: CloudPath("/File"), targetCloudPath: CloudPath("/Renamed"), newParentID: itemMetadata.parentID, newName: "Renamed")
	}

	private func assertMarked(file: StaticString = #filePath, line: UInt = #line) {
		XCTAssert(providerReached.withLock { $0 }, "The workflow never reached the cloud provider", file: file, line: line)
		XCTAssertEqual([NSFileProviderDomainIdentifier.test.rawValue], signInStatusManagerMock.markSignInRequiredForVaultUIDReceivedInvocations, file: file, line: line)
	}

	private func assertNotMarked(file: StaticString = #filePath, line: UInt = #line) {
		XCTAssert(providerReached.withLock { $0 }, "The workflow never reached the cloud provider", file: file, line: line)
		XCTAssertFalse(signInStatusManagerMock.markSignInRequiredForVaultUIDCalled, file: file, line: line)
	}
}
