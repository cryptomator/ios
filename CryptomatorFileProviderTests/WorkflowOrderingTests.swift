//
//  WorkflowOrderingTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 15.10.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import os
import XCTest
@testable import CryptomatorFileProvider

class WorkflowOrderingTests: CloudTaskExecutorTestCase {
	var provider: CloudProviderErrorMock!
	var workflowFactory: WorkflowFactory!
	let scheduler = WorkflowScheduler()
	let events = EventLog()

	override func setUp() async throws {
		try await super.setUp()
		provider = CloudProviderErrorMock()
		workflowFactory = makeWorkflowFactory(moveLeftoverLock: nil)
	}

	private func makeWorkflowFactory(provider: CloudProvider? = nil, moveLeftoverLock: MoveLeftoverLockGeneration?) -> WorkflowFactory {
		return WorkflowFactory(provider: provider ?? self.provider,
		                       uploadTaskManager: uploadTaskManagerMock,
		                       cachedFileManager: cachedFileManagerMock,
		                       itemMetadataManager: metadataManagerMock,
		                       reparentTaskManager: reparentTaskManagerMock,
		                       deletionTaskManager: deletionTaskManagerMock,
		                       downloadTaskManager: downloadTaskManagerMock,
		                       maxParallelUploads: 1,
		                       maxParallelDownloads: 1,
		                       domainIdentifier: .test,
		                       moveLeftoverLock: moveLeftoverLock)
	}

	func testBlockedUploadDoesNotOccupyTheOnlyUploadPermit() async throws {
		let release = OneShotSignal<Void>()
		provider.deleteFolderResponse = { _ in
			try await release.value
			throw CloudProviderError.noInternetConnection
		}
		let unrelatedUploadReached = XCTestExpectation(description: "Unrelated upload reached the provider")
		let blockedUploadReached = XCTestExpectation(description: "Blocked upload reached the provider")
		provider.uploadFileResponse = { [events] _, cloudPath, _ in
			events.append("uploadFile \(cloudPath.path)")
			if cloudPath == CloudPath("/y/g") {
				unrelatedUploadReached.fulfill()
			} else {
				blockedUploadReached.fulfill()
			}
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 0)
		}

		let deletion = try schedule(workflowFactory.createWorkflow(for: makeDeletionTask(id: 2, named: "x")))
		let blockedUpload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 3, named: "f", in: 2)))
		cacheItem(id: 5, named: "y", type: .folder)
		let unrelatedUpload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 4, named: "g", in: 5)))

		await fulfillment(of: [unrelatedUploadReached], timeout: 120.0)
		events.append("release deletion")
		release.fulfill(())
		await fulfillment(of: [blockedUploadReached], timeout: 120.0)

		await XCTAssertThrowsAsyncError(try await deletion.value)
		_ = try await blockedUpload.value
		_ = try await unrelatedUpload.value
		XCTAssertEqual(["uploadFile /y/g", "release deletion", "uploadFile /x/f"], events.entries)
	}

	func testBlockedDownloadDoesNotOccupyTheOnlyDownloadPermit() async throws {
		let release = OneShotSignal<Void>()
		provider.deleteFolderResponse = { _ in
			try await release.value
			throw CloudProviderError.noInternetConnection
		}
		let unrelatedDownloadReached = XCTestExpectation(description: "Unrelated download reached the provider")
		let blockedDownloadReached = XCTestExpectation(description: "Blocked download reached the provider")
		provider.downloadFileResponse = { [events] cloudPath, _ in
			events.append("downloadFile \(cloudPath.path)")
			if cloudPath == CloudPath("/y/g") {
				unrelatedDownloadReached.fulfill()
			} else {
				blockedDownloadReached.fulfill()
			}
			throw CloudProviderError.noInternetConnection
		}

		let deletion = try schedule(workflowFactory.createWorkflow(for: makeDeletionTask(id: 2, named: "x")))
		let blockedDownload = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 3, named: "f", in: 2), onFinish: { _ in }))
		cacheItem(id: 5, named: "y", type: .folder)
		let unrelatedDownload = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 4, named: "g", in: 5), onFinish: { _ in }))

		await fulfillment(of: [unrelatedDownloadReached], timeout: 120.0)
		events.append("release deletion")
		release.fulfill(())
		await fulfillment(of: [blockedDownloadReached], timeout: 120.0)

		await XCTAssertThrowsAsyncError(try await deletion.value)
		_ = await blockedDownload.result
		_ = await unrelatedDownload.result
		XCTAssertEqual(["downloadFile /y/g", "release deletion", "downloadFile /x/f"], events.entries)
	}

	func testUploadBudgetSerializesUnrelatedUploads() async throws {
		let release = OneShotSignal<Void>()
		let firstUploadReached = XCTestExpectation(description: "First upload reached the provider")
		let secondUploadReached = OneShotSignal<Void>()
		let uploadCount = OSAllocatedUnfairLock(initialState: 0)
		provider.uploadFileResponse = { _, cloudPath, _ in
			if uploadCount.withLock({ $0 += 1; return $0 }) == 1 {
				firstUploadReached.fulfill()
				try await release.value
			} else {
				secondUploadReached.fulfill(())
			}
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 0)
		}

		let firstUpload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 2, named: "x")))
		let secondUpload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 3, named: "y")))

		await fulfillment(of: [firstUploadReached], timeout: 120.0)
		await assertStaysBlocked { try await secondUploadReached.value }
		release.fulfill(())

		_ = try await firstUpload.value
		_ = try await secondUpload.value
	}

	func testDownloadBudgetSerializesUnrelatedDownloads() async throws {
		let release = OneShotSignal<Void>()
		let firstDownloadReached = XCTestExpectation(description: "First download reached the provider")
		let secondDownloadReached = OneShotSignal<Void>()
		let downloadCount = OSAllocatedUnfairLock(initialState: 0)
		provider.downloadFileResponse = { _, _ in
			if downloadCount.withLock({ $0 += 1; return $0 }) == 1 {
				firstDownloadReached.fulfill()
				try await release.value
			} else {
				secondDownloadReached.fulfill(())
			}
			throw CloudProviderError.noInternetConnection
		}

		let firstDownload = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 2, named: "x"), onFinish: { _ in }))
		let secondDownload = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 3, named: "y"), onFinish: { _ in }))

		await fulfillment(of: [firstDownloadReached], timeout: 120.0)
		await assertStaysBlocked { try await secondDownloadReached.value }
		release.fulfill(())

		_ = await firstDownload.result
		_ = await secondDownload.result
	}

	func testUploadInFlightDoesNotOccupyTheDownloadBudget() async throws {
		let release = OneShotSignal<Void>()
		let uploadReached = XCTestExpectation(description: "Upload reached the provider")
		provider.uploadFileResponse = { _, cloudPath, _ in
			uploadReached.fulfill()
			try await release.value
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 0)
		}
		let downloadReached = XCTestExpectation(description: "Download reached the provider")
		provider.downloadFileResponse = { _, _ in
			downloadReached.fulfill()
			throw CloudProviderError.noInternetConnection
		}

		let upload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 2, named: "x")))
		await fulfillment(of: [uploadReached], timeout: 120.0)
		let download = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 3, named: "y"), onFinish: { _ in }))

		await fulfillment(of: [downloadReached], timeout: 120.0)
		release.fulfill(())

		_ = try await upload.value
		_ = await download.result
	}

	func testQueuedUploadReadsItsFileSizeOnceItHoldsItsPermit() async throws {
		let release = OneShotSignal<Void>()
		let permitHolderReached = XCTestExpectation(description: "Permit-holding upload reached the provider")
		let queuedUploadReached = OneShotSignal<Void>()
		provider.uploadFileResponse = { localURL, cloudPath, _ in
			if cloudPath == CloudPath("/x") {
				permitHolderReached.fulfill()
				try await release.value
			} else {
				queuedUploadReached.fulfill(())
			}
			let data = try Data(contentsOf: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: data.count)
		}

		let permitHolder = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 2, named: "x")))
		await fulfillment(of: [permitHolderReached], timeout: 120.0)
		let queuedUpload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 3, named: "y")))
		await assertStaysBlocked { try await queuedUploadReached.value }
		let localURL = try XCTUnwrap(cachedFileManagerMock.cachedLocalFileInfo[3]?.localURL)
		try Data("changed while queued".utf8).write(to: localURL)
		release.fulfill(())

		_ = try await permitHolder.value
		let item = try await queuedUpload.value
		XCTAssertNil(item.uploadingError)
		let uploadedSize = uploadTaskManagerMock.finishUploadReceivedInvocations.first { $0.taskRecord.correspondingItem == 3 }?.transfer.uploadedSize
		XCTAssertEqual("changed while queued".utf8.count, uploadedSize, "Read the file's size before the upload held its permit")
		XCTAssertEqual(localURL, cachedFileManagerMock.cachedLocalFileInfo[3]?.localURL)
		XCTAssertTrue(FileManager.default.fileExists(atPath: localURL.path))
	}

	func testFailedDeletionReleasesItsDependents() async throws {
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let uploadReached = XCTestExpectation(description: "Dependent upload reached the provider")
		provider.uploadFileResponse = { _, cloudPath, _ in
			uploadReached.fulfill()
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 0)
		}

		let deletion = try schedule(workflowFactory.createWorkflow(for: makeDeletionTask(id: 2, named: "x")))
		let upload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 3, named: "y", in: 2)))

		await fulfillment(of: [uploadReached], timeout: 120.0)
		await XCTAssertThrowsAsyncError(try await deletion.value)
		_ = try await upload.value
	}

	func testDeletionOfAFolderWaitsForAMoveOutOfAFolderThatIsLeavingIt() async throws {
		cacheItem(id: 2, named: "Old", type: .folder)
		cacheItem(id: 3, named: "New", type: .folder)
		let folder = cacheItem(id: 4, named: "Folder", type: .folder, in: 2)
		let file = cacheItem(id: 5, named: "File", type: .file, in: 4)
		_ = try admitMove(of: folder, from: "/Old/Folder", to: "/New/Folder", in: 3)
		let move = try workflowFactory.createDependency(forMoveOfItemWithID: 5, to: ItemPlace(parentID: file.parentID, name: "Renamed"), changeKind: .move)

		let deletion = try workflowFactory.createDependency(forDeletionOfItemWithID: 2)

		await assertStaysBlocked { try await deletion.awaitPreconditions() }
		move.notifyDependents()
		await assertFinishes { try await deletion.awaitPreconditions() }
	}

	func testNewItemWaitsForTheDeletionOfTheItemThatHadItsName() async throws {
		let release = OneShotSignal<Void>()
		provider.deleteFolderResponse = { _ in
			try await release.value
		}
		let uploadReached = OneShotSignal<Void>()
		provider.uploadFileResponse = { _, cloudPath, _ in
			uploadReached.fulfill(())
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 0)
		}

		let deletion = try schedule(workflowFactory.createWorkflow(for: makeDeletionTask(id: 2, named: "x")))
		let upload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: 3, named: "x")))

		await assertStaysBlocked { try await uploadReached.value }
		release.fulfill(())
		try await deletion.value
		_ = try await upload.value
		await assertFinishes { try await uploadReached.value }
	}

	func testWorkInAFolderRunsWhereTheMoveThatItWaitedForLeftTheFolder() async throws {
		for (moveError, folderPath, uploadID) in [(CloudProviderError.itemAlreadyExists, "/Old", Int64(3)), (nil, "/New", 7)] {
			let events = EventLog()
			provider.moveFolderResponse = { _, _ in
				if let moveError {
					throw moveError
				}
			}
			provider.uploadFileResponse = { _, cloudPath, _ in
				events.append("upload \(cloudPath.path)")
				throw CloudProviderError.noInternetConnection
			}
			provider.downloadFileResponse = { cloudPath, _ in
				events.append("download \(cloudPath.path)")
				throw CloudProviderError.noInternetConnection
			}
			provider.createFolderResponse = { cloudPath in
				events.append("create \(cloudPath.path)")
				throw CloudProviderError.noInternetConnection
			}
			provider.fetchItemListResponse = { cloudPath, _ in
				events.append("list \(cloudPath.path)")
				throw CloudProviderError.noInternetConnection
			}
			provider.deleteFileResponse = { cloudPath in
				events.append("delete \(cloudPath.path)")
				throw CloudProviderError.noInternetConnection
			}
			provider.moveFileResponse = { sourceCloudPath, targetCloudPath in
				events.append("rename \(sourceCloudPath.path) \(targetCloudPath.path)")
			}
			cacheItem(id: rootID, named: "Home", type: .folder)
			let folder = cacheItem(id: 2, named: "Old", type: .folder)
			let deletedFile = cacheItem(id: 6, named: "deleted", type: .file, in: 2)
			let renamedFile = cacheItem(id: 8, named: "file", type: .file, in: 2)

			let move = try schedule(workflowFactory.createWorkflow(for: admitMove(of: folder, from: "/Old", to: "/New", in: rootID)))
			let upload = try schedule(workflowFactory.createWorkflow(for: makeUploadTask(id: uploadID, named: "upload", in: 2)))
			let download = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 4, named: "download", in: 2), onFinish: { _ in }))
			let creation = try schedule(workflowFactory.createWorkflow(for: FolderCreationTask(itemMetadata: cacheItem(id: 5, named: "created", type: .folder, in: 2, statusCode: .isUploading, isPlaceholderItem: true), cloudPath: CloudPath("/New/created"))))
			let listing = try schedule(workflowFactory.createWorkflow(for: ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: 2, pageToken: nil), itemMetadata: folder, cloudPath: CloudPath("/New"))))
			let deletion = try schedule(workflowFactory.createWorkflow(for: deletionTaskManagerMock.createTask(for: deletedFile, cloudPath: CloudPath("/New/deleted"))))
			let rename = try schedule(workflowFactory.createWorkflow(for: admitMove(of: renamedFile, from: "/New/file", to: "/New/renamed", in: 2)))

			_ = try await move.value
			_ = await upload.result
			_ = await download.result
			_ = await creation.result
			_ = await listing.result
			_ = await deletion.result
			_ = try await rename.value
			XCTAssertEqual(["create \(folderPath)/created", "delete \(folderPath)/deleted", "download \(folderPath)/download", "list \(folderPath)", "rename \(folderPath)/file \(folderPath)/renamed", "upload \(folderPath)/upload"], events.entries.sorted())
		}
	}

	func testDownloadBehindTheDeletionOfItsFolderFindsNoItem() async throws {
		provider.deleteFolderResponse = { _ in }

		let deletion = try schedule(workflowFactory.createWorkflow(for: makeDeletionTask(id: 2, named: "x")))
		let download = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 3, named: "f", in: 2), onFinish: { _ in }))

		try await deletion.value
		await XCTAssertThrowsAsyncError(try await download.value) { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, error as NSError)
		}
	}

	func testFinishedBatchLeavesTheLockGraphEmpty() async throws {
		provider.deleteFolderResponse = { _ in
			throw CloudProviderError.noInternetConnection
		}
		provider.downloadFileResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}
		provider.moveFileResponse = { _, _ in }
		cacheItem(id: 2, named: "x", type: .folder)
		let movedMetadata = cacheItem(id: 3, named: "f", type: .file, in: 2)

		let download = try schedule(workflowFactory.createWorkflow(for: makeDownloadTask(id: 4, named: "g", in: 2), onFinish: { _ in }))
		let move = try schedule(workflowFactory.createWorkflow(for: admitMove(of: movedMetadata, from: "/x/f", to: "/f", in: rootID)))
		let deletion = try schedule(workflowFactory.createWorkflow(for: makeDeletionTask(id: 2, named: "x")))
		XCTAssertFalse(workflowFactory.dependencyFactory.holdsNoLocks)

		_ = await download.result
		_ = await move.result
		_ = await deletion.result
		XCTAssert(workflowFactory.dependencyFactory.holdsNoLocks)
	}

	func testFolderDeleteQueuedBehindMoveWithSourceRemainingIsRefused() async throws {
		let vaultProvider = VaultProviderMock()
		vaultProvider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		vaultProvider.responses.cleanupMoveSource = { _ in .unresolved }
		let workflowFactory = makeWorkflowFactory(provider: vaultProvider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: vaultProvider))
		cacheItem(id: 2, named: "x", type: .folder)
		cacheItem(id: 4, named: "y", type: .folder)
		let movedMetadata = cacheItem(id: 3, named: "b", type: .folder, in: 2)

		let move = try schedule(workflowFactory.createWorkflow(for: admitMove(of: movedMetadata, from: "/x/b", to: "/y/b", in: 4)))
		let deletion = try schedule(workflowFactory.createWorkflow(for: makeDeletionTask(id: 2, named: "x")))

		_ = try await move.value
		await XCTAssertThrowsAsyncError(try await deletion.value) { error in
			guard case MoveLeftoverLockError.folderDeletionLocked(name: "x") = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		let entry = try XCTUnwrap(moveLeftoverLockManagerMock.entriesWithReceipts(accountUID: "S3Account", vaultPath: CloudPath("/Vault")).first)
		XCTAssertEqual(VaultProviderMock.receipt(), try JSONDecoder().decode(VaultMoveReceipt.self, from: entry.receipt))
		XCTAssertEqual(VaultProviderMock.receipt(), vaultProvider.cleanedUpReceipts.first)
		XCTAssertFalse(vaultProvider.calls.contains { $0.hasPrefix("deleteFolder") })
	}

	// MARK: - Helpers

	private let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue

	private func schedule<T: Sendable>(_ workflow: Workflow<T>) -> Task<T, Error> {
		return Task {
			try await scheduler.schedule(workflow)
		}
	}

	@discardableResult
	private func cacheItem(id: Int64, named name: String, type: CloudItemType, in parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue, statusCode: ItemStatus = .isUploaded, isPlaceholderItem: Bool = false) -> ItemMetadata {
		let itemMetadata = ItemMetadata(id: id, name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: statusCode, isPlaceholderItem: isPlaceholderItem)
		metadataManagerMock.cachedMetadata[id] = itemMetadata
		return itemMetadata
	}

	private func admitMove(of itemMetadata: ItemMetadata, from sourcePath: String, to targetPath: String, in newParentID: Int64) throws -> ReparentTask {
		let targetCloudPath = CloudPath(targetPath)
		return try reparentTaskManagerMock.admitMove(itemMetadata, sourceCloudPath: CloudPath(sourcePath), targetCloudPath: targetCloudPath, newParentID: newParentID, newName: targetCloudPath.lastPathComponent)
	}

	/// Seeds the folder's row, because a deletion whose row is gone ends without a cloud call.
	private func makeDeletionTask(id: Int64, named name: String) throws -> DeletionTask {
		let itemMetadata = cacheItem(id: id, named: name, type: .folder)
		return try deletionTaskManagerMock.createTask(for: itemMetadata, cloudPath: metadataManagerMock.getCloudPath(for: id))
	}

	private func makeUploadTask(id: Int64, named name: String, in parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue) throws -> UploadTask {
		let localURL = tmpDirectory.appendingPathComponent("\(id)", isDirectory: false)
		try Data().write(to: localURL)
		cachedFileManagerMock.cachedLocalFileInfo[id] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: id, localLastModifiedDate: Date(), localURL: localURL)
		let itemMetadata = cacheItem(id: id, named: name, type: .file, in: parentID, statusCode: .isUploading, isPlaceholderItem: true)
		let taskRecord = UploadTaskRecord(correspondingItem: id, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		return try UploadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: metadataManagerMock.getCloudPath(for: id), onURLSessionTaskCreation: nil)
	}

	private func makeDownloadTask(id: Int64, named name: String, in parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue) throws -> DownloadTask {
		let itemMetadata = cacheItem(id: id, named: name, type: .file, in: parentID)
		let taskRecord = DownloadTaskRecord(correspondingItem: id, localURL: tmpDirectory.appendingPathComponent("\(id)", isDirectory: false))
		return try DownloadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: metadataManagerMock.getCloudPath(for: id), onURLSessionTaskCreation: nil)
	}

	final class EventLog: Sendable {
		private let state = OSAllocatedUnfairLock(initialState: [String]())

		var entries: [String] {
			state.withLock { $0 }
		}

		func append(_ entry: String) {
			state.withLock { $0.append(entry) }
		}
	}
}
