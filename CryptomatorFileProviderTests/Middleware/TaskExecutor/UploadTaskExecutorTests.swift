//
//  UploadTaskExecutorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 26.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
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

	func testUploadWhoseSaveAnEarlierUploadSentSendsNothing() async throws {
		let fixture = try createDatabaseFixture()
		let taskRecord = try fixture.register("First")
		_ = try await fixture.execute(taskRecord, provider: fixture.respondingProvider())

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
		let progressManager = InMemoryProgressManager()
		let storedMetadata = try fixture.itemMetadataManager.getCachedMetadata(for: fixture.itemID)

		let item = try await fixture.execute(taskRecord, provider: provider, progressManager: progressManager)

		XCTAssertEqual(storedMetadata, item.metadata, file: file, line: line)
		XCTAssertEqual(expectedStatus, item.metadata.statusCode, file: file, line: line)
		XCTAssertEqual(expectedError, item.uploadingError as NSError?, file: file, line: line)
		XCTAssertEqual(expectedError?.code, try fixture.uploadTaskManager.getTaskRecord(for: fixture.itemID)?.uploadErrorCode, file: file, line: line)
		XCTAssertEqual(true, progressManager.getProgress(for: fixture.itemIdentifier)?.isFinished, "The upload progress alert would wait forever", file: file, line: line)
	}

	// MARK: - Comparison with the Cloud

	private let filePath = CloudPath("/File")
	/// Named after the hash of "Cloud".
	private let copyPath = CloudPath("/File (B977B)")
	private let secondCopyPath = CloudPath("/File (950C1)")
	private let baseDate = Date(timeIntervalSince1970: 10)
	private let newerDate = Date(timeIntervalSince1970: 20)

	func testDelayedEditReplacesTheVersionItIsBasedOn() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		XCTAssertEqual(["fetch /File", "replace /File Edit"], cloud.requests)
		XCTAssertEqual(.isUploaded, item.metadata.statusCode)
		XCTAssertNil(try fixture.getTaskRecord())
	}

	func testNewerCloudVersionIsStoredAsACopyBeforeTheEditIsSent() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		let scratchFolders = try getScratchFolders()
		let copiedFolderIDs = OSAllocatedUnfairLock(initialState: [Int64]())

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider, onCloudVersionCopied: { folderID in
			copiedFolderIDs.withLock { $0.append(folderID) }
		})

		XCTAssertEqual(["fetch /File", "download /File", "create /File (B977B) Cloud", "fetch /File", "replace /File Edit"], cloud.requests)
		XCTAssertEqual([NSFileProviderItemIdentifier.rootContainerDatabaseValue], copiedFolderIDs.withLock { $0 }, "Files would not show the copy")
		XCTAssertEqual(.isUploaded, item.metadata.statusCode)
		try XCTAssertEqual(scratchFolders, getScratchFolders(), "Left a decrypted copy behind")
	}

	func testCloudVersionWithoutADateIsStoredAsOneCopy() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: nil)
		cloud.stopReportingDates()

		_ = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: nil), provider: cloud.provider)

		XCTAssertEqual([copyPath], cloud.createdPaths)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
	}

	func testEditThatTheCloudAlreadyHoldsIsNotSentAgain() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		let progressManager = InMemoryProgressManager()

		let item = try await fixture.execute(fixture.registerDelayed("Cloud", basedOn: baseDate), provider: cloud.provider, progressManager: progressManager)

		XCTAssertEqual(["fetch /File", "download /File"], cloud.requests)
		XCTAssertNil(try fixture.getTaskRecord())
		XCTAssertEqual(.isUploaded, item.metadata.statusCode)
		XCTAssert(item.newestVersionLocallyCached)
		XCTAssertEqual(true, progressManager.getProgress(for: fixture.itemIdentifier)?.isFinished, "The upload progress alert would wait forever")
	}

	func testCopyOfAnEarlierAttemptIsNotStoredAgain() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud[copyPath] = CloudStub.File(content: "Cloud")

		_ = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		XCTAssert(cloud.createdPaths.isEmpty)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
	}

	func testUnreachableCopyOfAnEarlierAttemptHoldsTheEditBack() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud[copyPath] = CloudStub.File(content: "Cloud")
		cloud.onRequest { request in
			if request == "download /File (B977B)" {
				throw CloudProviderError.noInternetConnection
			}
		}

		try await assertEditIsHeldBack(fixture, cloud: cloud, expectedError: NSFileProviderError(.serverUnreachable))
		XCTAssert(cloud.createdPaths.isEmpty, "Stored the cloud version a second time")
	}

	func testCopyThatIsMissingAfterItsUploadHoldsTheEditBack() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud.onRequest { [unowned cloud, filePath] request in
			if request.hasPrefix("create /File (B977B)") {
				cloud[filePath] = nil
				throw CloudProviderError.itemNotFound
			}
		}

		try await assertEditIsHeldBack(fixture, cloud: cloud, expectedError: NSFileProviderError(.serverUnreachable))
	}

	/// The files differ only in their last byte.
	func testCloudVersionOfTheSameSizeIsComparedToItsEnd() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		let start = String(repeating: "A", count: 3 * 1024 * 1024)
		cloud[filePath] = CloudStub.File(content: start + "B", lastModifiedDate: newerDate)

		_ = try await fixture.execute(fixture.registerDelayed(start + "C", basedOn: baseDate), provider: cloud.provider)

		XCTAssertEqual(1, cloud.createdPaths.count, "Took the edit for the cloud version")
		XCTAssertEqual("B", cloud.createdPaths.first.flatMap { cloud[$0] }?.content.suffix(1))
		XCTAssertEqual("C", cloud[filePath]?.content.suffix(1))
	}

	/// A broken-off upload can leave an empty file. It has no header, so it can't be decrypted.
	func testEmptyRemainderOfAnUploadIsReplacedWithoutACopy() async throws {
		let (fixture, cloud) = try createDamagedCloudVersionFixture(content: "")

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		XCTAssertEqual(["fetch /File", "download /File", "replace /File Edit"], cloud.requests)
		XCTAssertEqual(.isUploaded, item.metadata.statusCode)
	}

	func testDamagedCloudVersionThatHoldsSomethingHoldsTheEditBack() async throws {
		let (fixture, cloud) = try createDamagedCloudVersionFixture(content: "Clo")

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		XCTAssertEqual(["fetch /File", "download /File"], cloud.requests)
		XCTAssertEqual(CryptoError.unauthenticCiphertext as NSError, item.uploadingError as NSError?)
	}

	private func createDamagedCloudVersionFixture(content: String) throws -> (DatabaseFixture, CloudStub) {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud[filePath] = CloudStub.File(content: content, lastModifiedDate: newerDate)
		cloud.onRequest { request in
			if request == "download /File" {
				throw CryptoError.unauthenticCiphertext
			}
		}
		return (fixture, cloud)
	}

	func testCopyWhoseNameIsTakenGetsTheNextNameOnce() async throws {
		let otherItems = [CloudStub.File(content: "Other"), CloudStub.File(itemType: .folder)]
		for otherItem in otherItems {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
			cloud[copyPath] = otherItem

			try await assertCopyIsStoredOnceUnderTheSecondName(fixture, cloud: cloud)

			XCTAssertEqual(otherItem.content, cloud[copyPath]?.content)
		}
	}

	/// A transfer that broke off can leave such a file.
	func testCopyWhoseNameIsTakenByADamagedFileGetsTheNextName() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud[copyPath] = CloudStub.File(content: "Clo")

		try await assertCopyIsStoredOnceUnderTheSecondName(fixture, cloud: cloud, onRequest: { request in
			if request == "download /File (B977B)" {
				throw CryptoError.unauthenticCiphertext
			}
		})
	}

	/// The first attempt breaks off after it stored the copy.
	private func assertCopyIsStoredOnceUnderTheSecondName(_ fixture: DatabaseFixture, cloud: CloudStub, onRequest: @escaping @Sendable (String) throws -> Void = { _ in }, file: StaticString = #filePath, line: UInt = #line) async throws {
		cloud.onRequest { request in
			try onRequest(request)
			if request == "replace /File Edit" {
				throw CloudProviderError.noInternetConnection
			}
		}
		_ = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)
		XCTAssertEqual([secondCopyPath], cloud.createdPaths, file: file, line: line)

		cloud.onRequest { try onRequest($0) }
		_ = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		XCTAssertEqual([secondCopyPath], cloud.createdPaths, file: file, line: line)
		XCTAssertEqual("Cloud", cloud[secondCopyPath]?.content, file: file, line: line)
		XCTAssertEqual("Edit", cloud[filePath]?.content, file: file, line: line)
	}

	func testEditWaitsWhenEveryNameOfTheCopyIsTaken() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud.onRequest { [unowned cloud] request in
			if request.hasPrefix("create "), let path = request.split(separator: ")").first.map({ "\($0.dropFirst("create ".count)))" }) {
				cloud[CloudPath(path)] = CloudStub.File(content: "Other")
			}
		}

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		XCTAssertEqual(12, cloud.requests.count { $0.hasPrefix("create ") })
		XCTAssertEqual("Cloud", cloud[filePath]?.content)
		XCTAssertEqual(CocoaError(.fileWriteFileExists) as NSError, item.uploadingError as NSError?, "A name collision would keep a later deletion from the cloud")
	}

	func testCopyOfAnotherSizeHoldsTheEditBack() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		let respond = try XCTUnwrap(cloud.provider.uploadFileResponse)
		cloud.provider.uploadFileResponse = { localURL, cloudPath, replaceExisting in
			let metadata = try await respond(localURL, cloudPath, replaceExisting)
			return CloudItemMetadata(name: metadata.name, cloudPath: cloudPath, itemType: .file, lastModifiedDate: metadata.lastModifiedDate, size: 1)
		}

		try await assertEditIsHeldBack(fixture, cloud: cloud, expectedError: NSFileProviderError(.serverUnreachable))
	}

	func testFailingCheckHoldsTheEditBack() async throws {
		try await assertFailingRequestHoldsTheEditBack("fetch /File", error: .noInternetConnection, expectedCode: .serverUnreachable)
		try await assertFailingRequestHoldsTheEditBack("fetch /File", error: .unauthorized, expectedCode: .notAuthenticated)
	}

	func testFailingDownloadOfTheCloudVersionHoldsTheEditBack() async throws {
		try await assertFailingRequestHoldsTheEditBack("download /File", error: .noInternetConnection, expectedCode: .serverUnreachable)
	}

	func testFailingCopyHoldsTheEditBack() async throws {
		try await assertFailingRequestHoldsTheEditBack("create /File (B977B) Cloud", error: .quotaInsufficient, expectedCode: .insufficientQuota)
	}

	private func assertFailingRequestHoldsTheEditBack(_ failingRequest: String, error: CloudProviderError, expectedCode: NSFileProviderError.Code, file: StaticString = #filePath, line: UInt = #line) async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud.onRequest { request in
			if request == failingRequest {
				throw error
			}
		}

		try await assertEditIsHeldBack(fixture, cloud: cloud, expectedError: NSFileProviderError(expectedCode), file: file, line: line)
		XCTAssertEqual(failingRequest, cloud.requests.last, file: file, line: line)
	}

	/// After a forced lock, the old adapter's upload can still fail while the new adapter uploads the same item.
	func testFailedUploadKeepsTheProgressOfALaterUpload() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)
		let progressManager = InMemoryProgressManager()
		let laterProgress = Progress(totalUnitCount: 1)
		cloud.onRequest { [itemIdentifier = fixture.itemIdentifier] _ in
			progressManager.saveProgress(laterProgress, for: itemIdentifier)
			throw CloudProviderError.noInternetConnection
		}

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider, progressManager: progressManager)

		XCTAssertNotNil(item.uploadingError)
		XCTAssert(progressManager.getProgress(for: fixture.itemIdentifier) === laterProgress)
	}

	func testCloudVersionThatChangesAfterTheCopyHoldsTheEditBack() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud.onRequest { [unowned cloud, filePath] request in
			if request.hasPrefix("create ") {
				cloud[filePath] = CloudStub.File(content: "Newest", lastModifiedDate: Date(timeIntervalSince1970: 30))
			}
		}

		try await assertEditIsHeldBack(fixture, cloud: cloud, expectedError: NSFileProviderError(.serverUnreachable))
		XCTAssertEqual("Newest", cloud[filePath]?.content)
	}

	func testUploadForAnotherNameOrParentThanTheItemHasNowSendsNoRequest() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		let taskRecord = try fixture.registerDelayed("Edit", basedOn: baseDate)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for (name, parentID) in [("Target", rootID), ("File", 99)] {
			let targetMetadata = ItemMetadata(id: fixture.itemID, name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)

			let item = try await fixture.execute(taskRecord, itemMetadata: targetMetadata, cloudPath: CloudPath("/Folder/\(name)"), provider: cloud.provider)

			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)
		}
		XCTAssert(cloud.requests.isEmpty)
	}

	/// The upload runs before the move of the folder, which then carries the file along.
	func testUploadBeforeAPendingMoveOfItsFolderGoesToTheOldPath() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: nil)
		let oldPath = CloudPath("/Old Folder/File")
		cloud[oldPath] = CloudStub.File(content: "Cloud", lastModifiedDate: baseDate)

		_ = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), cloudPath: oldPath, provider: cloud.provider)

		XCTAssertEqual("Edit", cloud[oldPath]?.content)
	}

	func testFileThatIsGoneInTheCloudIsCreatedAgain() async throws {
		// The last request before the edit is sent.
		for lastRequest in ["fetch /File", "download /File", "create /File (B977B) Cloud"] {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
			cloud.onRequest { [unowned cloud, filePath] request in
				if request == lastRequest {
					cloud[filePath] = nil
				}
			}

			let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

			XCTAssertEqual("create /File Edit", cloud.requests.last, "Gone at \(lastRequest)")
			XCTAssertEqual("Edit", cloud[filePath]?.content)
			XCTAssertEqual(.isUploaded, item.metadata.statusCode)
		}
	}

	func testFileThatIsCreatedAgainMeanwhileIsNotReplaced() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud[filePath] = nil
		cloud.onRequest { [unowned cloud, filePath] request in
			if request == "create /File Edit" {
				cloud[filePath] = CloudStub.File(content: "Created again")
			}
		}

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		XCTAssertEqual("Created again", cloud[filePath]?.content)
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?, "A name collision would keep a later deletion from the cloud")
	}

	func testSaveDuringTheComparisonTakesTheUploadOver() async throws {
		for requestDuringSave in ["fetch /File", "download /File", "create /File (B977B) Cloud"] {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
			let taskRecord = try fixture.registerDelayed("Edit", basedOn: baseDate)
			cloud.onRequest { request in
				if request == requestDuringSave {
					_ = try fixture.register("Later save")
				}
			}

			let item = try await fixture.execute(taskRecord, provider: cloud.provider)

			XCTAssertEqual(requestDuringSave.hasPrefix("create ") ? [requestDuringSave] : [], cloud.uploads, "Sent the edit or a copy after a save during \(requestDuringSave)")
			XCTAssertEqual(.isUploading, item.metadata.statusCode)
			let storedRecord = try XCTUnwrap(fixture.getTaskRecord())
			XCTAssertNotEqual(taskRecord.attemptID, storedRecord.attemptID)
			XCTAssert(storedRecord.comparesWithCloud)
			XCTAssertEqual(baseDate, storedRecord.baseCloudDate)
		}
	}

	func testSaveWhileANameOfTheCopyIsCheckedStoresNoCopy() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud[copyPath] = CloudStub.File(content: "Other")
		let taskRecord = try fixture.registerDelayed("Edit", basedOn: baseDate)
		cloud.onRequest { request in
			if request == "download /File (B977B)" {
				_ = try fixture.register("Later save")
			}
		}

		_ = try await fixture.execute(taskRecord, provider: cloud.provider)

		XCTAssertEqual("download /File (B977B)", cloud.requests.last)
		XCTAssert(cloud.createdPaths.isEmpty)
	}

	func testSaveInAnUnlockedVaultAndAnImportAreNotCompared() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		_ = try await fixture.execute(fixture.register("Save"), provider: cloud.provider)
		XCTAssertEqual(["replace /File Save"], cloud.requests)

		let importFixture = try createDatabaseFixture()
		let emptyCloud = CloudStub()
		_ = try await importFixture.execute(importFixture.registerDelayed("Import", basedOn: nil), provider: emptyCloud.provider)
		XCTAssertEqual(["create /File Import"], emptyCloud.requests)
	}

	private func assertEditIsHeldBack(_ fixture: DatabaseFixture, cloud: CloudStub, expectedError: NSFileProviderError, file: StaticString = #filePath, line: UInt = #line) async throws {
		let scratchFolders = try getScratchFolders()

		let progressManager = InMemoryProgressManager()

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider, progressManager: progressManager)

		XCTAssertFalse(cloud.requests.contains { $0.hasSuffix("/File Edit") }, "Sent the edit", file: file, line: line)
		XCTAssertEqual(true, progressManager.getProgress(for: fixture.itemIdentifier)?.isFinished, "The upload progress alert would wait forever", file: file, line: line)
		XCTAssertEqual(expectedError as NSError, item.uploadingError as NSError?, file: file, line: line)
		let taskRecord = try XCTUnwrap(fixture.getTaskRecord(), file: file, line: line)
		XCTAssert(taskRecord.comparesWithCloud, file: file, line: line)
		XCTAssertEqual(baseDate, taskRecord.baseCloudDate, file: file, line: line)
		try XCTAssertEqual(scratchFolders, getScratchFolders(), "Left a decrypted copy behind", file: file, line: line)
	}

	private func createComparisonFixture(cloudDate: Date?) throws -> (DatabaseFixture, CloudStub) {
		let cloud = CloudStub()
		cloud[filePath] = CloudStub.File(content: "Cloud", lastModifiedDate: cloudDate)
		return try (DatabaseFixture(localURL: tmpDirectory.appendingPathComponent(UUID().uuidString, isDirectory: false), isPlaceholderItem: false), cloud)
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

		init(localURL: URL, isPlaceholderItem: Bool = true) throws {
			self.database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			self.itemMetadataManager = ItemMetadataDBManager(database: database)
			self.cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskExecutorTests"))
			self.uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
			self.localURL = localURL
			let itemMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: isPlaceholderItem)
			try itemMetadataManager.cacheMetadata(itemMetadata)
			self.itemID = try XCTUnwrap(itemMetadata.id)
		}

		var itemIdentifier: NSFileProviderItemIdentifier {
			return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		}

		nonisolated func register(_ content: String) throws -> UploadTaskRecord {
			try Data(content.utf8).write(to: localURL)
			return try uploadTaskManager.registerUpload(forItemWithID: itemID, localURL: localURL, lastModifiedDate: Date()).taskRecord
		}

		/// As a retry leaves an edit whose first upload failed.
		func registerDelayed(_ content: String, basedOn baseCloudDate: Date?) throws -> UploadTaskRecord {
			try Data(content.utf8).write(to: localURL)
			try cachedFileManager.cacheLocalFileInfo(for: itemID, localURL: localURL, lastModifiedDate: baseCloudDate)
			_ = try uploadTaskManager.recordFailure(forItemWithID: itemID, error: NSFileProviderError(.serverUnreachable) as NSError)
			return try restart()
		}

		func restart() throws -> UploadTaskRecord {
			return try XCTUnwrap(uploadTaskManager.restartUpload(forItemWithID: itemID)).taskRecord
		}

		func getTaskRecord() throws -> UploadTaskRecord? {
			return try uploadTaskManager.getTaskRecord(for: itemID)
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

		func execute(_ taskRecord: UploadTaskRecord, itemMetadata: ItemMetadata? = nil, cloudPath: CloudPath = CloudPath("/File"), provider: CloudProvider, progressManager: ProgressManagerType = InMemoryProgressManager.shared, onCloudVersionCopied: (@Sendable (Int64) -> Void)? = nil) async throws -> FileProviderItem {
			let taskExecutor = UploadTaskExecutor(domainIdentifier: .test, provider: provider, cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, uploadTaskManager: uploadTaskManager, limiter: ConcurrencyLimiter(label: "Test Uploads", maxConcurrentOperations: 1), progressManager: progressManager, onCloudVersionCopied: onCloudVersionCopied)
			let itemMetadata = try XCTUnwrap(itemMetadata ?? itemMetadataManager.getCachedMetadata(for: itemID))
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
