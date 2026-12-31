//
//  DownloadTaskExecutorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 25.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import os
import XCTest
@testable import CryptomatorFileProvider

class DownloadTaskExecutorTests: CloudTaskExecutorTestCase {
	func testDownloadFile() async throws {
		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)
		let cloudPath = CloudPath("/File 1")
		let itemID: Int64 = 2

		let itemMetadata = ItemMetadata(id: itemID, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		metadataManagerMock.cachedMetadata[itemID] = itemMetadata

		let downloadTaskRecord = try DownloadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), localURL: localURL)
		let downloadTask = DownloadTask(taskRecord: downloadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let taskExecutor = createTaskExecutor(provider: cloudProviderMock)

		_ = try await taskExecutor.execute(task: downloadTask)
		let localContent = try Data(contentsOf: localURL)
		XCTAssertEqual(cloudProviderMock.files[cloudPath.path], localContent)
		let localCachedFileInfo = cachedFileManagerMock.cachedLocalFileInfo[itemID]
		XCTAssertNotNil(localCachedFileInfo)
		let lastModifiedDate = localCachedFileInfo?.lastModifiedDate
		XCTAssertNotNil(lastModifiedDate)
		XCTAssertEqual(cloudProviderMock.lastModifiedDate[cloudPath.path], lastModifiedDate)
		try assertPersisted(itemMetadata, statusCode: .isUploaded)
		let contentHash = try await localURL.contentHash()
		XCTAssertEqual([contentHash], downloadTaskManagerMock.finishDownloadReceivedInvocations.map(\.contentHash))
	}

	func testDownloadWhoseFileCannotBeHashedIsPublishedWithoutAHash() async throws {
		let itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)
		let provider = CloudProviderErrorMock()
		provider.downloadFileResponse = { cloudPath, localURL in
			try Data("Content".utf8).write(to: localURL)
			try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: localURL.path)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 7)
		}
		let downloadTask = DownloadTask(taskRecord: DownloadTaskRecord(correspondingItem: 2, localURL: localURL), itemMetadata: itemMetadata, cloudPath: CloudPath("/File 1"), onURLSessionTaskCreation: nil)
		try Data("Old".utf8).write(to: localURL)

		_ = try await createTaskExecutor(provider: provider).execute(task: downloadTask)

		XCTAssertEqual([nil], downloadTaskManagerMock.finishDownloadReceivedInvocations.map(\.contentHash))
		XCTAssertEqual(["localItem.txt"], try FileManager.default.contentsOfDirectory(atPath: tmpDirectory.path), "Left a decrypted file behind")
	}

	func testDownloadFileForwardsTaskCreationHookToProvider() async throws {
		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)
		let cloudPath = CloudPath("/File 1")
		let itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.downloadFileResponse = { cloudPath, localURL in
			try Data("File 1 content".utf8).write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 14)
		}

		let hookInvoked = XCTestExpectation(description: "Task creation hook invoked")
		let downloadTaskRecord = DownloadTaskRecord(correspondingItem: 2, localURL: localURL)
		let downloadTask = DownloadTask(taskRecord: downloadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: { _ in
			hookInvoked.fulfill()
		})

		_ = try await createTaskExecutor(provider: errorCloudProviderMock).execute(task: downloadTask)
		let receivedHook = try XCTUnwrap(errorCloudProviderMock.downloadFileReceivedOnTaskCreation)
		try await receivedHook(URLSession.shared.downloadTask(with: XCTUnwrap(URL(string: "https://example.com/"))))
		await fulfillment(of: [hookInvoked], timeout: 120.0)
	}

	func testDownloadFileFailWithSameErrorAsProvider() async throws {
		let localURL = tmpDirectory.appendingPathComponent("itemNotFound.txt", isDirectory: false)
		let cloudPath = CloudPath("/itemNotFound.txt")

		let itemMetadata = ItemMetadata(id: 3, name: "itemNotFound.txt", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.downloadFileResponse = { _, _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let downloadTaskRecord = try DownloadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), localURL: localURL)
		let downloadTask = DownloadTask(taskRecord: downloadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		let taskExecutor = createTaskExecutor(provider: errorCloudProviderMock)

		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: downloadTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.cachedMetadata.isEmpty, "Unexpected change of cached metadata.")
	}

	func testCancellingDownloadCancelsItsURLSessionTask() async throws {
		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)
		let cloudPath = CloudPath("/File 1")
		let itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let urlSessionTask = try makeURLSessionTask()
		let downloadStarted = XCTestExpectation(description: "Download started")
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.downloadFileResponse = { [errorCloudProviderMock] _, _ in
			try await errorCloudProviderMock.downloadUntilCancelled(urlSessionTask, started: downloadStarted)
		}
		let downloadTaskRecord = DownloadTaskRecord(correspondingItem: 2, localURL: localURL)
		let downloadTask = DownloadTask(taskRecord: downloadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)
		let taskExecutor = createTaskExecutor(provider: errorCloudProviderMock)

		let download = Task {
			try await taskExecutor.execute(task: downloadTask)
		}
		await fulfillment(of: [downloadStarted], timeout: 120.0)
		download.cancel()

		await XCTAssertThrowsAsyncError(try await download.value) { error in
			XCTAssert(error is CancellationError, "Threw the wrong error: \(error)")
		}
		XCTAssertNotEqual(.suspended, urlSessionTask.state)
	}

	func testFailedDownloadReleasesItsPermit() async throws {
		let limiter = ConcurrencyLimiter(label: "Test Downloads", maxConcurrentOperations: 1)
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.downloadFileResponse = { _, _ in
			throw CloudProviderError.noInternetConnection
		}
		let failingItemMetadata = ItemMetadata(id: 3, name: "File 2", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let failingTaskRecord = DownloadTaskRecord(correspondingItem: 3, localURL: tmpDirectory.appendingPathComponent("failing.txt", isDirectory: false))
		let failingTask = DownloadTask(taskRecord: failingTaskRecord, itemMetadata: failingItemMetadata, cloudPath: CloudPath("/File 2"), onURLSessionTaskCreation: nil)
		await XCTAssertThrowsAsyncError(try await createTaskExecutor(provider: errorCloudProviderMock, limiter: limiter).execute(task: failingTask))

		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)
		let itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let taskRecord = DownloadTaskRecord(correspondingItem: 2, localURL: localURL)
		let task = DownloadTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: CloudPath("/File 1"), onURLSessionTaskCreation: nil)
		let taskExecutor = createTaskExecutor(provider: cloudProviderMock, limiter: limiter)
		let finished = XCTestExpectation(description: "Second download finished")
		let secondDownload = Task {
			defer { finished.fulfill() }
			return try await taskExecutor.execute(task: task)
		}
		let result = await XCTWaiter().fulfillment(of: [finished], timeout: 120.0)
		XCTAssertEqual(.completed, result, "The second download never got a permit")
		guard result == .completed else {
			return
		}
		let item = try await secondDownload.value
		XCTAssertEqual(localURL, item.localURL)
	}

	func testDownloadCachesLastModifiedDateReturnedByDownloadWithoutFetchingMetadata() async throws {
		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)
		let cloudPath = CloudPath("/File 1")
		let downloadedLastModifiedDate = Date(timeIntervalSince1970: 100)
		let fetchedLastModifiedDate = Date(timeIntervalSince1970: 200)
		let fetchItemMetadataCallsCount = OSAllocatedUnfairLock(initialState: 0)
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.fetchItemMetadataResponse = { cloudPath in
			fetchItemMetadataCallsCount.withLock { $0 += 1 }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: fetchedLastModifiedDate, size: 14)
		}
		errorCloudProviderMock.downloadFileResponse = { cloudPath, localURL in
			try Data("File 1 content".utf8).write(to: localURL, options: .withoutOverwriting)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: downloadedLastModifiedDate, size: 14)
		}
		let itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		let downloadTaskRecord = DownloadTaskRecord(correspondingItem: 2, localURL: localURL)
		let downloadTask = DownloadTask(taskRecord: downloadTaskRecord, itemMetadata: itemMetadata, cloudPath: cloudPath, onURLSessionTaskCreation: nil)

		_ = try await createTaskExecutor(provider: errorCloudProviderMock).execute(task: downloadTask)

		XCTAssertEqual(0, fetchItemMetadataCallsCount.withLock { $0 })
		XCTAssertEqual(downloadedLastModifiedDate, cachedFileManagerMock.cachedLocalFileInfo[2]?.lastModifiedDate)
	}

	func testDownloadReturnsTheFinishedRowWithItsCachedFile() async throws {
		let itemMetadata = cacheItemMetadata()
		itemMetadata.lastModifiedDate = cloudProviderMock.lastModifiedDate["/File 1"] ?? nil
		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)

		let item = try await createTaskExecutor(provider: cloudProviderMock).execute(task: createTask(for: itemMetadata, localURL: localURL))

		XCTAssertEqual(localURL, item.localURL)
		XCTAssert(item.newestVersionLocallyCached)
		XCTAssertEqual(itemMetadata, item.metadata)
	}

	/// Until the database decides, a file at the item's URL could take the place of an edit or pass for one.
	func testDownloadArrivesOutsideTheItemsFolderAndLeavesNothingBehind() async throws {
		let itemMetadata = cacheItemMetadata()
		let localURL = tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)
		let outcomes: [(String, () -> Void)] = [
			("published", {}),
			("kept an edit", { [downloadTaskManagerMock] in
				downloadTaskManagerMock!.finishDownloadClosure = { _, _ in FinishedDownload(itemMetadata: itemMetadata, outcome: .keptEdit(registeredUpload: nil)) }
			}),
			("not finished", { [downloadTaskManagerMock] in downloadTaskManagerMock!.finishDownloadThrowableError = CloudTaskTestError.correctPassthrough }),
			("broken off", {})
		]
		for (description, prepare) in outcomes {
			for replacesAFile in [false, true] {
				let message = "\(description), replaces a file: \(replacesAFile)"
				prepare()
				try? FileManager.default.removeItem(at: localURL)
				if replacesAFile {
					try Data("Old".utf8).write(to: localURL)
				}
				let expectedContent = description == "published" ? "Downloaded" : replacesAFile ? "Old" : nil
				let destination = OSAllocatedUnfairLock<URL?>(initialState: nil)
				let provider = CloudProviderErrorMock()
				provider.downloadFileResponse = { cloudPath, downloadURL in
					destination.withLock { $0 = downloadURL }
					try Data("Downloaded".utf8).write(to: downloadURL)
					if description == "broken off" {
						throw CancellationError()
					}
					return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 10)
				}

				_ = try? await createTaskExecutor(provider: provider).execute(task: createTask(for: itemMetadata, localURL: localURL))

				let scratchFolder = try XCTUnwrap(destination.withLock { $0 }, message).deletingLastPathComponent()
				XCTAssertNotEqual(tmpDirectory.standardizedFileURL, scratchFolder.standardizedFileURL, message)
				XCTAssertFalse(FileManager.default.fileExists(atPath: scratchFolder.path), "Left a decrypted file behind, \(message)")
				XCTAssertEqual(expectedContent, try? String(contentsOf: localURL, encoding: .utf8), message)
			}
		}
	}

	func testDownloadThatKeptAnEditReturnsItsUploadError() async throws {
		let itemMetadata = cacheItemMetadata()
		itemMetadata.statusCode = .uploadError
		let uploadError = NSFileProviderError(.serverUnreachable) as NSError
		uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: uploadError.code, uploadErrorDomain: uploadError.domain)
		downloadTaskManagerMock.finishDownloadClosure = { _, _ in
			FinishedDownload(itemMetadata: itemMetadata, outcome: .keptEdit(registeredUpload: nil))
		}

		let outcomes = OSAllocatedUnfairLock(initialState: [FinishedDownload.Outcome]())

		let item = try await createTaskExecutor(provider: cloudProviderMock, onFinish: { outcome in
			outcomes.withLock { $0.append(outcome) }
		}).execute(task: createTask(for: itemMetadata, localURL: tmpDirectory.appendingPathComponent("localItem.txt", isDirectory: false)))

		XCTAssertEqual(uploadError, item.uploadingError as NSError?, "Files offers no Retry without the error")
		let reportedOutcomes = outcomes.withLock { $0 }
		XCTAssertEqual(1, reportedOutcomes.count)
		guard case .keptEdit(registeredUpload: nil) = reportedOutcomes.first else {
			return XCTFail("Reported \(reportedOutcomes)")
		}
	}

	private func cacheItemMetadata() -> ItemMetadata {
		let itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[2] = itemMetadata
		return itemMetadata
	}

	private func createTask(for itemMetadata: ItemMetadata, localURL: URL) -> DownloadTask {
		return DownloadTask(taskRecord: DownloadTaskRecord(correspondingItem: 2, localURL: localURL), itemMetadata: itemMetadata, cloudPath: CloudPath("/File 1"), onURLSessionTaskCreation: nil)
	}

	private func createTaskExecutor(provider: CloudProvider, limiter: ConcurrencyLimiter = ConcurrencyLimiter(label: "Test Downloads", maxConcurrentOperations: 1), onFinish: @escaping FinishedDownloadHandler = { _ in }) -> DownloadTaskExecutor {
		return DownloadTaskExecutor(domainIdentifier: .test, provider: provider, downloadTaskManager: downloadTaskManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, limiter: limiter, onFinish: onFinish)
	}
}

extension DownloadTaskRecord: Equatable {
	public static func == (lhs: DownloadTaskRecord, rhs: DownloadTaskRecord) -> Bool {
		return lhs.correspondingItem == rhs.correspondingItem && lhs.localURL == rhs.localURL
	}
}
