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

		let uploadTaskExecutor = try createTaskExecutor(provider: cloudProviderMock, progressManager: progressManagerMock)

		let mockedCloudDate = Date(timeIntervalSinceReferenceDate: 0)
		cloudProviderMock.lastModifiedDate[cloudPath.path] = mockedCloudDate
		let uploadTaskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)
		_ = try await uploadTaskExecutor.execute(task: uploadTask)
		XCTAssertEqual(Data("TestContent".utf8), cloudProviderMock.createdFiles["/FileToBeUploaded"])

		try assertPersisted(itemMetadata, statusCode: .isUploaded)
		let finishedUpload = try XCTUnwrap(uploadTaskManagerMock.finishUploadReceivedInvocations.first)
		XCTAssertEqual(1, uploadTaskManagerMock.finishUploadReceivedInvocations.count)
		XCTAssertEqual(11, finishedUpload.transfer.uploadedSize)
		XCTAssertEqual(mockedCloudDate, finishedUpload.transfer.cloudItemMetadata.lastModifiedDate)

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

		let uploadTaskExecutor = try createTaskExecutor(provider: errorCloudProviderMock)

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

		let uploadTaskExecutor = try createTaskExecutor(provider: cloudProviderMock)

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

		let uploadTaskExecutor = try createTaskExecutor(provider: cloudProviderMock)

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

		let uploadTaskExecutor = try createTaskExecutor(provider: cloudProviderMock)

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

		let uploadTaskExecutor = try createTaskExecutor(provider: cloudProviderMock)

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
		let cloudDate = Date(timeIntervalSinceReferenceDate: 0)
		cloudProviderMock.lastModifiedDate[cloudPath.path] = cloudDate

		let uploadTaskRecord = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await createTaskExecutor(provider: cloudProviderMock).execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: CloudTaskTestError.correctPassthrough as NSError, itemMetadata: itemMetadata, localURL: localURL)
		let finishedTransfer = uploadTaskManagerMock.recordFailureReceivedInvocations.last?.finishedTransfer
		XCTAssertEqual(11, finishedTransfer?.uploadedSize)
		XCTAssertEqual(cloudDate, finishedTransfer?.cloudItemMetadata.lastModifiedDate)
		XCTAssertEqual(11, finishedTransfer?.cloudItemMetadata.size, "Retry would collide with the item's own cloud file, and a deletion would leave that file in the cloud")
	}

	/// A save during the item's first upload creates a task whose copy still says placeholder, and that upload created the cloud file by the time this one runs.
	func testUploadReplacesTheFileThatAnEarlierUploadOfTheItemCreatedMeanwhile() async throws {
		let localURL = tmpDirectory.appendingPathComponent("FileToBeUploaded", isDirectory: false)
		try "TestContent".write(to: localURL, atomically: true, encoding: .utf8)
		let cloudPath = CloudPath("/FileToBeUploaded")
		let taskItemMetadata = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[2] = ItemMetadata(id: 2, name: "FileToBeUploaded", type: .file, size: 11, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let cloudDate = Date(timeIntervalSince1970: 10)
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: cloudDate, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.reportFiles(from: cloudDate)
		let modes = OSAllocatedUnfairLock(initialState: [CloudUploadMode]())
		errorCloudProviderMock.uploadFileResponse = { _, cloudPath, mode in
			modes.withLock { $0.append(mode) }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 11)
		}

		let uploadTaskRecord = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: taskItemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await createTaskExecutor(provider: errorCloudProviderMock).execute(task: uploadTask)
		XCTAssertNil(item.uploadingError)
		XCTAssertEqual([.replace], modes.withLock { $0 })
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

		let uploadTaskExecutor = try createTaskExecutor(provider: errorCloudProviderMock)

		let uploadTaskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: nil)
		let uploadTask = UploadTask(taskRecord: uploadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let item = try await uploadTaskExecutor.execute(task: uploadTask)
		try assertUploadErrorReported(by: item, expectedError: NSFileProviderError(.serverUnreachable)._nsError, itemMetadata: itemMetadata, localURL: localURL)
		XCTAssertEqual(true, metadataManagerMock.persistedSnapshots[2]?.isPlaceholderItem, "Retry would overwrite whatever the cloud holds at the path, and a deletion would remove it")
	}

	/// The item only holds the converted error, which no longer names the reason.
	func testFailedUploadLogsTheOriginalError() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)
		cloud.onRequest { _ in
			throw URLError(.timedOut)
		}

		let logger = try await CapturingLogger.capture {
			_ = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)
		}

		XCTAssertEqual(["Upload of item \(fixture.itemID) failed with NSURLErrorDomain -1001"], logger.messages(with: .error))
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

		let uploadTaskExecutor = try createTaskExecutor(provider: errorCloudProviderMock)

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

		let uploadTaskExecutor = try createTaskExecutor(provider: errorCloudProviderMock)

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
		_ = try fixture.uploadTaskManager.recordFailure(of: taskRecord, error: error, finishedTransfer: nil)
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

	/// The move waits for the upload, so the copy is beside the file in the folder that the file is about to leave.
	func testKeptCloudVersionOfAFileThatIsAboutToMoveListsItsOldFolder() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		let taskRecord = try fixture.registerDelayed("Edit", basedOn: baseDate)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try fixture.itemMetadataManager.cacheMetadata(folder)
		_ = try ReparentTaskDBManager(database: fixture.database).admitMove(fixture.getRow(), sourceCloudPath: filePath, targetCloudPath: CloudPath("/Folder/Moved"), newParentID: XCTUnwrap(folder.id), newName: "Moved")
		let copiedFolderIDs = OSAllocatedUnfairLock(initialState: [Int64]())

		_ = try await fixture.execute(taskRecord, provider: cloud.provider, isMoveWaiting: true, onCloudVersionCopied: { folderID in
			copiedFolderIDs.withLock { $0.append(folderID) }
		})

		XCTAssertEqual([copyPath], cloud.createdPaths)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
		XCTAssertEqual([rootID], copiedFolderIDs.withLock { $0 })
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
		XCTAssertEqual(CryptoError.unauthenticCiphertext as NSError, item.error as NSError?)
		XCTAssertNotNil(item.uploadingError)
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

	/// A transfer that broke off can leave such a file. For some lengths, the lookup already fails, because the vault provider can't calculate the size of the contents.
	func testCopyWhoseNameIsTakenByADamagedFileGetsTheNextName() async throws {
		let cases = [
			("Clo", "download /File (B977B)", CryptoError.unauthenticCiphertext),
			("", "download /File (B977B)", CryptoError.unauthenticCiphertext),
			("Clo", "fetch /File (B977B)", CryptoError.invalidParameter("Size"))
		]
		for (content, failingRequest, error) in cases {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
			cloud[copyPath] = CloudStub.File(content: content)

			try await assertCopyIsStoredOnceUnderTheSecondName(fixture, cloud: cloud, onRequest: { request in
				if request == failingRequest {
					throw error
				}
			})

			XCTAssert(cloud.requests.contains(failingRequest))
		}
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
		cloud.provider.uploadFileResponse = { localURL, cloudPath, mode in
			let metadata = try await respond(localURL, cloudPath, mode)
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

	/// Also a folder further up can get another name while the upload waits for its permit. Another folder can then be at the old path.
	func testUploadForAnotherPathThanTheItemHasNowSendsNoRequest() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		let taskRecord = try fixture.registerDelayed("Edit", basedOn: baseDate)
		let importFixture = try createDatabaseFixture()
		let importRecord = try importFixture.register("Import")
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for (fixture, taskRecord) in [(fixture, taskRecord), (importFixture, importRecord)] {
			for (name, parentID) in [("Target", rootID), ("File", 99), ("File", rootID)] {
				let targetMetadata = ItemMetadata(id: fixture.itemID, name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)

				let item = try await fixture.execute(taskRecord, itemMetadata: targetMetadata, cloudPath: CloudPath("/Folder/\(name)"), provider: cloud.provider)

				XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)
			}
		}
		// The item moves on to a third name.
		_ = try ReparentTaskDBManager(database: fixture.database).admitMove(fixture.getRow(), sourceCloudPath: filePath, targetCloudPath: CloudPath("/Third"), newParentID: rootID, newName: "Third")
		let targetMetadata = ItemMetadata(id: fixture.itemID, name: "Target", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		let item = try await fixture.execute(taskRecord, itemMetadata: targetMetadata, cloudPath: CloudPath("/Target"), provider: cloud.provider, isMoveWaiting: true)
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)
		XCTAssert(cloud.requests.isEmpty)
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

	/// Vault format 6 refuses the replacement while a folder of the file's name stands beside the file.
	func testEditWhoseReplacementIsRefusedStaysAnEdit() async throws {
		let (editFixture, editCloud) = try createComparisonFixture(cloudDate: baseDate)
		let editRecord = try editFixture.registerDelayed("Edit", basedOn: baseDate)
		let (importFixture, importCloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "First", lastModifiedDate: baseDate))
		let importRecord = try importFixture.register("Edit")
		for (fixture, cloud, taskRecord) in [(editFixture, editCloud, editRecord), (importFixture, importCloud, importRecord)] {
			cloud.onRequest { [unowned cloud, filePath] request in
				if request == "replace /File Edit" {
					cloud[filePath] = CloudStub.File(itemType: .folder)
				}
			}

			let item = try await fixture.execute(taskRecord, provider: cloud.provider)

			XCTAssertEqual(["replace /File Edit", "fetch /File"], cloud.requests.suffix(2))
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)
			XCTAssertFalse(try fixture.getRow().isPlaceholderItem, "A deletion would leave the item's own file in the cloud")
			XCTAssertNil(try fixture.getTaskRecord()?.baseCloudDate)
		}
	}

	/// The other device's version has the date of the compared one, so only its version tells them apart.
	func testVersionThatIsSavedAfterTheComparisonIsNotReplaced() async throws {
		let sameDate = try createComparisonFixture(cloudDate: baseDate)
		let storedCopy = try createComparisonFixture(cloudDate: newerDate)
		let sameContents = try createComparisonFixture(cloudDate: newerDate)
		try await sameContents.fixture.cacheDownload("Cloud", lastModifiedDate: baseDate)
		let emptyRemainder = try createComparisonFixture(cloudDate: newerDate)
		emptyRemainder.cloud[filePath] = CloudStub.File(content: "", lastModifiedDate: newerDate)
		let ownFile = try await createInterruptedImport(leaving: CloudStub.File(content: "First", lastModifiedDate: baseDate))
		let cases = try [
			("same date", sameDate, sameDate.fixture.registerDelayed("Edit", basedOn: baseDate)),
			("same contents", sameContents, sameContents.fixture.register("Edit")),
			("stored copy", storedCopy, storedCopy.fixture.registerDelayed("Edit", basedOn: baseDate)),
			("empty remainder", emptyRemainder, emptyRemainder.fixture.registerDelayed("Edit", basedOn: baseDate)),
			("own file", ownFile, ownFile.fixture.register("Edit"))
		]
		for (description, (fixture, cloud), taskRecord) in cases {
			cloud.onRequest { [unowned cloud, filePath] request in
				if request == "download /File", cloud[filePath]?.content == "" {
					throw CryptoError.unauthenticCiphertext
				}
				if request == "replace /File Edit" {
					cloud[filePath] = CloudStub.File(content: "Foreign", lastModifiedDate: cloud[filePath]?.lastModifiedDate)
				}
			}

			let refusedItem = try await fixture.execute(taskRecord, provider: cloud.provider)

			XCTAssertEqual("Foreign", cloud[filePath]?.content, description)
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, refusedItem.uploadingError as NSError?, description)

			cloud.onRequest { _ in }
			let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

			try assertUploaded(item, in: fixture)
			XCTAssertEqual("Edit", cloud[filePath]?.content, description)
			XCTAssertEqual("Foreign", cloud.createdPaths.last.flatMap { cloud[$0] }?.content, description)
		}
	}

	/// The version of the lookup would be refused.
	func testFileThatIsSavedAgainBeforeItsDownloadIsReplaced() async throws {
		let storedCopy = try createComparisonFixture(cloudDate: newerDate)
		let sameContents = try createComparisonFixture(cloudDate: newerDate)
		try await sameContents.fixture.cacheDownload("Cloud", lastModifiedDate: baseDate)
		let ownFile = try await createInterruptedImport(leaving: CloudStub.File(content: "First", lastModifiedDate: baseDate))
		let cases = try [
			("same contents", sameContents, sameContents.fixture.register("Edit")),
			("stored copy", storedCopy, storedCopy.fixture.registerDelayed("Edit", basedOn: baseDate)),
			("own file", ownFile, ownFile.fixture.register("Edit"))
		]
		for (description, (fixture, cloud), taskRecord) in cases {
			cloud.onRequest { [unowned cloud, filePath] request in
				if request == "download /File" {
					cloud[filePath] = cloud[filePath].map { CloudStub.File(content: $0.content, lastModifiedDate: $0.lastModifiedDate) }
				}
			}

			let item = try await fixture.execute(taskRecord, provider: cloud.provider)

			XCTAssert(cloud.requests.contains("download /File"), description)
			XCTAssertNil(item.uploadingError, description)
			XCTAssertEqual("Edit", cloud[filePath]?.content, description)
		}
	}

	func testVersionThatOnlyTheLookupAfterTheCopySawIsNotReplaced() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud.onRequest { [unowned cloud, filePath, newerDate] request in
			if request == "fetch /File", !cloud.createdPaths.isEmpty {
				cloud[filePath] = CloudStub.File(content: "Foreign", lastModifiedDate: newerDate)
			}
		}

		_ = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		XCTAssert(cloud.uploads.contains("replace /File Edit"))
		XCTAssertEqual("Foreign", cloud[filePath]?.content)
	}

	func testFileWithoutAVersionIsReplaced() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud.stopReportingVersions()

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		try assertUploaded(item, in: fixture)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
	}

	/// The answer to the first request was lost, and the repeated one is refused.
	func testRefusedUploadWhoseFileArrivedCountsAsUploaded() async throws {
		for (cloudFile, upload) in [(CloudStub.File(content: "Cloud", lastModifiedDate: baseDate), "replace /File Edit"), (nil, "create /File Edit")] {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)
			cloud[filePath] = cloudFile
			cloud.onRequest { [unowned cloud, filePath, newerDate] request in
				if request == upload {
					cloud[filePath] = CloudStub.File(content: "Edit", lastModifiedDate: newerDate)
				}
			}

			let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

			XCTAssertEqual(["fetch /File", upload, "fetch /File", "download /File"], cloud.requests)
			try assertUploaded(item, in: fixture)
			XCTAssertEqual(newerDate, try fixture.getRow().lastModifiedDate)
		}
	}

	/// The foreign version has the date of the edit's base, so the next attempt only keeps it if the date was forgotten.
	func testRefusedEditWaitsWhenTheLookForItsFileFails() async throws {
		let failures: [(request: String, error: Error)] = [
			("fetch /File", CloudProviderError.noInternetConnection),
			("fetch /File", CloudProviderError.unauthorized),
			("download /File", CloudProviderError.itemTypeMismatch),
			("download /File", CryptoError.unauthenticCiphertext)
		]
		for (failingRequest, error) in failures {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)
			cloud.onRequest { [unowned cloud, filePath, baseDate] request in
				if request == "replace /File Edit" {
					cloud[filePath] = CloudStub.File(content: "Same", lastModifiedDate: baseDate)
				} else if request == failingRequest, cloud[filePath]?.content == "Same" {
					throw error
				}
			}

			let refusedItem = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

			XCTAssertEqual(failingRequest, cloud.requests.last, "\(error)")
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, refusedItem.uploadingError as NSError?, "\(error)")
			XCTAssertFalse(try fixture.getRow().isPlaceholderItem, "\(error)")

			cloud.onRequest { _ in }
			let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

			try assertUploaded(item, in: fixture)
			XCTAssertEqual(["Same"], cloud.createdPaths.map { cloud[$0]?.content }, "\(error)")
		}
	}

	func testRefusedEditDownloadsOnlyAFileOfItsSize() async throws {
		for (foreignContent, lastRequest) in [("Longer", "fetch /File"), ("Same", "download /File")] {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)
			cloud.onRequest { [unowned cloud, filePath] request in
				if request == "replace /File Edit" {
					cloud[filePath] = CloudStub.File(content: foreignContent)
				}
			}

			let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

			XCTAssertEqual(lastRequest, cloud.requests.last, foreignContent)
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?, foreignContent)
		}
	}

	func testSaveDuringARefusedReplacementComparesTheContents() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)
		cloud.onRequest { [unowned cloud, filePath, baseDate] request in
			if request == "replace /File Edit" {
				cloud[filePath] = CloudStub.File(content: "Foreign", lastModifiedDate: baseDate)
				_ = try fixture.register("Later save")
			}
		}
		_ = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider)

		let item = try await fixture.execute(XCTUnwrap(fixture.getTaskRecord()), provider: cloud.provider)

		try assertUploaded(item, in: fixture)
		XCTAssertEqual("Later save", cloud[filePath]?.content)
		XCTAssertEqual(["Foreign"], cloud.createdPaths.map { cloud[$0]?.content })
	}

	/// "Base" is the version that the edit is based on.
	func testOutdatedDownloadHoldsTheEditBack() async throws {
		for content in ["Base", "Old", "Edit"] {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
			try await fixture.cacheDownload("Base", lastModifiedDate: baseDate)
			serveOutdatedContents(content, from: cloud)

			let item = try await fixture.execute(fixture.register("Edit"), provider: cloud.provider)

			XCTAssertEqual(["fetch /File"], cloud.requests, content)
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?, content)
		}
	}

	/// The copy can hold something else by now.
	func testOutdatedDownloadOfAnExistingCopyHoldsTheEditBack() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		cloud[copyPath] = CloudStub.File(content: "Cloud")
		let respond = try XCTUnwrap(cloud.provider.downloadFileResponse)
		cloud.provider.downloadFileResponse = { [copyPath] cloudPath, localURL in
			let metadata = try await respond(cloudPath, localURL)
			return CloudItemMetadata(name: metadata.name, cloudPath: cloudPath, itemType: .file, lastModifiedDate: metadata.lastModifiedDate, size: metadata.size, version: cloudPath == copyPath ? nil : metadata.version)
		}

		try await assertEditIsHeldBack(fixture, cloud: cloud, expectedError: NSFileProviderError(.serverUnreachable))

		XCTAssertEqual("download /File (B977B)", cloud.requests.last)
	}

	/// As pCloud does for a while after another device replaced the file.
	private func serveOutdatedContents(_ content: String, from cloud: CloudStub) {
		cloud.provider.downloadFileResponse = { cloudPath, localURL in
			try Data(content.utf8).write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: content.utf8.count)
		}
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

	func testSaveInAnUnlockedVaultIsComparedButAnImportIsNot() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		_ = try await fixture.execute(fixture.register("Save"), provider: cloud.provider)
		XCTAssertEqual([copyPath], cloud.createdPaths)
		XCTAssertEqual("Cloud", cloud[copyPath]?.content)
		XCTAssertEqual("Save", cloud[filePath]?.content)

		let importFixture = try createDatabaseFixture()
		let emptyCloud = CloudStub()
		_ = try await importFixture.execute(importFixture.registerDelayed("Import", basedOn: nil), provider: emptyCloud.provider)
		XCTAssertEqual(["create /File Import"], emptyCloud.requests)
	}

	/// The first save follows a download. Each server hides in another way that only this device wrote the file.
	func testSavesOfThisDeviceAloneLeaveNoCopy() async throws {
		let servers: [(String, (CloudStub) -> Void)] = [
			("reports no dates", { $0.stopReportingDates() }),
			("moves a date after the upload", { [filePath] cloud in
				cloud.onRequest { [unowned cloud] request in
					if request == "fetch /File" {
						cloud[filePath]?.lastModifiedDate?.addTimeInterval(5)
					}
				}
			}),
			("reports another size", { $0.reportOtherSizes() })
		]
		for (description, prepare) in servers {
			let (fixture, cloud) = try createComparisonFixture(cloudDate: nil)
			try await fixture.cacheDownload("Cloud", lastModifiedDate: nil)
			prepare(cloud)
			for save in 1 ... 10 {
				let item = try await fixture.execute(fixture.register("Save \(save)"), provider: cloud.provider)

				XCTAssertNil(item.uploadingError, description)
				XCTAssertEqual("Save \(save)", cloud[filePath]?.content, description)
				XCTAssertNil(try fixture.getTaskRecord(), description)
			}
			XCTAssert(cloud.createdPaths.isEmpty, "\(description): \(cloud.createdPaths)")
		}
	}

	func testForeignVersionAfterAnUploadWithoutADateIsStoredAsACopy() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: nil)
		cloud.stopReportingDates()
		try await fixture.cacheDownload("Cloud", lastModifiedDate: nil)
		_ = try await fixture.execute(fixture.register("Save"), provider: cloud.provider)
		cloud[filePath] = CloudStub.File(content: "Foreign")

		_ = try await fixture.execute(fixture.register("Later save"), provider: cloud.provider)

		XCTAssertEqual(["Foreign"], cloud.createdPaths.map { cloud[$0]?.content })
		XCTAssertEqual("Later save", cloud[filePath]?.content)
	}

	func testFolderInPlaceOfTheFileMakesTheFileAFailedImport() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: nil)
		cloud[filePath] = CloudStub.File(itemType: .folder)

		let item = try await fixture.execute(fixture.register("Save"), provider: cloud.provider)

		XCTAssertEqual(["fetch /File"], cloud.requests)
		try assertCollided(item, in: fixture)

		cloud.onRequest { _ in
			throw CloudProviderError.noInternetConnection
		}
		let retriedItem = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, retriedItem.uploadingError as NSError?)
		XCTAssert(try fixture.getRow().isPlaceholderItem, "A deletion would take the folder with it")
	}

	/// An editor that kept the file open during a rename saves under the old name.
	func testRetryOfASaveUnderTheOldNameThatWasNotRegisteredSendsThatSave() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: baseDate)
		try await fixture.cacheDownload("Cloud", lastModifiedDate: baseDate)
		let oldURL = tmpDirectory.appendingPathComponent("Old Name", isDirectory: false)
		try Data("Edit".utf8).write(to: oldURL)
		_ = try fixture.uploadTaskManager.recordFailure(forItemWithID: fixture.itemID, savedFileURL: oldURL, error: NSFileProviderError(.noSuchItem) as NSError)

		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		try assertUploaded(item, in: fixture)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
		XCTAssertEqual(["Cloud"], cloud.createdPaths.map { cloud[$0]?.content })
		XCTAssertEqual([], try fixture.uploadTaskManager.getIDsOfItemsWithUnreportedEdits(), "The next unlock would send the save again")
	}

	/// Some providers read the date before the contents, so the download can return another device's version with the date of the evicted one.
	func testVersionWrittenDuringTheDownloadAfterAnEvictionIsKept() async throws {
		let (fixture, cloud) = try createComparisonFixture(cloudDate: newerDate)
		try await fixture.cacheDownload("Base", lastModifiedDate: baseDate)
		try fixture.cachedFileManager.removeCachedFile(for: fixture.itemID)
		try await fixture.cacheDownload("Cloud", lastModifiedDate: baseDate)

		let item = try await fixture.execute(fixture.register("Edit"), provider: cloud.provider)

		try assertUploaded(item, in: fixture)
		XCTAssertEqual("Edit", cloud[filePath]?.content)
		XCTAssertEqual(["Cloud"], cloud.createdPaths.map { cloud[$0]?.content })
	}

	/// The provider opens the file only after it resolved the destination.
	func testUploadSendsTheBytesThatItHashed() async throws {
		let fixture = try createDatabaseFixture()
		let sentContents = OSAllocatedUnfairLock(initialState: [String]())
		let provider = CloudProviderErrorMock()
		provider.uploadFileResponse = { localURL, cloudPath, _ in
			try Data("Later".utf8).write(to: fixture.localURL)
			let content = try String(contentsOf: localURL, encoding: .utf8)
			sentContents.withLock { $0.append(content) }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: content.utf8.count)
		}

		let taskRecord = try fixture.register("First")
		let contentHash = try await fixture.localURL.contentHash()
		_ = try await fixture.execute(taskRecord, provider: provider)

		XCTAssertEqual(["First"], sentContents.withLock { $0 })
		XCTAssertEqual(contentHash, try fixture.cachedFileManager.getLocalCachedFileInfo(for: fixture.itemID)?.contentHash)
	}

	/// Without the full version, the cached file is immutable.
	func testUploadOfAnImmutableFileLeavesNoCopyBehind() async throws {
		let fixture = try createDatabaseFixture()
		let taskRecord = try fixture.register("First")
		try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: fixture.localURL.path)
		defer {
			try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: fixture.localURL.path)
		}
		let scratchFolders = try getScratchFolders()

		let item = try await fixture.execute(taskRecord, provider: fixture.respondingProvider())

		XCTAssertNil(item.uploadingError)
		try XCTAssertEqual(scratchFolders, getScratchFolders(), "Left a decrypted copy behind")
	}

	private func assertEditIsHeldBack(_ fixture: DatabaseFixture, cloud: CloudStub, expectedError: NSFileProviderError, file: StaticString = #filePath, line: UInt = #line) async throws {
		let scratchFolders = try getScratchFolders()

		let progressManager = InMemoryProgressManager()

		let item = try await fixture.execute(fixture.registerDelayed("Edit", basedOn: baseDate), provider: cloud.provider, progressManager: progressManager)

		XCTAssertFalse(cloud.requests.contains { $0.hasSuffix("/File Edit") }, "Sent the edit", file: file, line: line)
		XCTAssertEqual(true, progressManager.getProgress(for: fixture.itemIdentifier)?.isFinished, "The upload progress alert would wait forever", file: file, line: line)
		XCTAssertEqual(expectedError as NSError, item.uploadingError as NSError?, file: file, line: line)
		let taskRecord = try XCTUnwrap(fixture.getTaskRecord(), file: file, line: line)
		XCTAssertEqual(baseDate, taskRecord.baseCloudDate, file: file, line: line)
		try XCTAssertEqual(scratchFolders, getScratchFolders(), "Left a decrypted copy behind", file: file, line: line)
	}

	private func createComparisonFixture(cloudDate: Date?) throws -> (fixture: DatabaseFixture, cloud: CloudStub) {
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
		private let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskExecutorTests")

		init(localURL: URL, isPlaceholderItem: Bool = true) throws {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let itemMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: isPlaceholderItem)
			try ItemMetadataDBManager(database: database).cacheMetadata(itemMetadata)
			try self.init(database: database, localURL: localURL, itemID: XCTUnwrap(itemMetadata.id))
		}

		init(database: DatabaseQueue, localURL: URL, itemID: Int64) {
			self.database = database
			self.itemMetadataManager = ItemMetadataDBManager(database: database)
			self.cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: localURL.deletingLastPathComponent()))
			self.uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
			self.localURL = localURL
			self.itemID = itemID
		}

		/// An import whose upload failed on a name collision, and whose flag a listing of an earlier version cleared.
		static func migratedCollision(of content: String, localURL: URL) throws -> DatabaseFixture {
			let database = try DatabaseQueue()
			try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
			try Data(content.utf8).write(to: localURL)
			let itemID = try database.write { db in
				let itemID = try db.insertItemMetadataAtV5(name: "File", type: .file, statusCode: .uploadError)
				try db.execute(sql: "INSERT INTO uploadTasks (correspondingItem, lastFailedUploadDate, uploadErrorCode, uploadErrorDomain) VALUES (?, ?, ?, ?)", arguments: [itemID, Date(), NSFileProviderError.filenameCollision.rawValue, NSFileProviderErrorDomain])
				try db.execute(sql: "INSERT INTO cachedFiles (correspondingItem, localLastModifiedDate, localURL) VALUES (?, ?, ?)", arguments: [itemID, Date(), localURL])
				return itemID
			}
			try DatabaseHelper.migrate(database)
			return DatabaseFixture(database: database, localURL: localURL, itemID: itemID)
		}

		var itemIdentifier: NSFileProviderItemIdentifier {
			return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		}

		nonisolated func register(_ content: String) throws -> UploadTaskRecord {
			try Data(content.utf8).write(to: localURL)
			return try XCTUnwrap(uploadTaskManager.registerUpload(forItemWithID: itemID, localURL: localURL, lastModifiedDate: Date())).taskRecord
		}

		/// As a retry leaves an edit whose first upload failed.
		func registerDelayed(_ content: String, basedOn baseCloudDate: Date?) throws -> UploadTaskRecord {
			try Data(content.utf8).write(to: localURL)
			try cachedFileManager.cacheLocalFileInfo(for: itemID, localURL: localURL, lastModifiedDate: baseCloudDate)
			_ = try uploadTaskManager.recordFailure(forItemWithID: itemID, savedFileURL: localURL, error: NSFileProviderError(.serverUnreachable) as NSError)
			return try restart()
		}

		func restart() throws -> UploadTaskRecord {
			return try XCTUnwrap(uploadTaskManager.restartUpload(forItemWithID: itemID)).taskRecord
		}

		func getRow() throws -> ItemMetadata {
			return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: itemID))
		}

		/// Another item of the file's name, as a listing leaves it.
		func cacheNamesake() throws -> Int64 {
			let itemMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			try itemMetadataManager.cacheMetadata(itemMetadata)
			return try XCTUnwrap(itemMetadata.id)
		}

		func cacheDownload(_ content: String, lastModifiedDate: Date?) async throws {
			let downloadedFileURL = localURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
			try Data(content.utf8).write(to: downloadedFileURL)
			let contentHash = try await downloadedFileURL.contentHash()
			try await database.write { [itemID, localURL] db in
				try CachedFileDBManager.cacheDownloadedFileInfo(of: DownloadTaskRecord(correspondingItem: itemID, localURL: localURL), downloadedFileURL: downloadedFileURL, lastModifiedDate: lastModifiedDate, contentHash: contentHash, in: db)
				try CachedFileDBManager.publish(downloadedFileURL, at: localURL)
			}
		}

		nonisolated func requestDeletion(ofItemWithID id: Int64) throws -> DeletionTask {
			let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
			return try deletionTaskManager.createTask(for: itemMetadata, cloudPath: CloudPath("/File"))
		}

		func executeDeletion(_ deletionTask: DeletionTask, provider: CloudProvider) async throws {
			let dependency = WorkflowDependencyFactory().createDependency(forItemWithID: deletionTask.taskRecord.correspondingItem, changeKind: .deletion)
			try await DeletionTaskExecutor(provider: provider, itemMetadataManager: itemMetadataManager, deletionTaskManager: deletionTaskManager, reparentTaskManager: ReparentTaskDBManager(database: database), uploadTaskManager: uploadTaskManager, moveLeftoverLock: nil, dependency: dependency).execute(task: deletionTask)
		}

		private nonisolated var deletionTaskManager: DeletionTaskDBManager {
			return DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: localURL.deletingLastPathComponent()))
		}

		func listFolder(provider: CloudProvider) async throws -> [FileProviderItem] {
			let rootMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue))
			let taskExecutor = try ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, reparentTaskManager: ReparentTaskDBManager(database: database), deletionTaskManager: deletionTaskManager)
			return try await taskExecutor.execute(task: ItemEnumerationTask(taskRecord: ItemEnumerationTaskRecord(correspondingItem: XCTUnwrap(rootMetadata.id), pageToken: nil), itemMetadata: rootMetadata, cloudPath: CloudPath("/"))).items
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

		func execute(_ taskRecord: UploadTaskRecord, itemMetadata: ItemMetadata? = nil, cloudPath: CloudPath = CloudPath("/File"), provider: CloudProvider, progressManager: ProgressManagerType = InMemoryProgressManager.shared, isMoveWaiting: Bool = false, onCloudVersionCopied: (@Sendable (Int64) -> Void)? = nil) async throws -> FileProviderItem {
			let dependencyFactory = WorkflowDependencyFactory()
			let dependency = dependencyFactory.createDependency(forItemWithID: itemID)
			if isMoveWaiting {
				_ = dependencyFactory.createDependency(forItemWithID: itemID, changeKind: .move)
			}
			let taskExecutor = try UploadTaskExecutor(domainIdentifier: .test, provider: LostFolderGuard(provider: provider, itemMetadataManager: itemMetadataManager, itemID: itemID, position: itemMetadataManager.getCloudPosition(ofItemWithID: itemID)), cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, uploadTaskManager: uploadTaskManager, reparentTaskManager: ReparentTaskDBManager(database: database), dependency: dependency, limiter: ConcurrencyLimiter(label: "Test Uploads", maxConcurrentOperations: 1), progressManager: progressManager, onCloudVersionCopied: onCloudVersionCopied)
			let itemMetadata = try XCTUnwrap(itemMetadata ?? itemMetadataManager.getCloudPosition(ofItemWithID: itemID).itemMetadata)
			return try await taskExecutor.execute(task: UploadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil))
		}
	}

	// MARK: - New Files

	func testInterruptedImportRecognizesItsOwnFile() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "First", lastModifiedDate: newerDate))

		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		XCTAssertEqual(["fetch /File", "download /File"], cloud.requests)
		try assertUploaded(item, in: fixture)
		let listedItems = try await fixture.listFolder(provider: cloud.provider)
		XCTAssertEqual([fixture.itemIdentifier], listedItems.map(\.itemIdentifier), "Files would show the file twice")
	}

	func testInterruptedImportThatWasSavedAgainReplacesItsOwnFile() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "First", lastModifiedDate: newerDate))

		let item = try await fixture.execute(fixture.register("Second"), provider: cloud.provider)

		XCTAssertEqual(["fetch /File", "download /File", "replace /File Second"], cloud.requests)
		try assertUploaded(item, in: fixture)
	}

	func testInterruptedImportDoesNotRecognizeItsOwnFileInAnOutdatedDownload() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "Foreign", lastModifiedDate: newerDate))
		serveOutdatedContents("First", from: cloud)

		let item = try await fixture.execute(fixture.register("Second"), provider: cloud.provider)

		XCTAssertEqual(["fetch /File"], cloud.requests)
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)
		XCTAssert(try fixture.getRow().isPlaceholderItem)
	}

	func testInterruptedImportOfAnEmptyFileRecognizesItsOwnFile() async throws {
		let (fixture, cloud) = try await createInterruptedImport(of: "", leaving: CloudStub.File(content: ""))

		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		XCTAssertEqual(["fetch /File", "download /File"], cloud.requests)
		try assertUploaded(item, in: fixture)
	}

	func testInterruptedImportThatMeetsSomethingElseLeavesItAlone() async throws {
		for otherItem in [CloudStub.File(content: "Other"), CloudStub.File(itemType: .folder)] {
			let (fixture, cloud) = try await createInterruptedImport(leaving: otherItem)

			let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

			XCTAssert(cloud.uploads.isEmpty)
			try assertCollided(item, in: fixture)
			XCTAssertEqual(otherItem.content, cloud[filePath]?.content)
		}
	}

	func testInterruptedImportWhoseFileIsGoneIsCreated() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: nil)
		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)
		XCTAssertEqual(["fetch /File", "create /File First"], cloud.requests)
		try assertUploaded(item, in: fixture)

		let (otherFixture, otherCloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "First"))
		otherCloud.onRequest { [unowned otherCloud, filePath] request in
			if request == "download /File" {
				otherCloud[filePath] = nil
			}
		}
		let otherItem = try await otherFixture.execute(otherFixture.restart(), provider: otherCloud.provider)
		XCTAssertEqual(["fetch /File", "download /File", "create /File First"], otherCloud.requests)
		try assertUploaded(otherItem, in: otherFixture)
	}

	func testTransferThatArrivesLateIsRecognizedByTheNextAttempt() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: nil)
		cloud.onRequest { [unowned cloud, filePath] request in
			if request == "create /File Second" {
				cloud[filePath] = CloudStub.File(content: "First")
			}
		}

		let refusedItem = try await fixture.execute(fixture.register("Second"), provider: cloud.provider)
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, refusedItem.uploadingError as NSError?, "Only the next attempt can tell whose file it is")

		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)
		XCTAssertEqual("replace /File Second", cloud.requests.last)
		try assertUploaded(item, in: fixture)
	}

	func testLostConnectionDuringTheRecoveryKeepsTheClaim() async throws {
		for lostRequest in ["fetch /File", "download /File"] {
			let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "First"))
			cloud.onRequest { request in
				if request == lostRequest {
					throw CloudProviderError.noInternetConnection
				}
			}

			let heldBackItem = try await fixture.execute(fixture.restart(), provider: cloud.provider)
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, heldBackItem.uploadingError as NSError?)
			XCTAssert(try fixture.getRow().isPlaceholderItem)
			XCTAssert(cloud.uploads.isEmpty)

			cloud.onRequest { _ in }
			try await assertUploaded(fixture.execute(fixture.restart(), provider: cloud.provider), in: fixture)
		}
	}

	func testEmptyRemainderOfAnInterruptedImportIsLeftToTheProvider() async throws {
		for providerReplacesIt in [true, false] {
			let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: ""))
			cloud.onRequest { [unowned cloud, filePath] request in
				if request == "download /File" {
					throw CryptoError.unauthenticCiphertext
				}
				if request == "create /File First", providerReplacesIt {
					cloud[filePath] = nil
				}
			}

			let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

			XCTAssertEqual(["fetch /File", "download /File", "create /File First"], cloud.requests)
			if providerReplacesIt {
				try assertUploaded(item, in: fixture)
			} else {
				XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)
			}
		}
	}

	func testDamagedRemainderThatHoldsSomethingIsReportedWithoutAnUpload() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "Fir"))
		let contentHash = try fixture.getTaskRecord()?.baseContentHash
		cloud.onRequest { request in
			if request == "download /File" {
				throw CryptoError.unauthenticCiphertext
			}
		}

		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		XCTAssertEqual(["fetch /File", "download /File"], cloud.requests)
		XCTAssertEqual(CryptoError.unauthenticCiphertext as NSError, item.error as NSError?)
		XCTAssertNotNil(item.uploadingError)
		XCTAssertEqual(contentHash, try fixture.getTaskRecord()?.baseContentHash)
	}

	func testNewFileBesideAnotherItemOfItsNameSendsNothing() async throws {
		for cloudFile in [CloudStub.File(content: "First"), nil] {
			let (fixture, cloud) = try await createInterruptedImport(leaving: cloudFile)
			let namesakeID = try fixture.cacheNamesake()
			let namesake = try fixture.itemMetadataManager.getCachedMetadata(for: namesakeID)

			let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

			XCTAssert(cloud.requests.isEmpty)
			try assertCollided(item, in: fixture)
			XCTAssertEqual(namesake, try fixture.itemMetadataManager.getCachedMetadata(for: namesakeID))

			try await fixture.executeDeletion(fixture.requestDeletion(ofItemWithID: fixture.itemID), provider: cloud.provider)
			XCTAssert(cloud.requests.isEmpty, "Deleted the other item's file")
			XCTAssertNotNil(try fixture.itemMetadataManager.getCachedMetadata(for: namesakeID))
		}
	}

	func testDeletionOfTheOtherItemLeavesTheNewFileAlone() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "Other"))
		let namesakeID = try fixture.cacheNamesake()
		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		try await fixture.executeDeletion(fixture.requestDeletion(ofItemWithID: namesakeID), provider: cloud.provider)

		XCTAssertEqual(["delete /File"], cloud.requests)
		XCTAssertNil(try fixture.itemMetadataManager.getCachedMetadata(for: namesakeID))
		try assertCollided(item, in: fixture)
		XCTAssertEqual("First", try String(contentsOf: fixture.localURL, encoding: .utf8))
		_ = try await fixture.execute(fixture.restart(), provider: cloud.provider)
		XCTAssertEqual("First", cloud[filePath]?.content)
	}

	/// Earlier app versions downloaded the cloud's file when an import was opened whose bytes had never been copied.
	func testImportNeverClaimsAnotherItemsFileThatItDownloaded() async throws {
		let registrations: [(String, (DatabaseFixture) throws -> UploadTaskRecord)] = [
			("create /File Edit", { try $0.register("Edit") }),
			("create /File Other", { fixture in
				_ = try fixture.uploadTaskManager.recordFailure(forItemWithID: fixture.itemID, savedFileURL: fixture.localURL, error: NSFileProviderError(.noSuchItem) as NSError)
				return try fixture.restart()
			})
		]
		for (expectedRequest, registerSave) in registrations {
			let fixture = try createDatabaseFixture()
			let cloud = CloudStub()
			cloud[filePath] = CloudStub.File(content: "Other", lastModifiedDate: baseDate)
			try await fixture.cacheDownload("Other", lastModifiedDate: baseDate)

			let item = try await fixture.execute(registerSave(fixture), provider: cloud.provider)

			XCTAssertEqual([expectedRequest], cloud.requests)
			try assertCollided(item, in: fixture)
			XCTAssertEqual("Other", cloud[filePath]?.content)
			try FileManager.default.removeItem(at: fixture.localURL)
		}
	}

	func testDeletionRequestedDuringTheRecoveryKeepsTheFileUnclaimed() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "First"))
		let deletionTask = OSAllocatedUnfairLock<DeletionTask?>(uncheckedState: nil)
		cloud.onRequest { request in
			if request == "download /File" {
				let requestedDeletion = try fixture.requestDeletion(ofItemWithID: fixture.itemID)
				deletionTask.withLockUnchecked { $0 = requestedDeletion }
			}
		}

		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)

		try await fixture.executeDeletion(XCTUnwrap(deletionTask.withLockUnchecked { $0 }), provider: cloud.provider)
		XCTAssertEqual("First", cloud[filePath]?.content, "Deleted a file whose upload was never confirmed")
	}

	func testDeletionRequestedDuringTheUploadDeletesTheCreatedFile() async throws {
		let fixture = try createDatabaseFixture()
		let cloud = CloudStub()
		let deletionTask = OSAllocatedUnfairLock<DeletionTask?>(uncheckedState: nil)
		cloud.onRequest { request in
			if request == "create /File First" {
				let requestedDeletion = try fixture.requestDeletion(ofItemWithID: fixture.itemID)
				deletionTask.withLockUnchecked { $0 = requestedDeletion }
			}
		}
		_ = try await fixture.execute(fixture.register("First"), provider: cloud.provider)

		try await fixture.executeDeletion(XCTUnwrap(deletionTask.withLockUnchecked { $0 }), provider: cloud.provider)

		XCTAssertNil(cloud[filePath])
	}

	func testSaveDuringARefusedUploadDoesNotClaimTheOtherFile() async throws {
		let fixture = try createDatabaseFixture()
		let cloud = CloudStub()
		cloud[filePath] = CloudStub.File(content: "First")
		cloud.onRequest { request in
			if request == "create /File First" {
				_ = try fixture.register("Second")
			}
		}
		_ = try await fixture.execute(fixture.register("First"), provider: cloud.provider)

		let item = try await fixture.execute(XCTUnwrap(fixture.getTaskRecord()), provider: cloud.provider)

		XCTAssertEqual(["create /File First", "create /File Second"], cloud.requests)
		try assertCollided(item, in: fixture)
		XCTAssertEqual("First", cloud[filePath]?.content)
	}

	/// Retry is offered while the upload runs, and takes over what the refused upload had recorded.
	func testRetryDuringARefusedUploadNeverClaimsAFileOfTheSameContents() async throws {
		let fixture = try createDatabaseFixture()
		let cloud = CloudStub()
		cloud[filePath] = CloudStub.File(content: "First")
		cloud.onRequest { [uploadTaskManager = fixture.uploadTaskManager, itemID = fixture.itemID] request in
			if request == "create /File First" {
				_ = try uploadTaskManager.restartUpload(forItemWithID: itemID)
			}
		}
		_ = try await fixture.execute(fixture.register("First"), provider: cloud.provider)
		XCTAssertNil(try fixture.getTaskRecord()?.uploadErrorCode, "The Retry is still to be sent")

		try await assertNeverClaims(CloudStub.File(content: "First"), fixture, cloud: cloud)
	}

	/// The hash would say that this content was sent.
	func testImportThatWasNeverSentNeverClaimsAFileOfTheSameContents() async throws {
		let fixture = try createDatabaseFixture()
		let refusingProvider = CloudProviderErrorMock()
		refusingProvider.uploadFileResponse = { _, _, _ in
			throw CloudProviderError.invalidPath
		}

		let refusedItem = try await fixture.execute(fixture.register("First"), provider: refusingProvider)

		XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, refusedItem.uploadingError as NSError?)
		XCTAssertNil(try fixture.getTaskRecord()?.baseContentHash)
		let cloud = CloudStub()
		cloud[filePath] = CloudStub.File(content: "First")
		try await assertCollided(fixture.execute(fixture.restart(), provider: cloud.provider), in: fixture)
		try await assertNeverClaims(CloudStub.File(content: "First"), fixture, cloud: cloud)
	}

	/// The file of the first attempt can still arrive, and only its hash tells that it is the item's own.
	func testInterruptedImportWhoseNextAttemptWasNeverSentKeepsItsHash() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: nil)
		let earlierContentHash = try fixture.getTaskRecord()?.baseContentHash
		cloud.onRequest { request in
			if request == "create /File Second" {
				throw CloudProviderError.invalidPath
			}
		}

		_ = try await fixture.execute(fixture.register("Second"), provider: cloud.provider)

		XCTAssertEqual("create /File Second", cloud.requests.last)
		XCTAssertEqual(earlierContentHash, try fixture.getTaskRecord()?.baseContentHash)
	}

	/// Equal contents prove nothing once the cloud refused the first upload.
	func testCollidedImportNeverClaimsAFileOfTheSameContents() async throws {
		let fixture = try createDatabaseFixture()
		let cloud = CloudStub()
		cloud[filePath] = CloudStub.File(content: "First")
		try await assertCollided(fixture.execute(fixture.register("First"), provider: cloud.provider), in: fixture)

		try await assertNeverClaims(CloudStub.File(content: "First"), fixture, cloud: cloud)
	}

	func testImportThatCollidedBeforeTheUpdateNeverClaimsAFileOfTheSameContents() async throws {
		let fixture = try DatabaseFixture.migratedCollision(of: "First", localURL: tmpDirectory.appendingPathComponent("File", isDirectory: false))
		let cloud = CloudStub()
		cloud[filePath] = CloudStub.File(content: "First")

		try await assertNeverClaims(CloudStub.File(content: "First"), fixture, cloud: cloud)
	}

	func testInterruptedImportThatCollidedNeverClaimsAFileThatHoldsItsContentsLater() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "Other"))
		try await assertCollided(fixture.execute(fixture.restart(), provider: cloud.provider), in: fixture)
		cloud[filePath] = CloudStub.File(content: "First")

		try await assertNeverClaims(CloudStub.File(content: "First"), fixture, cloud: cloud)
	}

	func testCollidedImportNeverClaimsTheOtherFileAfterItsContentsWereSavedAsWell() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: CloudStub.File(content: "Other"))
		try await assertCollided(fixture.execute(fixture.restart(), provider: cloud.provider), in: fixture)

		try await assertCollided(fixture.execute(fixture.register("Other"), provider: cloud.provider), in: fixture)

		XCTAssertEqual(["fetch /File", "download /File", "create /File Other"], cloud.requests)
	}

	/// A Retry without a connection, an unlock, an edit and a deletion leave the other file as it is.
	private func assertNeverClaims(_ otherFile: CloudStub.File, _ fixture: DatabaseFixture, cloud: CloudStub, file: StaticString = #filePath, line: UInt = #line) async throws {
		cloud.onRequest { _ in
			throw CloudProviderError.noInternetConnection
		}
		_ = try await fixture.execute(fixture.restart(), provider: cloud.provider)
		cloud.onRequest { _ in }
		try await assertCollided(fixture.execute(fixture.restart(), provider: cloud.provider), in: fixture, file: file, line: line)
		try await assertCollided(fixture.execute(fixture.register("Edit"), provider: cloud.provider), in: fixture, file: file, line: line)

		XCTAssertEqual(otherFile.content, cloud[filePath]?.content, file: file, line: line)
		try await fixture.executeDeletion(fixture.requestDeletion(ofItemWithID: fixture.itemID), provider: cloud.provider)
		XCTAssertEqual(otherFile.content, cloud[filePath]?.content, "Deleted another item's file", file: file, line: line)
	}

	/// After a forced lock, an old adapter's upload can be refused while the new one looks at the cloud.
	func testClaimThatChangedDuringTheRecoverySendsNothing() async throws {
		let (fixture, cloud) = try await createInterruptedImport(leaving: nil)
		let contentHash = try XCTUnwrap(fixture.getTaskRecord()?.baseContentHash)
		cloud.onRequest { [uploadTaskManager = fixture.uploadTaskManager, itemID = fixture.itemID] request in
			if request == "fetch /File" {
				try uploadTaskManager.replaceSentContentHash(contentHash, with: "", forItemWithID: itemID)
			}
		}

		let item = try await fixture.execute(fixture.restart(), provider: cloud.provider)

		XCTAssertEqual(["fetch /File"], cloud.requests)
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, item.uploadingError as NSError?)
		XCTAssertEqual("", try fixture.getTaskRecord()?.baseContentHash)
	}

	/// The upload breaks off without an answer, and the cloud then holds `cloudFile`. The requests until then are left out.
	private func createInterruptedImport(of content: String = "First", leaving cloudFile: CloudStub.File?) async throws -> (fixture: DatabaseFixture, cloud: CloudStub) {
		let fixture = try DatabaseFixture(localURL: tmpDirectory.appendingPathComponent(UUID().uuidString, isDirectory: false))
		let interruptedProvider = CloudProviderErrorMock()
		interruptedProvider.uploadFileResponse = { _, _, _ in
			throw CloudProviderError.noInternetConnection
		}
		_ = try await fixture.execute(fixture.register(content), provider: interruptedProvider)
		XCTAssertNotNil(try fixture.getTaskRecord()?.baseContentHash)
		let cloud = CloudStub()
		cloud[filePath] = cloudFile
		return (fixture, cloud)
	}

	private func assertUploaded(_ item: FileProviderItem, in fixture: DatabaseFixture, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertNil(item.uploadingError, file: file, line: line)
		XCTAssertEqual(.isUploaded, item.metadata.statusCode, file: file, line: line)
		XCTAssertFalse(try fixture.getRow().isPlaceholderItem, file: file, line: line)
		XCTAssertNil(try fixture.getTaskRecord(), file: file, line: line)
	}

	private func assertCollided(_ item: FileProviderItem, in fixture: DatabaseFixture, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertEqual(NSFileProviderError(.filenameCollision) as NSError, item.uploadingError as NSError?, file: file, line: line)
		XCTAssert(try fixture.getRow().isPlaceholderItem, "A deletion would take the other item with it", file: file, line: line)
		XCTAssertEqual("", try fixture.getTaskRecord()?.baseContentHash, "A later attempt could claim the other item's file", file: file, line: line)
	}

	private func assertUploadErrorReported(by updatedItem: FileProviderItem, expectedError: NSError, itemMetadata: ItemMetadata, localURL: URL?, file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertEqual(expectedError, updatedItem.error as NSError?, file: file, line: line)
		XCTAssertNotNil(updatedItem.uploadingError, "Files offers no Retry without the error", file: file, line: line)
		XCTAssertEqual(ItemStatus.uploadError, updatedItem.metadata.statusCode, file: file, line: line)
		XCTAssertEqual(localURL, updatedItem.localURL, file: file, line: line)

		let recordedFailure = uploadTaskManagerMock.recordFailureReceivedInvocations.last
		XCTAssertEqual(itemMetadata.id, recordedFailure?.taskRecord?.correspondingItem, file: file, line: line)
		XCTAssertEqual(expectedError, recordedFailure?.error, file: file, line: line)
		try assertPersisted(itemMetadata, statusCode: .uploadError, file: file, line: line)
	}

	private func createTaskExecutor(provider: CloudProvider, progressManager: ProgressManagerType = InMemoryProgressManager.shared) throws -> UploadTaskExecutor {
		let dependency = WorkflowDependencyFactory().createDependency(forItemWithID: 2)
		return try UploadTaskExecutor(domainIdentifier: .test, provider: LostFolderGuard(provider: provider, itemMetadataManager: metadataManagerMock, itemID: 2, position: metadataManagerMock.getCloudPosition(ofItemWithID: 2)), cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, uploadTaskManager: uploadTaskManagerMock, reparentTaskManager: reparentTaskManagerMock, dependency: dependency, limiter: ConcurrencyLimiter(label: "Test Uploads", maxConcurrentOperations: 1), progressManager: progressManager)
	}

	/// @unchecked Sendable: adds no state to `CustomCloudProviderMock`
	private class CloudProviderUploadInconsistencyMock: CustomCloudProviderMock, @unchecked Sendable {
		@concurrent
		override func uploadFile(from localURL: URL, to cloudPath: CloudPath, mode _: CloudUploadMode, progress _: Progress?, onTaskCreation _: URLSessionUploadTaskCreationHook?) async throws -> CloudItemMetadata {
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
