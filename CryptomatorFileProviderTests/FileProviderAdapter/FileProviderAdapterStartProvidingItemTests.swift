//
//  FileProviderAdapterStartProvidingItemTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 08.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderAdapterStartProvidingItemTests: FileProviderAdapterTestCase {
	private let itemID: Int64 = 2
	private let folderID: Int64 = 3
	private let cloudPath = CloudPath("/File 1")
	private lazy var itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
	private lazy var itemDirectory = tmpDirectory.appendingPathComponent("/\(itemID)")
	private lazy var url = itemDirectory.appendingPathComponent("File 1")

	override func setUp() async throws {
		try await super.setUp()
		try metadataManagerMock.cacheMetadata(itemMetadata)
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
	}

	func testStartProvidingItemNoLocalVersion() async throws {
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		XCTAssertEqual([false], downloadTaskManagerMock.finishDownloadReceivedInvocations.map(\.taskRecord.replaceExisting))
		try assertPersisted(itemMetadata, statusCode: .isUploaded)
		assertItemRemovedFromWorkingSet()
		XCTAssertEqual([itemID], downloadTaskManagerMock.removedTasks.map(\.correspondingItem))
	}

	func testStartProvidingItemWithUpToDateLocalVersion() async throws {
		try await simulateExistingLocalFileByDownloadingFile()
		XCTAssert(FileManager.default.fileExists(atPath: url.path))
		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		XCTAssertEqual(1, downloadTaskManagerMock.finishDownloadReceivedInvocations.count, "Downloaded a file that is up to date")
		assertItemRemovedFromWorkingSet()
	}

	func testStartProvidingItemWithOlderLocalVersion() async throws {
		try await simulateExistingLocalFileByDownloadingFile()

		simulateFileChangeInTheCloud()

		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		XCTAssertEqual([false, true], downloadTaskManagerMock.finishDownloadReceivedInvocations.map(\.taskRecord.replaceExisting))
		try assertPersisted(itemMetadata, statusCode: .isUploaded)
		assertItemRemovedFromWorkingSet()
	}

	func testStartProvidingItemWithOlderLocalVersionKeepsLocalVersionIfDownloadFails() async throws {
		try await simulateExistingLocalFileByDownloadingFile()
		let localContent = try Data(contentsOf: url)
		simulateFileChangeInTheCloud()
		downloadTaskManagerMock.stubCloudPath = CloudPath("/Missing File")

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url))
		assertLocalFileKept(at: url, content: localContent)
	}

	func testStartProvidingItemWithTagData() async throws {
		try await simulateExistingLocalFileByDownloadingFile()

		metadataManagerMock.cachedMetadata[2]?.tagData = Data()
		simulateFileChangeInTheCloud()
		resetFileProviderItemUpdateDelegateMockRemoveItem()

		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		XCTAssertEqual([false, true], downloadTaskManagerMock.finishDownloadReceivedInvocations.map(\.taskRecord.replaceExisting))
		try assertPersisted(itemMetadata, statusCode: .isUploaded)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.removeItemFromWorkingSetWithCalled)
	}

	// MARK: - Folders

	func testStartProvidingItemWithFolderCreatesNothing() async throws {
		let folderURL = try cacheFolder()
		try await adapter.startProvidingItem(at: folderURL)
		XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.path))
		assertItemRemovedFromWorkingSet(itemID: folderID)

		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
		try await adapter.startProvidingItem(at: folderURL)
		XCTAssertNil(downloadTaskManagerMock.lastOnURLSessionTaskCreation, "Created a download")
	}

	/// The bytes of an interrupted import can be missing, and another item can hold its name in the cloud.
	func testStartProvidingItemOfAPlaceholderWithoutAFileDownloadsNothing() async {
		itemMetadata.isPlaceholderItem = true
		metadataManagerMock.store(itemMetadata)
		await assertStartProvidingItemFails(with: .noSuchItem, adapter: adapter)
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Handed over another item's file")
	}

	/// Until its upload is confirmed, the local file can be the only one that holds the import's bytes.
	func testStartProvidingItemOfAPlaceholderProvidesItsLocalFile() async throws {
		try Data("Import".utf8).write(to: url)
		defer {
			// Without the full version, the provided file is immutable.
			try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
		}
		for statusCode in [ItemStatus.isUploading, .uploadError] {
			itemMetadata.isPlaceholderItem = true
			itemMetadata.statusCode = statusCode
			metadataManagerMock.store(itemMetadata)

			try await adapter.startProvidingItem(at: url)

			XCTAssertEqual("Import", try String(contentsOf: url, encoding: .utf8))
			XCTAssertNil(downloadTaskManagerMock.lastOnURLSessionTaskCreation, "Created a download")
		}
	}

	func testStartProvidingItemWithRootContainerKeepsTheWorkingSet() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true))
		try await adapter.startProvidingItem(at: tmpDirectory.appendingPathComponent(NSFileProviderDomainIdentifier.test.rawValue))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.removeItemFromWorkingSetWithCalled)
	}

	// MARK: - Refused Sign-In

	func testRefusedDownloadRequestsRelistOfTheParent() async {
		let provider = CloudProviderErrorMock()
		provider.downloadFileResponse = { _, _ in throw CloudProviderError.unauthorized }
		await assertStartProvidingItemFails(with: .notAuthenticated, adapter: createAdapter(provider: provider))
		XCTAssertEqual([[.rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testRefusedDownloadOfAnOutdatedFileRequestsRelistOfTheParent() async throws {
		_ = try cacheFolder()
		itemMetadata.parentID = folderID
		metadataManagerMock.store(itemMetadata)
		let localContent = Data("Outdated".utf8)
		try localContent.write(to: url)
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { CloudItemMetadata(name: $0.lastPathComponent, cloudPath: $0, itemType: .file, lastModifiedDate: Date(timeIntervalSince1970: 10), size: 14) }
		provider.downloadFileResponse = { _, _ in throw CloudProviderError.unauthorized }
		await assertStartProvidingItemFails(with: .notAuthenticated, adapter: createAdapter(provider: provider))
		XCTAssertEqual([[NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
		assertLocalFileKept(at: url, content: localContent)
	}

	func testRefusedCheckOfALocalFileRequestsRelistOfTheParent() async throws {
		try Data("Local".utf8).write(to: url)
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { _ in throw CloudProviderError.unauthorized }
		await XCTAssertThrowsAsyncError(try await createAdapter(provider: provider).startProvidingItem(at: url)) { error in
			XCTAssertEqual(CocoaError(.fileReadNoPermission) as NSError, error as NSError)
		}
		XCTAssertEqual([[.rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testDownloadOfAMissingFileRequestsNoRelist() async {
		downloadTaskManagerMock.stubCloudPath = CloudPath("/Missing File")
		await assertStartProvidingItemFails(with: .noSuchItem, adapter: adapter)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.requestRelistOfCalled)
	}

	func testRefusedDownloadOfAMeanwhileDeletedItemKeepsItsError() async throws {
		let provider = CloudProviderErrorMock()
		let metadataManagerMock = try XCTUnwrap(metadataManagerMock)
		provider.downloadFileResponse = { [itemID] _, _ in
			try metadataManagerMock.removeItemMetadata(with: itemID)
			throw CloudProviderError.unauthorized
		}
		await assertStartProvidingItemFails(with: .notAuthenticated, adapter: createAdapter(provider: provider))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.requestRelistOfCalled)
	}

	// MARK: - Helpers

	private func cacheFolder() throws -> URL {
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: folderID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		return tmpDirectory.appendingPathComponent("\(folderID)/Folder")
	}

	private func assertStartProvidingItemFails(with code: NSFileProviderError.Code, adapter: FileProviderAdapter) async {
		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url)) { error in
			XCTAssertEqual(NSFileProviderError(code) as NSError, error as NSError)
		}
	}

	func assertNewestVersionDownloaded(localURL: URL, cloudPath: CloudPath, itemID: Int64) {
		XCTAssert(FileManager.default.fileExists(atPath: localURL.path))

		let localContent = try? Data(contentsOf: localURL)
		XCTAssertEqual(cloudProviderMock.files[cloudPath.path], localContent)

		let localCachedFileInfo = cachedFileManagerMock.cachedLocalFileInfo[itemID]
		XCTAssertNotNil(localCachedFileInfo)
		let lastModifiedDate = localCachedFileInfo?.lastModifiedDate
		XCTAssertNotNil(lastModifiedDate)
		XCTAssertEqual(cloudProviderMock.lastModifiedDate[cloudPath.path], lastModifiedDate)
	}

	func assertLocalFileKept(at localURL: URL, content: Data) {
		XCTAssertEqual(content, try? Data(contentsOf: localURL))
	}

	private func assertItemRemovedFromWorkingSet(itemID: Int64 = 2) {
		XCTAssertEqual(["\(NSFileProviderDomainIdentifier.test.rawValue):\(itemID)"], fileProviderItemUpdateDelegateMock.removeItemFromWorkingSetWithReceivedInvocations.map { $0.rawValue })
	}

	private func simulateExistingLocalFileByDownloadingFile() async throws {
		try await adapter.startProvidingItem(at: url)
		XCTAssert(FileManager.default.fileExists(atPath: url.path))
		assertItemRemovedFromWorkingSet()
		// Reset fileProviderItemUpdateDelegateMock
		resetFileProviderItemUpdateDelegateMockRemoveItem()
	}

	private func resetFileProviderItemUpdateDelegateMockRemoveItem() {
		fileProviderItemUpdateDelegateMock.removeItemFromWorkingSetWithReceivedInvocations = []
		fileProviderItemUpdateDelegateMock.removeItemFromWorkingSetWithCallsCount = 0
		fileProviderItemUpdateDelegateMock.removeItemFromWorkingSetWithReceivedIdentifier = nil
	}

	private func simulateFileChangeInTheCloud() {
		// Simulate an file update in the cloud by enforce an newer lastModifiedDate in the cloud and change the file content in the cloud
		cloudProviderMock.lastModifiedDate[cloudPath.path] = Date(timeIntervalSince1970: 10)
		cloudProviderMock.files[cloudPath.path] = Data("Updated File 1 content".utf8)
	}

	// MARK: - localFileIsCurrent Offline Fallback

	func testLocalFileIsCurrentReturnsTrueWhenOffline() async throws {
		cloudProviderMock.everyOperationShouldFailWithError = CloudProviderError.noInternetConnection
		let identifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		let isCurrent = try await adapter.localFileIsCurrent(with: identifier)
		XCTAssertTrue(isCurrent)
	}

	func testLocalFileIsCurrentPropagatesNonConnectivityError() async {
		cloudProviderMock.everyOperationShouldFailWithError = CloudProviderError.unauthorized
		let identifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		await XCTAssertThrowsAsyncError(try await adapter.localFileIsCurrent(with: identifier)) { error in
			XCTAssertEqual(CocoaError(.fileReadNoPermission) as NSError, error as NSError)
		}
	}
}

/// Runs on real managers that share one database, because mocks would make the decision under test.
class FileProviderAdapterKeptEditTests: FileProviderAdapterTestCase {
	private let cloudPath = CloudPath("/File 1")
	/// Named after the hash of "Cloud".
	private let copyPath = CloudPath("/File 1 (B977B)")
	private let provider = CloudProviderErrorMock()
	private let coordinatedURLs = OSAllocatedUnfairLock(initialState: [URL]())
	private let downloadStarted = XCTestExpectation(description: "Download started")
	private let downloadRelease = OneShotSignal<Void>()
	/// In the order in which they reached the provider.
	private let uploads = OSAllocatedUnfairLock(initialState: [(cloudPath: CloudPath, content: String)]())
	private var database: DatabaseQueue!
	private var itemMetadataManager: ItemMetadataDBManager!
	private var cachedFileManager: CachedFileDBManager!
	private var uploadTaskManager: UploadTaskDBManager!
	private var itemID: Int64!
	private var url: URL!
	private var scratchFolders: Set<String>!

	override func setUp() async throws {
		try await super.setUp()
		scratchFolders = try getScratchFolders()
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier)
		itemMetadataManager = ItemMetadataDBManager(database: database)
		cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper)
		uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
		let itemMetadata = ItemMetadata(name: "File 1", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		itemID = try XCTUnwrap(itemMetadata.id)
		let itemDirectory = tmpDirectory.appendingPathComponent("\(itemMetadata.id!)")
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		url = itemDirectory.appendingPathComponent("File 1")
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { [tmpDirectory] identifier in
			identifier.databaseValue.map { tmpDirectory!.appendingPathComponent("\($0)", isDirectory: true) }
		}
		let deletionTaskManager = DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper)
		adapter = try withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			try FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, reparentTaskManager: ReparentTaskDBManager(database: database), deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), downloadTaskManager: DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), scheduler: WorkflowScheduler(), maxParallelUploads: 2, maxParallelDownloads: 2, provider: provider, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, fileCoordinatorFactory: { [coordinatedURLs] in RecordingFileCoordinator(coordinatedURLs: coordinatedURLs) }, notificator: fileProviderItemUpdateDelegateMock, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil)
		}
		stubProvider()
	}

	func testSaveRegisteredDuringTheDownloadStaysAndTheCloudVersionBecomesACopy() async throws {
		try cacheLocalFile(at: url)

		try await open(url, whileDownloading: {
			try self.write("Edit", to: self.url)
			self.adapter.itemChanged(at: self.url)
		})

		try assertEditUploadedAfterTheCopyOfTheCloudVersion()
	}

	func testUnreportedSaveDuringTheDownloadStaysAndTheCloudVersionBecomesACopy() async throws {
		try cacheLocalFile(at: url)

		try await open(url, whileDownloading: {
			try self.write("Edit", to: self.url)
		})

		try assertEditUploadedAfterTheCopyOfTheCloudVersion()
		XCTAssertFalse(coordinatedURLs.withLock { $0.map(\.path) }.contains(url.path), "Coordinated the live URL inside startProvidingItem, which can deadlock")
	}

	/// An app that edits the older version in place triggers the download when it saves.
	func testSaveRightAfterTheDownloadIsUploadedAfterTheCopyOfTheCloudVersion() async throws {
		try cacheLocalFile(at: url)
		try await open(url)
		XCTAssertEqual("Cloud", try String(contentsOf: url, encoding: .utf8))

		try write("Edit", to: url)
		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		try assertEditUploadedAfterTheCopyOfTheCloudVersion()
	}

	/// The app read the downloaded version before, so its save is based on that. The second server reports no dates, so each access downloads.
	func testSaveAfterAnotherAccessNeedsNoCopy() async throws {
		for cloudDate in [Date(timeIntervalSince1970: 10), nil] {
			uploads.withLock { $0.removeAll() }
			downloadRelease.fulfill(())
			try cacheLocalFile(at: url)
			stubCloudVersion("Cloud", lastModifiedDate: cloudDate)
			try await adapter.startProvidingItem(at: url)
			try await adapter.startProvidingItem(at: url)

			try write("Edit", to: url)
			adapter.itemChanged(at: url)
			await adapter.awaitWorkflows()

			XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) }, "Date: \(String(describing: cloudDate))")
		}
	}

	func testFailedUploadUnderneathOffersRetryAgain() async throws {
		try cacheLocalFile(at: url)
		try write("Edit", to: url)
		// Hidden under the status of a finished upload, as an older version could leave it.
		try database.insertUploadTaskRecord(for: getRow(), error: NSFileProviderError(.serverUnreachable) as NSError)

		try await open(url)

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
		let signalledItem = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.compactMap { $0 as? FileProviderItem }.last { $0.metadata.id == itemID }
		XCTAssertEqual(true, signalledItem?.userInfo?["enableRetryFailedUploadAction"] as? Bool)
		XCTAssert(uploads.withLock { $0.isEmpty })
		try assertNothingLeftBehind()

		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await adapter.awaitWorkflows()

		try assertEditUploadedAfterTheCopyOfTheCloudVersion()
	}

	func testSaveUnderTheOldNameDuringAFirstDownloadIsUploadedAfterTheCopyOfTheCloudVersion() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		try cacheLocalFile(at: oldURL)

		try await open(url, whileDownloading: {
			try self.write("Edit", to: oldURL)
			self.adapter.itemChanged(at: oldURL)
		})

		XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) })
		XCTAssertEqual([copyPath, cloudPath], uploads.withLock { $0.map(\.cloudPath) })
		XCTAssertEqual("Edit", try String(contentsOf: oldURL, encoding: .utf8))
		XCTAssert(try getSiblings().isEmpty, "Imported the cloud version locally")
	}

	func testDownloadNextToAnEditUnderTheOldNameGivesWayToANewerCloudVersion() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		try cacheLocalFile(at: oldURL)
		try await open(url, whileDownloading: {
			try self.write("Edit", to: oldURL)
			self.adapter.itemChanged(at: oldURL)
			// The download then ends later than the save, also in the database's precision.
			Thread.sleep(forTimeInterval: 0.01)
		})
		XCTAssertEqual("Cloud", try String(contentsOf: url, encoding: .utf8))
		stubCloudVersion("Newer", lastModifiedDate: Date(timeIntervalSince1970: 30))

		try await adapter.startProvidingItem(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual("Newer", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) }, "Took the earlier download for an edit")
		XCTAssert(try getSiblings().isEmpty)
		XCTAssertEqual(url, try cachedFileManager.getLocalCachedFileInfo(for: itemID)?.localURL)
	}

	/// The date of the entry says nothing about a file under another name.
	func testOpeningAFileUnderAnotherNameThanTheCachedOneKeepsItsEdit() async throws {
		try write("Edit", to: url)
		try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: url.path)
		let otherURL = url.deletingLastPathComponent().appendingPathComponent("Other Name")
		try write("Cloud", to: otherURL)
		try cachedFileManager.cacheLocalFileInfo(for: itemID, localURL: otherURL, lastModifiedDate: Date(timeIntervalSince1970: 10))
		downloadRelease.fulfill(())

		try await adapter.startProvidingItem(at: url)

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	func testRefusedCopyOfTheCloudVersionHoldsTheEditBackUntilRetry() async throws {
		try cacheLocalFile(at: url)
		let respond = try XCTUnwrap(provider.uploadFileResponse)
		let refusedPaths = OSAllocatedUnfairLock(initialState: [CloudPath]())
		provider.uploadFileResponse = { _, cloudPath, _ in
			refusedPaths.withLock { $0.append(cloudPath) }
			throw CloudProviderError.quotaInsufficient
		}

		try await open(url, whileDownloading: {
			try self.write("Edit", to: self.url)
		})

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual([copyPath], refusedPaths.withLock { $0 }, "The edit would replace the only copy of the cloud version")
		let signalledItem = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.compactMap { $0 as? FileProviderItem }.last { $0.metadata.id == itemID }
		XCTAssertEqual(true, signalledItem?.userInfo?["enableRetryFailedUploadAction"] as? Bool)
		XCTAssertEqual(NSFileProviderError(.insufficientQuota) as NSError, signalledItem?.uploadingError as NSError?)
		try assertNothingLeftBehind()

		provider.uploadFileResponse = respond
		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await adapter.awaitWorkflows()

		try assertEditUploadedAfterTheCopyOfTheCloudVersion()
	}

	func testRetryUploadsTheFailedEditAsANewAttempt() async throws {
		let failedRecord = try cacheFailedUpload()
		try write("Edit", to: url)
		// Lets a needless download of the cloud version end.
		downloadRelease.fulfill(())

		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		let retriedRecord = try XCTUnwrap(uploadTaskManager.getTaskRecord(for: itemID))
		await adapter.awaitWorkflows()

		XCTAssertNil(retriedRecord.uploadErrorCode)
		XCTAssertNotEqual(failedRecord.attemptID, retriedRecord.attemptID)
		let signalledItems = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.compactMap { $0 as? FileProviderItem }
		XCTAssertEqual(true, signalledItems.first?.userInfo?["enableRetryWaitingUploadAction"] as? Bool, "Files would go on showing the failure")
		XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) })
		XCTAssertEqual(.isUploaded, try getRow().statusCode)
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID))
	}

	/// Another pool can hold the database for longer than a write waits, and release it before the next one.
	func testRefusedRetryLeavesTheFailedUploadAsItWas() async throws {
		let failedRecord = try cacheFailedUpload()
		try refuse(["INSERT"])

		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await adapter.awaitWorkflows()

		XCTAssertEqual(.uploadError, try getRow().statusCode)
		XCTAssertEqual(failedRecord.attemptID, try uploadTaskManager.getTaskRecord(for: itemID)?.attemptID, "Recorded a failure that was none")
	}

	func testSaveOverAFailedUploadThatCannotBeRecordedKeepsShowingTheFailure() async throws {
		let failedRecord = try cacheFailedUpload()
		try refuse(["INSERT", "UPDATE"])

		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual(.uploadError, try getRow().statusCode, "Files would show an upload that is not running")
		XCTAssertEqual(failedRecord.attemptID, try uploadTaskManager.getTaskRecord(for: itemID)?.attemptID)
	}

	private func cacheFailedUpload() throws -> UploadTaskRecord {
		try cacheLocalFile(at: url)
		try itemMetadataManager.setStatusCode(to: .uploadError, forItemWithID: itemID)
		return try database.insertUploadTaskRecord(for: getRow(), error: NSFileProviderError(.serverUnreachable) as NSError, baseCloudDate: Date(timeIntervalSince1970: 10))
	}

	private func refuse(_ operations: [String]) throws {
		try database.write { db in
			for operation in operations {
				try db.execute(sql: "CREATE TRIGGER refuse\(operation) BEFORE \(operation) ON uploadTasks BEGIN SELECT RAISE(ABORT, 'Refused'); END")
			}
		}
	}

	func testSaveDuringAnUploadIsUploadedNext() async throws {
		let uploadStarted = XCTestExpectation(description: "Upload started")
		let uploadRelease = OneShotSignal<Void>()
		let respond = try XCTUnwrap(provider.uploadFileResponse)
		provider.uploadFileResponse = { localURL, cloudPath, replaceExisting in
			let response = try await respond(localURL, cloudPath, replaceExisting)
			uploadStarted.fulfill()
			try await uploadRelease.value
			return response
		}
		try cachedFileManager.cacheLocalFileInfo(for: itemID, localURL: url, lastModifiedDate: Date(timeIntervalSince1970: 10))
		try write("First save", to: url)
		adapter.itemChanged(at: url)
		await fulfillment(of: [uploadStarted], timeout: 120.0)
		stubCloudVersion("First save", lastModifiedDate: Date(timeIntervalSince1970: 20))

		try write("Second save", to: url)
		adapter.itemChanged(at: url)
		uploadRelease.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["First save", "Second save"], uploads.withLock { $0.map(\.content) })
		XCTAssertEqual(.isUploaded, try getRow().statusCode)
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID))
	}

	private func open(_ url: URL, whileDownloading action: () throws -> Void = {}) async throws {
		let opened = XCTestExpectation(description: "Opened")
		adapter.startProvidingItem(at: url) { error in
			XCTAssertNil(error)
			opened.fulfill()
		}
		await fulfillment(of: [downloadStarted], timeout: 120.0)
		try action()
		downloadRelease.fulfill(())
		await fulfillment(of: [opened], timeout: 120.0)
		await adapter.awaitWorkflows()
	}

	private func assertEditUploadedAfterTheCopyOfTheCloudVersion(file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), file: file, line: line)
		XCTAssertEqual("File 1", try getRow().name, file: file, line: line)
		XCTAssertEqual(.isUploaded, try getRow().statusCode, file: file, line: line)
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID), file: file, line: line)
		XCTAssertEqual([copyPath, cloudPath], uploads.withLock { $0.map(\.cloudPath) }, file: file, line: line)
		XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) }, file: file, line: line)
		XCTAssert(fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations.contains([.rootContainer]), "Files never learned of the copy", file: file, line: line)
		try assertNothingLeftBehind(file: file, line: line)
	}

	private func assertNothingLeftBehind(file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssert(try getSiblings().isEmpty, "Imported the cloud version locally", file: file, line: line)
		XCTAssertEqual(["File 1"], try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path), "Left the downloaded file behind", file: file, line: line)
		try XCTAssertEqual(scratchFolders, getScratchFolders(), "Left a decrypted copy behind", file: file, line: line)
	}

	private func stubCloudVersion(_ content: String, lastModifiedDate: Date?) {
		provider.fetchItemMetadataResponse = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: lastModifiedDate, size: content.utf8.count)
		}
		provider.downloadFileResponse = { cloudPath, localURL in
			try Data(content.utf8).write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: lastModifiedDate, size: content.utf8.count)
		}
	}

	private func stubProvider() {
		stubCloudVersion("Cloud", lastModifiedDate: Date(timeIntervalSince1970: 10))
		let respond = provider.downloadFileResponse!
		provider.downloadFileResponse = { [downloadStarted, downloadRelease] cloudPath, localURL in
			downloadStarted.fulfill()
			try await downloadRelease.value
			return try await respond(cloudPath, localURL)
		}
		provider.uploadFileResponse = { [uploads] localURL, cloudPath, _ in
			let content = try String(contentsOf: localURL, encoding: .utf8)
			uploads.withLock { $0.append((cloudPath: cloudPath, content: content)) }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: Date(timeIntervalSince1970: 20), size: content.utf8.count)
		}
	}

	/// Caches an older version than the cloud holds.
	private func cacheLocalFile(at localURL: URL) throws {
		try write("Original", to: localURL)
		let cachingDate = Date()
		try FileManager.default.setAttributes([.modificationDate: cachingDate.addingTimeInterval(-60)], ofItemAtPath: localURL.path)
		try database.write { db in
			try LocalCachedFileInfo(lastModifiedDate: Date(timeIntervalSince1970: 1), correspondingItem: itemID, localLastModifiedDate: cachingDate.addingTimeInterval(-30), localURL: localURL).save(db)
		}
	}

	private func write(_ content: String, to localURL: URL) throws {
		try Data(content.utf8).write(to: localURL)
	}

	private func getRow() throws -> ItemMetadata {
		return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: itemID))
	}

	private func getSiblings() throws -> [ItemMetadata] {
		return try itemMetadataManager.getVisibleCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue).filter { $0.id != itemID }
	}
}

/// @unchecked Sendable: adds only guarded state
private final class RecordingFileCoordinator: NSFileCoordinator, @unchecked Sendable {
	private let coordinatedURLs: OSAllocatedUnfairLock<[URL]>

	init(coordinatedURLs: OSAllocatedUnfairLock<[URL]>) {
		self.coordinatedURLs = coordinatedURLs
		super.init(filePresenter: nil)
	}

	override func coordinate(readingItemAt url: URL, options: NSFileCoordinator.ReadingOptions, error outError: NSErrorPointer, byAccessor reader: (URL) -> Void) {
		coordinatedURLs.withLock { $0.append(url) }
		super.coordinate(readingItemAt: url, options: options, error: outError, byAccessor: reader)
	}
}
