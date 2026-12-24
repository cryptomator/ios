//
//  UploadTaskExecutorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 26.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import os
import XCTest
@testable import CryptomatorFileProvider

class UploadTaskExecutorTests: CloudTaskExecutorTestCase {
	func testUploadFile() async throws {
		let itemID: Int64 = 2
		let localURL = tmpDirectory.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/FileToBeUploaded")
		let progressManagerMock = ProgressManagerTypeMock()
		let itemMetadata = ItemMetadata(id: itemID, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[itemID] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[itemID] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: itemID, localLastModifiedDate: Date(), localURL: localURL)

		let uploadTaskExecutor = createTaskExecutor(provider: cloudProviderMock, progressManager: progressManagerMock)

		let mockedCloudDate = Date(timeIntervalSinceReferenceDate: 0)
		cloudProviderMock.lastModifiedDate[cloudPath.path] = mockedCloudDate
		let uploadTaskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)
		_ = try await uploadTaskExecutor.execute(task: uploadTask)
		XCTAssertEqual(Data("TestContent".utf8), cloudProviderMock.createdFiles["/FileToBeUploaded"])

		try assertPersisted(itemMetadata, statusCode: .isUploaded)
		let finishedUpload = try XCTUnwrap(uploadTaskManagerMock.finishUploadReceivedInvocations.first)
		XCTAssertEqual(1, uploadTaskManagerMock.finishUploadReceivedInvocations.count)
		XCTAssertEqual(11, finishedUpload.uploadedSize)
		XCTAssertEqual(mockedCloudDate, finishedUpload.cloudItemMetadata.lastModifiedDate)

		let cachedFileInfo = cachedFileManagerMock.cachedLocalFileInfo[itemID]
		let lastModifiedDate = cachedFileInfo?.lastModifiedDate
		XCTAssertNotNil(lastModifiedDate)
		XCTAssertEqual(cloudProviderMock.lastModifiedDate[cloudPath.path], lastModifiedDate)

		// Verify that the corresponding upload progress has been saved
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID), progressManagerMock.saveProgressForReceivedArguments?.itemIdentifier)
		XCTAssertEqual(1, progressManagerMock.saveProgressForCallsCount)
	}

	func testUploadFileForwardsTaskCreationHookToProvider() async throws {
		let localURL = tmpDirectory.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/FileToBeUploaded")
		let itemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.uploadFileResponse = { _, cloudPath, _ in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 11)
		}

		let uploadTaskExecutor = createTaskExecutor(provider: errorCloudProviderMock)

		let hookInvoked = XCTestExpectation(description: "Task creation hook invoked")
		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: { _ in
			hookInvoked.fulfill()
		})

		_ = try await uploadTaskExecutor.execute(task: uploadTask)
		let receivedHook = try XCTUnwrap(errorCloudProviderMock.uploadFileReceivedOnTaskCreation)
		try await receivedHook(URLSession.shared.uploadTask(with: URLRequest(url: XCTUnwrap(URL(string: "https://example.com/"))), from: Data()))
		await fulfillment(of: [hookInvoked], timeout: 120.0)
	}

	func testUploadFileFailForMissingLocalCachedFileInfo() async throws {
		let localURL = tmpDirectory.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/FileToBeUploaded")
		let itemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata

		let mockedCloudDate = Date(timeIntervalSinceReferenceDate: 0)
		cloudProviderMock.lastModifiedDate[cloudPath.path] = mockedCloudDate

		let uploadTaskExecutor = createTaskExecutor(provider: cloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await uploadTaskExecutor.execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: NSFileProviderError(.noSuchItem)._nsError, itemMetadata: itemMetadata, localURL: nil)
	}

	func testUploadFileFailForFailingLocalCachedFileInfoLookup() async throws {
		let cloudPath = CloudPath("/FileToBeUploaded")
		let itemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = CloudTaskTestError.correctPassthrough

		let uploadTaskExecutor = createTaskExecutor(provider: cloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await uploadTaskExecutor.execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: CloudTaskTestError.correctPassthrough as NSError, itemMetadata: itemMetadata, localURL: nil)
	}

	func testUploadFileFailForMissingLocalFile() async throws {
		let localURL = tmpDirectory.appendingPathComponent("MissingFile", isDirectory: false)
		let cloudPath = CloudPath("/MissingFile")
		let itemMetadata = ItemMetadata(id: 2, name: "MissingFile", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let uploadTaskExecutor = createTaskExecutor(provider: cloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await uploadTaskExecutor.execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: NSFileProviderError(.noSuchItem)._nsError, itemMetadata: itemMetadata, localURL: localURL)
	}

	func testUploadFileFailForUnreadableLocalFile() async throws {
		let directoryURL = tmpDirectory.appendingPathComponent("Unreadable", isDirectory: true)
		try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)
		let localURL = directoryURL.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directoryURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directoryURL.path)
		}
		let cloudPath = CloudPath("/FileToBeUploaded")
		let itemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let uploadTaskExecutor = createTaskExecutor(provider: cloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let updatedItem = try await uploadTaskExecutor.execute(task: uploadTask)
		let uploadingError = try XCTUnwrap(updatedItem.uploadingError as NSError?)
		XCTAssertEqual(NSCocoaErrorDomain, uploadingError.domain)
		XCTAssertEqual(CocoaError.fileReadNoPermission.rawValue, uploadingError.code)
	}

	func testFailedBookkeepingAfterTheUploadIsRecordedWithTheCloudMetadata() async throws {
		let localURL = tmpDirectory.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/FileToBeUploaded")
		let itemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)
		uploadTaskManagerMock.finishUploadThrowableError = CloudTaskTestError.correctPassthrough

		let uploadTaskRecord = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await createTaskExecutor(provider: cloudProviderMock).execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: CloudTaskTestError.correctPassthrough as NSError, itemMetadata: itemMetadata, localURL: localURL)
		XCTAssertEqual(11, uploadTaskManagerMock.recordFailureReceivedInvocations.last?.cloudItemMetadata?.size, "Retry would collide with the item's own cloud file, and a deletion would leave that file in the cloud")
	}

	/// A save during the item's first upload creates a task whose copy still says placeholder, and that upload created the cloud file by the time this one runs.
	func testUploadReplacesTheFileThatAnEarlierUploadOfTheItemCreatedMeanwhile() async throws {
		let localURL = tmpDirectory.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/FileToBeUploaded")
		let taskItemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: 11, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)
		let errorCloudProviderMock = CloudProviderErrorMock()
		let replaceExistingArguments = OSAllocatedUnfairLock(initialState: [Bool]())
		errorCloudProviderMock.uploadFileResponse = { _, cloudPath, replaceExisting in
			replaceExistingArguments.withLock { $0.append(replaceExisting) }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 11)
		}

		let uploadTaskRecord = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: taskItemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await createTaskExecutor(provider: errorCloudProviderMock).execute(task: uploadTask)
		XCTAssertNil(item.uploadingError)
		XCTAssertEqual([true], replaceExistingArguments.withLock { $0 })
	}

	func testUploadFileFailReportsUploadError() async throws {
		let localURL = tmpDirectory.appendingPathComponent("itemNotFound.txt", isDirectory: false)
		try "".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/itemNotFound.txt")
		let itemMetadata = ItemMetadata(id: 2, name: "itemNotFound.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.uploadFileResponse = { _, _, _ in
			throw CloudProviderError.noInternetConnection
		}

		let uploadTaskExecutor = createTaskExecutor(provider: errorCloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await uploadTaskExecutor.execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: NSFileProviderError(.serverUnreachable)._nsError, itemMetadata: itemMetadata, localURL: localURL)
		XCTAssertEqual(true, metadataManagerMock.persistedSnapshots[2]?.isPlaceholderItem, "Retry would overwrite whatever the cloud holds at the path, and a deletion would remove it")
	}

	func testUploadSourceSizeMismatchReportsRetryableUploadError() async throws {
		let localURL = tmpDirectory.appendingPathComponent("ChangingFile.txt", isDirectory: false)
		try "".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/ChangingFile.txt")
		let itemMetadata = ItemMetadata(id: 2, name: "ChangingFile.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.uploadFileResponse = { _, _, _ in
			throw CloudProviderError.uploadSourceSizeMismatch
		}

		let uploadTaskExecutor = createTaskExecutor(provider: errorCloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await uploadTaskExecutor.execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: CloudProviderError.uploadSourceSizeMismatch as NSError, itemMetadata: itemMetadata, localURL: localURL)
		XCTAssertEqual(true, item.userInfo?["enableRetryFailedUploadAction"] as? Bool)
	}

	func testUploadFileCancelledByProviderReportsUploadError() async throws {
		let localURL = tmpDirectory.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/FileToBeUploaded")
		let itemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.uploadFileResponse = { _, _, _ in
			throw CancellationError()
		}

		let uploadTaskExecutor = createTaskExecutor(provider: errorCloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await uploadTaskExecutor.execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: CancellationError() as NSError, itemMetadata: itemMetadata, localURL: localURL)
	}

	// MARK: - Attempts

	func testFailedClaimIsRecordedOnTheScheduledAttempt() async throws {
		let localURL = tmpDirectory.appendingPathComponent("File", isDirectory: false)
		let itemMetadata = ItemMetadata(id: 2, name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)
		uploadTaskManagerMock.claimUploadThrowableError = CloudTaskTestError.correctPassthrough
		let taskRecord = UploadTaskRecord(correspondingItem: 2, uploadStartedAt: Date(), attemptID: UUID())

		let item = try await createTaskExecutor(provider: cloudProviderMock).execute(task: UploadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: CloudPath("/File"), onURLSessionTaskCreation: nil))

		try assertUploadErrorReported(by: item, expectedError: CloudTaskTestError.correctPassthrough as NSError, itemMetadata: itemMetadata, localURL: localURL)
		XCTAssertEqual(taskRecord.attemptID, uploadTaskManagerMock.recordFailureReceivedInvocations.last?.taskRecord?.attemptID)
	}

	func testSaveDuringTheUploadKeepsItsRecordAndBytesOnASizeMismatch() async throws {
		let fixture = try createDatabaseFixture()
		let taskRecord = try fixture.register("First")
		let localURL = fixture.localURL
		let provider = CloudProviderErrorMock()
		provider.uploadFileResponse = { _, cloudPath, _ in
			_ = try fixture.register("Second save")
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 1)
		}

		let item = try await fixture.execute(taskRecord, provider: provider)

		XCTAssertEqual(.isUploading, item.metadata.statusCode)
		let storedRecord = try XCTUnwrap(fixture.uploadTaskManager.getTaskRecord(for: fixture.itemID), "Removed the save's record")
		XCTAssertNotEqual(taskRecord.attemptID, storedRecord.attemptID)
		XCTAssertNil(storedRecord.uploadErrorCode)
		XCTAssertEqual("Second save", try String(contentsOf: localURL, encoding: .utf8))
		XCTAssertNotNil(try fixture.cachedFileManager.getLocalCachedFileInfo(for: fixture.itemID)?.lastModifiedDate, "Marked the save as outdated")
	}

	func testSizeMismatchKeepsTheFileButMarksItAsOutdated() async throws {
		let fixture = try createDatabaseFixture()
		let taskRecord = try fixture.register("First")

		let item = try await fixture.execute(taskRecord, provider: CloudProviderUploadInconsistencyMock())

		XCTAssertEqual(.isUploaded, item.metadata.statusCode)
		XCTAssertNil(item.uploadingError)
		XCTAssertFalse(item.newestVersionLocallyCached)
		XCTAssertNil(try fixture.uploadTaskManager.getTaskRecord(for: fixture.itemID))
		XCTAssertEqual("First", try String(contentsOf: fixture.localURL, encoding: .utf8))
		let cachedFile = try XCTUnwrap(fixture.cachedFileManager.getLocalCachedFileInfo(for: fixture.itemID))
		XCTAssertNil(cachedFile.lastModifiedDate)
	}

	func testUploadAdoptsTheAttemptThatIsCurrentWhenItStarts() async throws {
		let fixture = try createDatabaseFixture()
		let earlierRecord = try fixture.register("First")
		_ = try fixture.register("Second")

		let item = try await fixture.execute(earlierRecord, provider: fixture.respondingProvider())

		XCTAssertEqual(.isUploaded, item.metadata.statusCode)
		XCTAssert(item.newestVersionLocallyCached)
		XCTAssertNil(try fixture.uploadTaskManager.getTaskRecord(for: fixture.itemID), "Left the record of the save it sent")
	}

	func testUploadWithoutARecordWhoseFileIsMissingSendsNothing() async throws {
		let fixture = try createDatabaseFixture()
		let taskRecord = try fixture.register("First")
		_ = try await fixture.execute(taskRecord, provider: fixture.respondingProvider())
		try FileManager.default.removeItem(at: fixture.localURL)

		try await assertSendsNothing(taskRecord, in: fixture, expectedStatus: .isUploaded, expectedError: nil)
	}

	func testUploadWithoutARecordWhoseFileIsOutdatedSendsNothing() async throws {
		let fixture = try createDatabaseFixture()
		let taskRecord = try fixture.register("First")
		_ = try await fixture.execute(taskRecord, provider: CloudProviderUploadInconsistencyMock())

		try await assertSendsNothing(taskRecord, in: fixture, expectedStatus: .isUploaded, expectedError: nil)
	}

	func testUploadBehindAFailedAttemptSendsNothingInMaintenanceMode() async throws {
		let fixture = try createDatabaseFixture()
		let taskRecord = try fixture.register("First")
		let error = NSFileProviderError(.serverUnreachable) as NSError
		_ = try fixture.uploadTaskManager.recordFailure(of: taskRecord, error: error, cloudItemMetadata: nil)
		try MaintenanceDBManager(database: fixture.database).enableMaintenanceMode()

		try await assertSendsNothing(taskRecord, in: fixture, expectedStatus: .uploadError, expectedError: error)
	}

	private func assertSendsNothing(_ taskRecord: UploadTaskRecord, in fixture: DatabaseFixture, expectedStatus: ItemStatus, expectedError: NSError?, file: StaticString = #filePath, line: UInt = #line) async throws {
		let provider = CloudProviderErrorMock()
		provider.uploadFileResponse = { _, _, _ in
			XCTFail("Sent the file", file: file, line: line)
			throw MockError.notMocked
		}
		let progressManagerMock = ProgressManagerTypeMock()
		let storedMetadata = try fixture.itemMetadataManager.getCachedMetadata(for: fixture.itemID)

		let item = try await fixture.execute(taskRecord, provider: provider, progressManager: progressManagerMock)

		XCTAssertEqual(storedMetadata, item.metadata, file: file, line: line)
		XCTAssertEqual(expectedStatus, item.metadata.statusCode, file: file, line: line)
		XCTAssertEqual(expectedError, item.uploadingError as NSError?, file: file, line: line)
		XCTAssertEqual(expectedError?.code, try fixture.uploadTaskManager.getTaskRecord(for: fixture.itemID)?.uploadErrorCode, file: file, line: line)
		XCTAssertEqual(true, progressManagerMock.saveProgressForReceivedArguments?.progress.isFinished, "The upload progress alert would wait forever", file: file, line: line)
	}

	private func createDatabaseFixture() throws -> DatabaseFixture {
		return try DatabaseFixture(localURL: tmpDirectory.appendingPathComponent("File", isDirectory: false))
	}

	/// Real managers on one database, because the doubles know no attempts.
	@MainActor
	private struct DatabaseFixture {
		let database: DatabaseQueue
		let itemMetadataManager: ItemMetadataDBManager
		let cachedFileManager: CachedFileDBManager
		let uploadTaskManager: UploadTaskDBManager
		let localURL: URL
		let itemID: Int64
		private let cloudPath = CloudPath("/File")

		init(localURL: URL) throws {
			self.database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			self.itemMetadataManager = ItemMetadataDBManager(database: database)
			self.cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskExecutorTests"))
			self.uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
			self.localURL = localURL
			let itemMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
			try itemMetadataManager.cacheMetadata(itemMetadata)
			self.itemID = try XCTUnwrap(itemMetadata.id)
		}

		nonisolated func register(_ content: String) throws -> UploadTaskRecord {
			try Data(content.utf8).write(to: localURL)
			return try uploadTaskManager.registerUpload(forItemWithID: itemID, localURL: localURL, lastModifiedDate: Date()).taskRecord
		}

		/// Reports the size it received.
		func respondingProvider() -> CloudProviderErrorMock {
			let provider = CloudProviderErrorMock()
			provider.uploadFileResponse = { localURL, cloudPath, _ in
				let data = try Data(contentsOf: localURL)
				return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: Date(timeIntervalSince1970: 10), size: data.count)
			}
			return provider
		}

		func execute(_ taskRecord: UploadTaskRecord, provider: CloudProvider, progressManager: ProgressManagerType = InMemoryProgressManager.shared) async throws -> FileProviderItem {
			let taskExecutor = UploadTaskExecutor(domainIdentifier: .test, provider: provider, cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, uploadTaskManager: uploadTaskManager, limiter: ConcurrencyLimiter(label: "Test Uploads", maxConcurrentOperations: 1), progressManager: progressManager)
			let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: itemID))
			return try await taskExecutor.execute(task: UploadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil))
		}
	}

	private func assertUploadErrorReported(by updatedItem: FileProviderItem, expectedError: NSError, itemMetadata: ItemMetadata, localURL: URL?, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertEqual(expectedError, updatedItem.uploadingError as NSError?, file: file, line: line)
		XCTAssertEqual(ItemStatus.uploadError, updatedItem.metadata.statusCode, file: file, line: line)
		XCTAssertEqual(localURL, updatedItem.localURL, file: file, line: line)

		let recordedFailure = uploadTaskManagerMock.recordFailureReceivedInvocations.last
		XCTAssertEqual(itemMetadata.id, recordedFailure?.taskRecord?.correspondingItem, file: file, line: line)
		XCTAssertEqual(expectedError, recordedFailure?.error, file: file, line: line)
		try assertPersisted(itemMetadata, statusCode: .uploadError, file: file, line: line)
	}

	private func createTaskExecutor(provider: CloudProvider, progressManager: ProgressManagerType = InMemoryProgressManager.shared) -> UploadTaskExecutor {
		return UploadTaskExecutor(domainIdentifier: .test, provider: provider, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, uploadTaskManager: uploadTaskManagerMock, limiter: ConcurrencyLimiter(label: "Test Uploads", maxConcurrentOperations: 1), progressManager: progressManager)
	}

	/// @unchecked Sendable: adds no state to `CustomCloudProviderMock`
	private class CloudProviderUploadInconsistencyMock: CustomCloudProviderMock, @unchecked Sendable {
		@concurrent
		override func uploadFile(from localURL: URL, to cloudPath: CloudPath, replaceExisting: Bool, progress: Progress?, onTaskCreation: URLSessionUploadTaskCreationHook?) async throws -> CloudItemMetadata {
			precondition(localURL.isFileURL)
			precondition(!localURL.hasDirectoryPath)
			var data = try Data(contentsOf: localURL)
			// simulate file change from 3rd party device, leading to inconsistent CloudItemMetadata
			data.append(Data("foo".utf8))
			self[dynamicMember: \.createdFiles][cloudPath.path] = data
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: self[dynamicMember: \.lastModifiedDate][cloudPath.path] ?? nil, size: data.count)
		}
	}
}
