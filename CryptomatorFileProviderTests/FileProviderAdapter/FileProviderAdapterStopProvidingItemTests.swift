//
//  FileProviderAdapterStopProvidingItemTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import os
import XCTest
@testable import CryptomatorFileProvider

class FileProviderAdapterStopProvidingItemTests: FileProviderAdapterTestCase {
	private let itemID: Int64 = 2
	private let content = Data("File content".utf8)
	private let cloudDate = Date(timeIntervalSince1970: 10)
	private lazy var itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
	private lazy var url = tmpDirectory.appendingPathComponent("\(itemID)/File 1")

	override func setUp() async throws {
		try await super.setUp()
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: itemID, name: "File 1", type: .file, size: content.count, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: false)
	}

	func testStopProvidingItemCancelsItsRunningDownload() async throws {
		let urlSessionTask = try makeURLSessionTask()
		let downloadStarted = XCTestExpectation(description: "Download started")
		let provider = CloudProviderErrorMock()
		provider.downloadFileResponse = { [provider] _, _ in
			try await provider.downloadUntilCancelled(urlSessionTask, started: downloadStarted)
		}
		let adapter = createAdapter(provider: provider)

		let result = startProvidingItem(at: url, with: adapter)
		await fulfillment(of: [downloadStarted], timeout: 120.0)
		adapter.stopProvidingItem(at: url)

		await fulfillment(of: [result.completed], timeout: 120.0)
		let error = result.error.withLock { $0 }
		XCTAssertEqual(.userCancelled, (error as? CocoaError)?.code, "Completed with the wrong error: \(String(describing: error))")
		XCTAssertNotEqual(.suspended, urlSessionTask.state)
		XCTAssertEqual([itemID], downloadTaskManagerMock.removedTasks.map(\.correspondingItem))
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
	}

	func testStartProvidingItemAfterStopDownloadsTheItem() async throws {
		let urlSessionTask = try makeURLSessionTask()
		let downloadStarted = XCTestExpectation(description: "First download started")
		let downloadCount = OSAllocatedUnfairLock(initialState: 0)
		let content = content
		let provider = CloudProviderErrorMock()
		provider.downloadFileResponse = { [provider] cloudPath, localURL in
			let isFirstDownload = downloadCount.withLock { count in
				defer { count += 1 }
				return count == 0
			}
			if isFirstDownload {
				return try await provider.downloadUntilCancelled(urlSessionTask, started: downloadStarted)
			}
			try content.write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: content.count)
		}
		let adapter = createAdapter(provider: provider)

		let cancelledResult = startProvidingItem(at: url, with: adapter)
		await fulfillment(of: [downloadStarted], timeout: 120.0)
		adapter.stopProvidingItem(at: url)
		await fulfillment(of: [cancelledResult.completed], timeout: 120.0)

		let result = startProvidingItem(at: url, with: adapter)
		await fulfillment(of: [result.completed], timeout: 120.0)
		XCTAssertNil(result.error.withLock { $0 })
		XCTAssertEqual(content, try Data(contentsOf: url))
	}

	func testStopProvidingItemCancelsDownloadWaitingForAnUploadOfTheItem() async throws {
		let uploadStarted = XCTestExpectation(description: "Upload started")
		let uploadCompletion = OneShotSignal<Void>()
		let provider = CloudProviderErrorMock()
		provider.reportFiles(from: cloudDate)
		provider.uploadFileResponse = { localURL, cloudPath, _ in
			uploadStarted.fulfill()
			try await uploadCompletion.value
			return try CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: Data(contentsOf: localURL).count)
		}
		provider.downloadFileResponse = { _, _ in
			XCTFail("The cancelled download reached the cloud provider")
			throw CancellationError()
		}
		let adapter = createAdapter(provider: provider)
		try startUpload(with: adapter)
		await fulfillment(of: [uploadStarted], timeout: 120.0)

		let result = startProvidingItem(at: url, with: adapter)
		adapter.stopProvidingItem(at: url)

		await fulfillment(of: [result.completed], timeout: 120.0)
		let error = result.error.withLock { $0 }
		XCTAssertEqual(.userCancelled, (error as? CocoaError)?.code, "Completed with the wrong error: \(String(describing: error))")
		XCTAssertEqual([itemID], downloadTaskManagerMock.removedTasks.map(\.correspondingItem))
		uploadCompletion.fulfill(())
		await adapter.awaitWorkflows()
	}

	func testStopProvidingItemKeepsUploadOfTheItemRunning() async throws {
		let uploadStarted = XCTestExpectation(description: "Upload started")
		let uploadFinished = XCTestExpectation(description: "Upload finished")
		let uploadCompletion = OneShotSignal<Void>()
		let provider = CloudProviderErrorMock()
		provider.reportFiles(from: cloudDate)
		provider.uploadFileResponse = { localURL, cloudPath, _ in
			uploadStarted.fulfill()
			try await uploadCompletion.value
			uploadFinished.fulfill()
			return try CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: Data(contentsOf: localURL).count)
		}
		let adapter = createAdapter(provider: provider)
		try startUpload(with: adapter)
		await fulfillment(of: [uploadStarted], timeout: 120.0)

		adapter.stopProvidingItem(at: url)
		await assertStaysBlocked { await adapter.awaitWorkflows() }

		uploadCompletion.fulfill(())
		await fulfillment(of: [uploadFinished], timeout: 120.0)
		await adapter.awaitWorkflows()
	}

	private func startProvidingItem(at url: URL, with adapter: FileProviderAdapter) -> (completed: XCTestExpectation, error: OSAllocatedUnfairLock<Error?>) {
		let completed = XCTestExpectation(description: "startProvidingItem completed")
		let receivedError = OSAllocatedUnfairLock<Error?>(initialState: nil)
		adapter.startProvidingItem(at: url, kind: .byIdentifier) { error in
			receivedError.withLock { $0 = error }
			completed.fulfill()
		}
		return (completed, receivedError)
	}

	private func startUpload(with adapter: FileProviderAdapter) throws {
		let uploadURL = tmpDirectory.appendingPathComponent("upload.txt")
		try content.write(to: uploadURL)
		try cachedFileManagerMock.cacheLocalFileInfo(for: itemID, localURL: uploadURL, lastModifiedDate: cloudDate)
		let taskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date())
		adapter.uploadFile(taskRecord: taskRecord, itemIdentifier: itemIdentifier)
	}
}
