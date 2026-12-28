//
//  FileProviderAdapterRecoverUploadsTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import Foundation
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderAdapterRecoverUploadsTests: FileProviderAdapterTestCase {
	let itemID: Int64 = 2

	func testRecoverStuckUploads_noActiveUploads() {
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = []
		uploadTaskManagerMock.getRetryableUploadTaskRecordsReturnValue = []

		adapter.recoverStuckUploads()

		XCTAssertEqual(1, uploadTaskManagerMock.getActiveUploadTaskRecordsCallsCount)
		XCTAssertEqual(1, uploadTaskManagerMock.getRetryableUploadTaskRecordsCallsCount)
		XCTAssertFalse(uploadTaskManagerMock.removeTaskRecordForCalled)
	}

	func testRecoverStuckUploads_removesOrphanedTaskRecord() {
		let taskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date())
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = [taskRecord]
		// No metadata exists for this item
		metadataManagerMock.cachedMetadata.removeAll()

		adapter.recoverStuckUploads()

		XCTAssertEqual(1, uploadTaskManagerMock.removeTaskRecordForCallsCount)
		XCTAssertEqual(itemID, uploadTaskManagerMock.removeTaskRecordForReceivedId)
	}

	func testRecoverStuckUploads_marksErrorWhenLocalFileMissing() throws {
		let itemMetadata = ItemMetadata(id: itemID, name: "File.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let taskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date())
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = [taskRecord]
		try cachedFileManagerMock.cacheLocalFileInfo(for: itemID, localURL: tmpDirectory.appendingPathComponent("Missing.txt"), lastModifiedDate: nil)

		adapter.recoverStuckUploads()

		try assertUploadMarkedAsNoSuchItem(itemMetadata)
	}

	func testRecoverStuckUploads_reschedulesWhenLocalFileExists() async throws {
		try cacheStuckUploadWithLocalFile()

		let adapter = createFullyMockedAdapter()
		adapter.recoverStuckUploads()

		XCTAssertEqual([itemID], uploadTaskManagerMock.restartUploadReceivedInvocations.map { $0.taskRecord?.correspondingItem })

		await adapter.awaitWorkflows()
		XCTAssertEqual([itemID], uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationReceivedInvocations.map { $0.uploadTask.correspondingItem })
	}

	/// Without an error code, the task record would go on counting as a running upload and block maintenance mode.
	func testRecoverStuckUploads_marksErrorWhenTheRestartFails() throws {
		let itemMetadata = try cacheStuckUploadWithLocalFile()
		uploadTaskManagerMock.restartUploadThrowableError = MockError.notMocked

		adapter.recoverStuckUploads()

		try assertUploadMarkedAsNoSuchItem(itemMetadata)
	}

	func testRecoverStuckUploads_marksErrorWhenTheCachedFileCannotBeLookedUp() throws {
		let itemMetadata = try cacheStuckUploadWithLocalFile()
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = MockError.notMocked

		adapter.recoverStuckUploads()

		try assertUploadMarkedAsNoSuchItem(itemMetadata)
	}

	func testRecoverStuckUploads_registersAnUnreportedEditWhoseFileCannotBeLookedUp() throws {
		try cacheStuckUploadWithLocalFile()
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = []
		uploadTaskManagerMock.getIDsOfItemsWithUnreportedEditsReturnValue = [itemID]
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = MockError.notMocked

		adapter.recoverStuckUploads()

		XCTAssertEqual(1, uploadTaskManagerMock.restartUploadReceivedInvocations.count)
	}

	func testRecoverStuckUploads_goesOnWhenTheFilesOnDiskCannotBeListed() throws {
		try cacheStuckUploadWithLocalFile()
		cachedFileManagerMock.trackFilesOnDiskThrowableError = MockError.notMocked

		adapter.recoverStuckUploads()

		XCTAssertEqual([itemID], uploadTaskManagerMock.restartUploadReceivedInvocations.map(\.id))
	}

	/// Of the failed uploads, the next recovery retries only those with a connectivity error.
	func testRecoverStuckUploads_keepsAConnectivityErrorWhenTheRestartFails() throws {
		let itemMetadata = try cacheStuckUploadWithLocalFile()
		let serverUnreachableError = NSFileProviderError(.serverUnreachable) as NSError
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = []
		uploadTaskManagerMock.getRetryableUploadTaskRecordsReturnValue = [UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: Date(), uploadErrorCode: serverUnreachableError.code, uploadErrorDomain: serverUnreachableError.domain, uploadStartedAt: Date())]
		var restarts = 0
		uploadTaskManagerMock.restartUploadClosure = { _ in
			restarts += 1
			throw MockError.notMocked
		}

		adapter.recoverStuckUploads()

		XCTAssertEqual(1, restarts)
		XCTAssertEqual([serverUnreachableError], uploadTaskManagerMock.recordFailureReceivedInvocations.map(\.error), "The upload would never be retried again")
		try assertPersisted(itemMetadata, statusCode: .uploadError)
	}

	/// An upload of the adapter from before a lock can finish at any time.
	func testRecoverStuckUploads_leavesAnItemWhoseUploadFinishedMeanwhile() async throws {
		let itemMetadata = try cacheStuckUploadWithLocalFile()
		uploadTaskManagerMock.restartUploadClosure = { _ in
			itemMetadata.statusCode = .isUploaded
			return nil
		}

		adapter.recoverStuckUploads()
		await adapter.awaitWorkflows()

		XCTAssertEqual([itemID], uploadTaskManagerMock.restartUploadReceivedInvocations.map { $0.taskRecord?.correspondingItem })
		XCTAssertFalse(uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationCalled, "Uploaded the file again")
		XCTAssertFalse(uploadTaskManagerMock.recordFailureCalled)
		XCTAssertEqual(.isUploaded, itemMetadata.statusCode)
	}

	func testRecoverStuckUploads_marksErrorWhenTheUploadCannotBeCreated() async throws {
		let itemMetadata = try cacheStuckUploadWithLocalFile()
		uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationClosure = { _, _ in
			throw MockError.notMocked
		}

		adapter.recoverStuckUploads()
		await adapter.awaitWorkflows()

		try assertUploadMarkedAsNoSuchItem(itemMetadata)
	}

	/// Called inside `FileProviderAdapterManager`'s `queue.sync`, so hopping to main synchronously would deadlock the extension.
	func testRecoverStuckUploadsReturnsWhileMainThreadIsBlocked() async throws {
		try cacheStuckUploadWithLocalFile()
		let adapter = createFullyMockedAdapter()

		XCTAssertEqual(.success, recoverStuckUploadsOnBackgroundThreadBlockingMain(adapter), "recoverStuckUploads did not return while the main thread was blocked")

		XCTAssertEqual(1, uploadTaskManagerMock.getActiveUploadTaskRecordsCallsCount)
		XCTAssertEqual([itemID], uploadTaskManagerMock.restartUploadReceivedInvocations.map { $0.taskRecord?.correspondingItem })
		XCTAssertFalse(uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationCalled, "Created the upload workflow off the main actor")

		await adapter.awaitWorkflows()
		XCTAssertEqual([itemID], uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationReceivedInvocations.map { $0.uploadTask.correspondingItem })
	}

	// MARK: - Connectivity-Failed Upload Retry

	func testRecoverStuckUploads_retriesConnectivityFailedUploads() async throws {
		let itemMetadata = ItemMetadata(id: itemID, name: "OfflineFile.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		// Create a local file
		let localURL = tmpDirectory.appendingPathComponent("OfflineFile.txt")
		try "OfflineContent".write(to: localURL, atomically: true, encoding: .utf8)
		try cachedFileManagerMock.cacheLocalFileInfo(for: itemID, localURL: localURL, lastModifiedDate: Date())

		let serverUnreachableError = NSFileProviderError(.serverUnreachable) as NSError
		let taskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: Date(), uploadErrorCode: serverUnreachableError.code, uploadErrorDomain: serverUnreachableError.domain, uploadStartedAt: Date())
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = []
		uploadTaskManagerMock.getRetryableUploadTaskRecordsReturnValue = [taskRecord]

		let adapter = createFullyMockedAdapter()
		adapter.recoverStuckUploads()

		XCTAssertEqual([itemID], uploadTaskManagerMock.restartUploadReceivedInvocations.map { $0.taskRecord?.correspondingItem })

		await adapter.awaitWorkflows()
		XCTAssertEqual([itemID], uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationReceivedInvocations.map { $0.uploadTask.correspondingItem })
	}

	func testRecoverStuckUploads_noRetryableUploads() {
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = []
		uploadTaskManagerMock.getRetryableUploadTaskRecordsReturnValue = []

		adapter.recoverStuckUploads()

		XCTAssertEqual(1, uploadTaskManagerMock.getActiveUploadTaskRecordsCallsCount)
		XCTAssertEqual(1, uploadTaskManagerMock.getRetryableUploadTaskRecordsCallsCount)
		XCTAssert(uploadTaskManagerMock.restartUploadReceivedInvocations.isEmpty)
	}

	func testRecoverStuckUploads_removesOrphanedRetryableTaskRecord() {
		let serverUnreachableError = NSFileProviderError(.serverUnreachable) as NSError
		let taskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: Date(), uploadErrorCode: serverUnreachableError.code, uploadErrorDomain: serverUnreachableError.domain, uploadStartedAt: Date())
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = []
		uploadTaskManagerMock.getRetryableUploadTaskRecordsReturnValue = [taskRecord]
		// No metadata exists for this item
		metadataManagerMock.cachedMetadata.removeAll()

		adapter.recoverStuckUploads()

		XCTAssertEqual(1, uploadTaskManagerMock.removeTaskRecordForCallsCount)
		XCTAssertEqual(itemID, uploadTaskManagerMock.removeTaskRecordForReceivedId)
	}

	func testRecoverStuckUploads_marksErrorForRetryableUploadWithMissingLocalFile() throws {
		let itemMetadata = ItemMetadata(id: itemID, name: "OfflineFile.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		// No cached file info exists

		let serverUnreachableError = NSFileProviderError(.serverUnreachable) as NSError
		let taskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: Date(), uploadErrorCode: serverUnreachableError.code, uploadErrorDomain: serverUnreachableError.domain, uploadStartedAt: Date())
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = []
		uploadTaskManagerMock.getRetryableUploadTaskRecordsReturnValue = [taskRecord]

		adapter.recoverStuckUploads()

		// Verify it was marked as noSuchItem error (not serverUnreachable, to prevent infinite retry)
		try assertUploadMarkedAsNoSuchItem(itemMetadata)
	}

	@discardableResult
	private func cacheStuckUploadWithLocalFile() throws -> ItemMetadata {
		let itemMetadata = ItemMetadata(id: itemID, name: "File.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)
		let localURL = tmpDirectory.appendingPathComponent("File.txt")
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		try cachedFileManagerMock.cacheLocalFileInfo(for: itemID, localURL: localURL, lastModifiedDate: Date())
		let taskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date())
		uploadTaskManagerMock.getActiveUploadTaskRecordsReturnValue = [taskRecord]
		return itemMetadata
	}

	private func assertUploadMarkedAsNoSuchItem(_ itemMetadata: ItemMetadata, file: StaticString = #filePath, line: UInt = #line) throws {
		let id = try XCTUnwrap(itemMetadata.id, file: file, line: line)
		let recordedFailure = uploadTaskManagerMock.recordFailureReceivedInvocations.last { $0.id == id }
		XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, recordedFailure?.error, "Left the task record without an error code", file: file, line: line)
		XCTAssertEqual(id, recordedFailure?.taskRecord?.correspondingItem, "Recorded the failure whatever attempt is current by now", file: file, line: line)
		try assertPersisted(itemMetadata, statusCode: .uploadError, file: file, line: line)
	}

	/// Blocking the main thread also keeps the main-confined mocks single-threaded.
	private func recoverStuckUploadsOnBackgroundThreadBlockingMain(_ adapter: FileProviderAdapter) -> DispatchTimeoutResult {
		let returned = DispatchSemaphore(value: 0)
		DispatchQueue.global().async {
			adapter.recoverStuckUploads()
			returned.signal()
		}
		return returned.wait(timeout: .now() + 120)
	}
}
