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
		XCTAssertEqual(1, downloadTaskManagerMock.finishDownloadReceivedInvocations.count)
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
		XCTAssertEqual(2, downloadTaskManagerMock.finishDownloadReceivedInvocations.count)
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
		XCTAssertEqual(2, downloadTaskManagerMock.finishDownloadReceivedInvocations.count)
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
		// As an earlier access left it.
		try FileManager.default.setAttributes([.immutable: !fullVersionCheckerMock.isFullVersion], ofItemAtPath: url.path)
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { CloudItemMetadata(name: $0.lastPathComponent, cloudPath: $0, itemType: .file, lastModifiedDate: Date(timeIntervalSince1970: 10), size: 14) }
		provider.downloadFileResponse = { _, _ in throw CloudProviderError.unauthorized }
		await assertStartProvidingItemFails(with: .notAuthenticated, adapter: createAdapter(provider: provider))
		XCTAssertEqual([[NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
		assertLocalFileKept(at: url, content: localContent)
	}

	func testRefusedCheckOfALocalFileRequestsRelistOfTheParent() async throws {
		try cacheLocalFile()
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

	private func cacheLocalFile() throws {
		try Data("Local".utf8).write(to: url)
		try cachedFileManagerMock.cacheLocalFileInfo(for: itemID, localURL: url, lastModifiedDate: nil)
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
		try cacheLocalFile()
		cloudProviderMock.everyOperationShouldFailWithError = CloudProviderError.noInternetConnection
		let identifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		let isCurrent = try await adapter.localFileIsCurrent(with: identifier, at: url)
		XCTAssertTrue(isCurrent)
	}

	func testLocalFileIsCurrentPropagatesNonConnectivityError() async throws {
		try cacheLocalFile()
		cloudProviderMock.everyOperationShouldFailWithError = CloudProviderError.unauthorized
		let identifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		await XCTAssertThrowsAsyncError(try await adapter.localFileIsCurrent(with: identifier, at: url)) { error in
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
		cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirectory))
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
		// A stalled test runner must not exceed the limit.
		adapter = try makeAdapter(saveDelayLimit: 600)
		stubProvider()
	}

	private func makeAdapter(saveDelayLimit: TimeInterval) throws -> FileProviderAdapter {
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier)
		let deletionTaskManager = DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirectory))
		return try withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			try FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, reparentTaskManager: ReparentTaskDBManager(database: database), deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), downloadTaskManager: DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), scheduler: WorkflowScheduler(), maxParallelUploads: 2, maxParallelDownloads: 2, provider: provider, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, fileCoordinatorFactory: { [coordinatedURLs] in RecordingFileCoordinator(coordinatedURLs: coordinatedURLs) }, notificator: fileProviderItemUpdateDelegateMock, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil, saveDelayLimit: saveDelayLimit)
		}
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

	/// Opening a file makes several accesses, so the save is based on the downloaded version.
	func testSaveAfterAnotherAccessNeedsNoCopy() async throws {
		try await assertUploads(["Edit"], ofASaveAfterAccesses: 3)
	}

	/// An app brings an older document that it still has open forward with one access, and the system makes another one right before the save.
	func testSaveRightAfterTheSecondAccessIsUploadedAfterTheCopyOfTheCloudVersion() async throws {
		try await assertUploads(["Cloud", "Edit"], ofASaveAfterAccesses: 2)
	}

	func testSaveLongAfterTheSecondAccessNeedsNoCopy() async throws {
		adapter = try makeAdapter(saveDelayLimit: .zero)
		try await assertUploads(["Edit"], ofASaveAfterAccesses: 2)
	}

	/// The second server reports no dates, so each access downloads.
	private func assertUploads(_ contents: [String], ofASaveAfterAccesses accessCount: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
		for cloudDate in [Date(timeIntervalSince1970: 10), nil] {
			uploads.withLock { $0.removeAll() }
			downloadRelease.fulfill(())
			try cacheLocalFile(at: url)
			stubCloudVersion("Cloud", lastModifiedDate: cloudDate)
			for _ in 1 ... accessCount {
				try await adapter.startProvidingItem(at: url)
			}

			try write("Edit", to: url)
			adapter.itemChanged(at: url)
			await adapter.awaitWorkflows()

			XCTAssertEqual(contents, uploads.withLock { $0.map(\.content) }, "Date: \(String(describing: cloudDate))", file: file, line: line)
			XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), file: file, line: line)
		}
	}

	func testSaveOfTheOpenedVersionThatAnAppMappedBeforeNeedsNoCopy() async throws {
		downloadRelease.fulfill(())
		try cacheLocalFile(at: url)
		for _ in 1 ... 2 {
			try await adapter.startProvidingItem(at: url)
		}
		let mapping = try WritableMapping(of: url)
		try await adapter.startProvidingItem(at: url)
		mapping.unmap()

		try await saveAndUpload("Edit", to: url)

		XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) })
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

	/// The mapping hides the file's generation identifier, so the file looks changed.
	func testOpeningAFileThatAnAppOnlyMappedShowsTheNewerCloudVersionWithoutACopy() async throws {
		downloadRelease.fulfill(())
		for mappedURL in try [XCTUnwrap(url), url.deletingLastPathComponent().appendingPathComponent("Old Name")] {
			try cacheLocalFile(at: mappedURL, recordsContentHash: true)
			let mapping = try WritableMapping(of: mappedURL)
			XCTAssertNil(try mappedURL.generationIdentifier(), "The mapping has to hide the identifier")

			try await adapter.startProvidingItem(at: url)
			await adapter.awaitWorkflows()

			XCTAssertEqual("Cloud", try String(contentsOf: url, encoding: .utf8), mappedURL.lastPathComponent)
			XCTAssertEqual([], uploads.withLock { $0.map(\.content) }, mappedURL.lastPathComponent)
			XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID), mappedURL.lastPathComponent)
			mapping.unmap()
			try removeLocalFiles()
		}
	}

	func testSaveRegisteredUnderTheOldNameDuringADownloadIsShownAndUploadedAfterTheCopyOfTheCloudVersion() async throws {
		try await assertSaveUnderTheOldNameDuringADownloadIsShownAndUploaded(isReported: true)
	}

	func testUnreportedSaveUnderTheOldNameDuringADownloadIsShownAndUploadedAfterTheCopyOfTheCloudVersion() async throws {
		try await assertSaveUnderTheOldNameDuringADownloadIsShownAndUploaded(isReported: false)
	}

	private func assertSaveUnderTheOldNameDuringADownloadIsShownAndUploaded(isReported: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		try cacheLocalFile(at: oldURL)

		try await open(url, whileDownloading: {
			try self.write("Edit", to: oldURL)
			if isReported {
				self.adapter.itemChanged(at: oldURL)
			}
		})

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), "Showed the cloud's version", file: file, line: line)
		XCTAssertEqual("Edit", try String(contentsOf: oldURL, encoding: .utf8), file: file, line: line)
		XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) }, file: file, line: line)
		XCTAssertEqual([copyPath, cloudPath], uploads.withLock { $0.map(\.cloudPath) }, file: file, line: line)
		XCTAssertEqual(.isUploaded, try getRow().statusCode, file: file, line: line)
		XCTAssert(try getSiblings().isEmpty, "Imported the cloud version locally", file: file, line: line)
	}

	func testCloneOfAnEditUnderTheOldNameGivesWayToANewerCloudVersion() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		try cacheLocalFile(at: oldURL)
		try await open(url, whileDownloading: {
			try self.write("Edit", to: oldURL)
			self.adapter.itemChanged(at: oldURL)
		})
		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
		stubCloudVersion("Newer", lastModifiedDate: Date(timeIntervalSince1970: 30))

		try await adapter.startProvidingItem(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual("Newer", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) }, "Took the clone for an edit")
		XCTAssert(try getSiblings().isEmpty)
		XCTAssertEqual(url, try cachedFileManager.getLocalCachedFileInfo(for: itemID)?.localURL)
	}

	func testOpeningAnOutdatedFileUnderAnotherNameShowsTheLatestVersion() async throws {
		try write("Outdated", to: url)
		try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: url.path)
		try cacheFileUnderAnotherName()
		downloadRelease.fulfill(())

		try await adapter.startProvidingItem(at: url)

		XCTAssertEqual("Latest", try String(contentsOf: url, encoding: .utf8))
	}

	func testOpeningAFileUnderAnotherNameThanTheCachedOneKeepsItsEdit() async throws {
		try cacheFileUnderAnotherName()
		downloadRelease.fulfill(())
		try await adapter.startProvidingItem(at: url)
		try url.saveEdit()

		try await adapter.startProvidingItem(at: url)

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	private func cacheFileUnderAnotherName() throws {
		let otherURL = url.deletingLastPathComponent().appendingPathComponent("Other Name")
		try write("Latest", to: otherURL)
		try cachedFileManager.cacheLocalFileInfo(for: itemID, localURL: otherURL, lastModifiedDate: Date(timeIntervalSince1970: 10))
	}

	// MARK: - Files under Several Names

	func testEditIsShownAfterTheItemGotItsFormerNameBackAndTheNextOneNeedsNoCopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		stubCloudThatTakesUploads(reportsDates: true)
		try await adapter.startProvidingItem(at: url)
		try await adapter.startProvidingItem(at: newURL)
		try await saveAndUpload("First", to: newURL)

		try await adapter.startProvidingItem(at: url)
		XCTAssertEqual("First", try String(contentsOf: url, encoding: .utf8))
		// Opening a file makes several accesses, and the system provides it again before an app writes a save.
		try await adapter.startProvidingItem(at: url)
		try await adapter.startProvidingItem(at: url)
		try await saveAndUpload("Second", to: url)

		XCTAssertEqual(["First", "Second"], uploads.withLock { $0.map(\.content) })
		try XCTAssertEqual(scratchFolders, getScratchFolders())
	}

	/// The system can provide the file again before an app writes a save.
	func testEditOfAFileThatWasClonedBeforeTheUploadNeedsNoCopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for openCount in 0 ... 2 {
			stubCloudThatTakesUploads(reportsDates: true)
			let respond = try XCTUnwrap(provider.uploadFileResponse)
			provider.uploadFileResponse = { _, _, _ in throw CloudProviderError.noInternetConnection }
			try await adapter.startProvidingItem(at: newURL)
			try await saveAndUpload("First", to: newURL)
			try await adapter.startProvidingItem(at: url)
			XCTAssertEqual("First", try String(contentsOf: url, encoding: .utf8))
			provider.uploadFileResponse = respond
			adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
			await adapter.awaitWorkflows()

			for _ in 0 ..< openCount {
				try await adapter.startProvidingItem(at: url)
			}
			try await saveAndUpload("Second", to: url)

			XCTAssertEqual(["First", "Second"], uploads.withLock { $0.map(\.content) }, "Opened \(openCount) times")
			try removeLocalFiles()
		}
	}

	func testEditOfACloneThatIsSavedBeforeTheUploadOfTheFirstEditEndsKeepsTheFirstAsACopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for isOffline in [true, false] {
			stubCloudThatTakesUploads(reportsDates: true)
			let respond = try XCTUnwrap(provider.uploadFileResponse)
			let uploadStarted = XCTestExpectation(description: "Upload started")
			let uploadRelease = OneShotSignal<Void>()
			provider.uploadFileResponse = { localURL, cloudPath, replaceExisting in
				uploadStarted.fulfill()
				guard !isOffline else {
					throw CloudProviderError.noInternetConnection
				}
				try await uploadRelease.value
				return try await respond(localURL, cloudPath, replaceExisting)
			}
			try await adapter.startProvidingItem(at: url)
			try write("First", to: url)
			// The upload gets the same date in the cloud, but it isn't there yet when the clone is made.
			try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 20)], ofItemAtPath: url.path)
			adapter.itemChanged(at: url)
			await fulfillment(of: [uploadStarted], timeout: 120.0)
			if isOffline {
				await adapter.awaitWorkflows()
				provider.uploadFileResponse = respond
			}

			try await adapter.startProvidingItem(at: newURL)
			XCTAssertEqual("First", try String(contentsOf: newURL, encoding: .utf8))
			try write("Second", to: newURL)
			adapter.itemChanged(at: newURL)
			uploadRelease.fulfill(())
			await adapter.awaitWorkflows()

			XCTAssertEqual(["First", "First", "Second"], uploads.withLock { $0.map(\.content) }, "Offline: \(isOffline)")
			XCTAssertEqual([cloudPath, CloudPath("/File 1 (A151C)"), cloudPath], uploads.withLock { $0.map(\.cloudPath) }, "Offline: \(isOffline)")
			try removeLocalFiles()
		}
	}

	func testCloneThatAnAppOnlyMappedDuringTheUploadCountsAsTheUploadedVersion() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for isMappedUntilTheEnd in [false, true] {
			let message = "Mapped until the end: \(isMappedUntilTheEnd)"
			stubCloudThatTakesUploads(reportsDates: true)
			let upload = try holdUploads()
			try await adapter.startProvidingItem(at: url)
			try write("First", to: url)
			adapter.itemChanged(at: url)
			await fulfillment(of: [upload.started], timeout: 120.0)
			try await adapter.startProvidingItem(at: newURL)
			XCTAssertEqual("First", try String(contentsOf: newURL, encoding: .utf8), message)
			let mapping = try WritableMapping(of: newURL)
			if !isMappedUntilTheEnd {
				mapping.unmap()
			}
			// The first upload already looked at the cloud, and another one would fail here.
			let fetchItemMetadata = provider.fetchItemMetadataResponse
			provider.fetchItemMetadataResponse = { _ in throw CloudProviderError.noInternetConnection }

			upload.release.fulfill(())
			await adapter.awaitWorkflows()

			XCTAssertEqual(["First"], uploads.withLock { $0.map(\.content) }, message)
			XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID), message)
			provider.fetchItemMetadataResponse = fetchItemMetadata
			mapping.unmap()
			try await saveAndUpload("Second", to: newURL)
			XCTAssertEqual(["First", "Second"], uploads.withLock { $0.map(\.content) }, message)
			try removeLocalFiles()
		}
	}

	private enum UploadState: CaseIterable {
		case finished, held, failed
	}

	func testOpeningAFileThatAnAppOnlyMappedShowsTheLatestVersionUnderAnotherName() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for uploadState in UploadState.allCases {
			for isMapped in [false, true] {
				let message = "Upload: \(uploadState), mapped: \(isMapped)"
				stubCloudThatTakesUploads(reportsDates: true)
				let respond = try XCTUnwrap(provider.uploadFileResponse)
				for url in try [XCTUnwrap(url), newURL] {
					try await adapter.startProvidingItem(at: url)
				}
				let upload = uploadState == .held ? try holdUploads() : nil
				if uploadState == .failed {
					provider.uploadFileResponse = { _, _, _ in throw CloudProviderError.noInternetConnection }
				}
				try write("Latest", to: newURL)
				adapter.itemChanged(at: newURL)
				if let upload = upload {
					await fulfillment(of: [upload.started], timeout: 120.0)
				} else {
					await adapter.awaitWorkflows()
				}
				if uploadState == .finished {
					stubMissingConnection()
				}
				let mapping = try WritableMapping(of: url)
				if !isMapped {
					mapping.unmap()
				}

				try await adapter.startProvidingItem(at: url)

				XCTAssertEqual("Latest", try String(contentsOf: url, encoding: .utf8), message)
				upload?.release.fulfill(())
				if uploadState == .failed {
					provider.uploadFileResponse = respond
					adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
				}
				await adapter.awaitWorkflows()
				XCTAssertEqual(["Latest"], uploads.withLock { $0.map(\.content) }, message)
				XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID), message)
				mapping.unmap()
				try removeLocalFiles()
			}
		}
	}

	func testOpeningAFileThatAnAppEditedThroughAMappingKeepsTheEdit() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for isMapped in [true, false] {
			let message = "Mapped: \(isMapped)"
			stubCloudThatTakesUploads(reportsDates: true)
			for url in try [XCTUnwrap(url), newURL] {
				try await adapter.startProvidingItem(at: url)
			}
			try await saveAndUpload("Latest", to: newURL)
			let modificationDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
			let mapping = try WritableMapping(of: url)
			mapping.write("Edition 1")
			if !isMapped {
				mapping.unmap()
			}
			try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: url.path)

			try await adapter.startProvidingItem(at: url)

			XCTAssertEqual("Edition 1", try String(contentsOf: url, encoding: .utf8), message)
			adapter.itemChanged(at: url)
			await adapter.awaitWorkflows()
			XCTAssertEqual(["Latest", "Latest", "Edition 1"], uploads.withLock { $0.map(\.content) }, message)
			mapping.unmap()
			try removeLocalFiles()
		}
	}

	/// The app read the file under its old name, and another app's edit was uploaded under the new one.
	func testSaveBasedOnTheOldVersionKeepsTheVersionUploadedUnderAnotherNameAsACopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for reportsDates in [true, false] {
			for (isCacheCleared, accessCount) in [(false, 1), (false, 2), (true, 1), (true, 2)] {
				let message = "Dates: \(reportsDates), cleared: \(isCacheCleared), accesses: \(accessCount)"
				try await uploadVersion2(to: newURL, reportsDates: reportsDates, clearsCache: isCacheCleared)

				// The system can access the file once more right before the save.
				for _ in 1 ... accessCount {
					try await adapter.startProvidingItem(at: url)
				}
				try await saveAndUpload("Edit of Version 1", to: url)

				XCTAssertEqual(["Version 2", "Version 2", "Edit of Version 1"], uploads.withLock { $0.map(\.content) }, message)
				XCTAssertNotEqual(cloudPath, uploads.withLock { $0.dropFirst().first?.cloudPath }, message)
				try removeLocalFiles()
			}
		}
	}

	func testLaterSavesOfAnOldDocumentMakeNoOtherCopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try await uploadVersion2(to: newURL)
		for _ in 1 ... 2 {
			try await adapter.startProvidingItem(at: url)
		}
		try await saveAndUpload("Edit of Version 1", to: url)

		try await saveAndUpload("Second edit", to: url)
		try await adapter.startProvidingItem(at: url)
		try await saveAndUpload("Third edit", to: url)

		XCTAssertEqual(["Version 2", "Version 2", "Edit of Version 1", "Second edit", "Third edit"], uploads.withLock { $0.map(\.content) })
	}

	/// The other upload sends the contents that the waiting file was cloned from, so only the mark tells that the waiting save is based on another version.
	func testSaveOfAnOldDocumentThatWaitsForAnotherUploadKeepsTheReplacedVersionAsACopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try await uploadVersion2(to: newURL)
		for _ in 1 ... 2 {
			try await adapter.startProvidingItem(at: url)
		}
		let upload = try holdUploads()
		try write("Version 2", to: newURL)
		adapter.itemChanged(at: newURL)

		try write("Edit of Version 1", to: url)
		adapter.itemChanged(at: url)
		XCTAssertEqual(newURL, try cachedFileManager.getLocalCachedFileInfo(for: itemID)?.localURL, "The save has to wait")
		XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.replacedAnotherVersion)
		upload.release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Version 2", "Version 2", "Version 2", "Edit of Version 1"], uploads.withLock { $0.map(\.content) })
		XCTAssertEqual([true, true, false, true], uploads.withLock { $0.map { $0.cloudPath == cloudPath } })
	}

	/// The system accesses a file right before a save, so that access can register the other save already.
	func testUnreportedSaveOfAnOldDocumentThatGoesBeforeAnotherSaveKeepsTheReplacedVersionAsACopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		let saveDelayLimit: TimeInterval = 1
		for isAccessedBeforeTheSave in [false, true] {
			adapter = try makeAdapter(saveDelayLimit: saveDelayLimit)
			try await uploadVersion2(to: newURL)
			try await adapter.startProvidingItem(at: url)
			let accessDate = Date()
			try await adapter.startProvidingItem(at: url)
			try write("Edit of Version 1", to: url)
			try XCTSkipIf(Date().timeIntervalSince(accessDate) > saveDelayLimit, "The test runner stalled for too long")
			// The time until the other save's report doesn't count.
			try await Task.sleep(for: .seconds(saveDelayLimit + 0.1))
			if isAccessedBeforeTheSave {
				try await adapter.startProvidingItem(at: newURL)
			}
			try write("Edit of Version 2", to: newURL)

			adapter.itemChanged(at: newURL)
			await adapter.awaitWorkflows()

			let message = "Accessed before the save: \(isAccessedBeforeTheSave)"
			XCTAssertEqual(["Version 2", "Version 2", "Edit of Version 1", "Edit of Version 1", "Edit of Version 2"], uploads.withLock { $0.map(\.content) }, message)
			XCTAssertEqual([true, false, true, false, true], uploads.withLock { $0.map { $0.cloudPath == cloudPath } }, message)
			try removeLocalFiles()
		}
	}

	func testSaveOfAnOldDocumentThatADownloadRegistersKeepsTheReplacedVersionAsACopy() async throws {
		// Without dates, every access downloads.
		try await assertUnreportedSaveOfAnOldDocumentKeepsTheReplacedVersionAsACopy(reportsDates: false) { newURL, save in
			self.runDuringTheNextDateCheck(save)
			try await self.adapter.startProvidingItem(at: newURL)
		}
	}

	func testSaveOfAnOldDocumentThatAFinishedUploadRegistersKeepsTheReplacedVersionAsACopy() async throws {
		try await assertUnreportedSaveOfAnOldDocumentKeepsTheReplacedVersionAsACopy { newURL, save in
			let upload = try self.holdUploads()
			try self.write("Version 2", to: newURL)
			self.adapter.itemChanged(at: newURL)
			await self.fulfillment(of: [upload.started], timeout: 120.0)
			try save()
			upload.release.fulfill(())
		}
	}

	func testSaveOfAnOldDocumentThatRetryRegistersKeepsTheReplacedVersionAsACopy() async throws {
		try await assertUnreportedSaveOfAnOldDocumentKeepsTheReplacedVersionAsACopy { _, save in
			try save()
			self.adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: self.itemID))
		}
	}

	func testSaveOfAnOldDocumentThatAFailedDeletionRegistersKeepsTheReplacedVersionAsACopy() async throws {
		try await assertUnreportedSaveOfAnOldDocumentKeepsTheReplacedVersionAsACopy { newURL, save in
			let respond = self.provider.uploadFileResponse
			self.provider.uploadFileResponse = { _, _, _ in throw CloudProviderError.noInternetConnection }
			try await self.saveAndUpload("Version 2", to: newURL)
			self.provider.uploadFileResponse = respond
			try save()
			try FileManager.default.removeItem(at: newURL)
			self.provider.deleteFileResponse = { _ in throw CloudProviderError.noInternetConnection }
			try await self.adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: self.itemID))
			await self.adapter.awaitWorkflows()
		}
	}

	func testSaveOfAnOldDocumentThatIsAccessedBeforeItsReportKeepsTheReplacedVersionAsACopy() async throws {
		try await assertUnreportedSaveOfAnOldDocumentKeepsTheReplacedVersionAsACopy { _, save in
			try save()
			try await self.adapter.startProvidingItem(at: self.url)
		}
	}

	/// If the save counted as based on "Version 2", Retry would replace that version once the folder is back.
	func testSaveOfAnOldDocumentInAVanishedFolderCountsAsBasedOnAnUnknownVersion() async throws {
		try await uploadVersion2(to: url.deletingLastPathComponent().appendingPathComponent("New Name"))
		for _ in 1 ... 2 {
			try await adapter.startProvidingItem(at: url)
		}
		try write("Edit of Version 1", to: url)
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		try await database.write { [itemID, folderID = XCTUnwrap(folder.id)] db in
			_ = try ItemMetadata.filter(key: itemID).updateAll(db, ItemMetadata.Columns.parentID.set(to: folderID))
		}
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: []) }

		_ = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)

		let taskRecord = try XCTUnwrap(uploadTaskManager.getTaskRecord(for: itemID))
		XCTAssertEqual(url, try cachedFileManager.getLocalCachedFileInfo(for: itemID)?.localURL)
		XCTAssertNil(taskRecord.baseCloudDate)
		XCTAssertNil(taskRecord.baseContentHash)
	}

	/// The cloud holds "Version 2" when the save is registered, so only the mark tells that the save is based on another version.
	private func assertUnreportedSaveOfAnOldDocumentKeepsTheReplacedVersionAsACopy(reportsDates: Bool = true, file: StaticString = #filePath, line: UInt = #line, _ action: (_ newURL: URL, _ save: @escaping @Sendable () throws -> Void) async throws -> Void) async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try await uploadVersion2(to: newURL, reportsDates: reportsDates)
		for _ in 1 ... 2 {
			try await adapter.startProvidingItem(at: url)
		}

		try await action(newURL) { [url] in try Data("Edit of Version 1".utf8).write(to: url!) }
		await adapter.awaitWorkflows()
		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Version 2"], uploads.withLock { $0.filter { $0.cloudPath != cloudPath }.map(\.content) }, file: file, line: line)
		XCTAssertEqual("Edit of Version 1", uploads.withLock { $0.last?.content }, file: file, line: line)
	}

	func testAccessUnderAnotherNameLongBeforeASaveCausesNoCopy() async throws {
		adapter = try makeAdapter(saveDelayLimit: .zero)
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try await uploadVersion2(to: newURL)
		for accessedURL in try [url, url, newURL].map({ try XCTUnwrap($0) }) {
			try await adapter.startProvidingItem(at: accessedURL)
		}

		try await saveAndUpload("Edit of Version 2", to: url)

		XCTAssertEqual(["Version 2", "Edit of Version 2"], uploads.withLock { $0.map(\.content) })
	}

	/// The entry of the edited file goes on describing the version before the edit, which is the one that the clone replaces.
	func testCloneOfAnEditThatCouldNotBeRegisteredProtectsTheEdit() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for isEvicted in [false, true] {
			let message = "Evicted: \(isEvicted)"
			stubCloudThatTakesUploads(reportsDates: true)
			for url in try [newURL, XCTUnwrap(url)] {
				try await adapter.startProvidingItem(at: url)
			}
			if isEvicted {
				try cachedFileManager.clearCache()
				try await adapter.startProvidingItem(at: newURL)
			}
			try write("Edit", to: newURL)
			_ = try uploadTaskManager.recordFailure(forItemWithID: itemID, savedFileURL: newURL, error: NSFileProviderError(.noSuchItem) as NSError)

			try await adapter.startProvidingItem(at: url)

			XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), message)
			XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.replacedAnotherVersion, message)
			adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
			await adapter.awaitWorkflows()
			XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) }, message)
			try await saveAndUpload("Edit of Version 1", to: url)
			XCTAssertEqual(["Edit", "Edit", "Edit of Version 1"], uploads.withLock { $0.map(\.content) }, message)
			XCTAssertEqual([true, false, true], uploads.withLock { $0.map { $0.cloudPath == cloudPath } }, message)
			try removeLocalFiles()
		}
	}

	/// The app changes the generation identifier of the main file, so the next access clones it again.
	func testProtectionOfAReplacedVersionOutlastsAnotherCloneOfTheSameVersion() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try await uploadVersion2(to: newURL)
		try await adapter.startProvidingItem(at: url)
		let generationIdentifier = try url.generationIdentifier()
		try WritableMapping(of: newURL).unmap()

		try await adapter.startProvidingItem(at: url)

		XCTAssertNotEqual(generationIdentifier, try url.generationIdentifier(), "The file has to be cloned again")
		XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.replacedAnotherVersion)
		try await saveAndUpload("Edit of Version 1", to: url)
		XCTAssertEqual(["Version 2", "Version 2", "Edit of Version 1"], uploads.withLock { $0.map(\.content) })
	}

	func testCloneOfAWaitingEditThatAnAppOnlyMappedGivesWayToTheNextEdit() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		stubCloudThatTakesUploads(reportsDates: true)
		let respond = provider.uploadFileResponse
		provider.uploadFileResponse = { _, _, _ in throw CloudProviderError.noInternetConnection }
		try await adapter.startProvidingItem(at: newURL)
		try await saveAndUpload("First", to: newURL)
		try await adapter.startProvidingItem(at: url)
		XCTAssertEqual("First", try String(contentsOf: url, encoding: .utf8))
		try WritableMapping(of: url).unmap()
		try await saveAndUpload("Second", to: newURL)

		try await adapter.startProvidingItem(at: url)

		XCTAssertEqual("Second", try String(contentsOf: url, encoding: .utf8))
		provider.uploadFileResponse = respond
		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await adapter.awaitWorkflows()
		XCTAssertEqual(["Second"], uploads.withLock { $0.map(\.content) })
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID))
	}

	/// Leaves an older version in the file at `url`.
	private func uploadVersion2(to newURL: URL, reportsDates: Bool = true, clearsCache: Bool = false) async throws {
		stubCloudThatTakesUploads(reportsDates: reportsDates)
		try await adapter.startProvidingItem(at: url)
		if clearsCache {
			try cachedFileManager.clearCache()
		}
		for _ in 1 ... 2 {
			try await adapter.startProvidingItem(at: newURL)
		}
		try await saveAndUpload("Version 2", to: newURL)
	}

	private struct EvictionTestCase {
		let description: String
		let accessesBefore: [URL]
		let accessesAfter: [URL]
	}

	/// The same date doesn't prove that the cloud still has the evicted version, so the entry has no hash of a cloud version.
	func testFileCachedAgainAfterAnEvictionIsNoEditIfAnAppOnlyMappedIt() async throws {
		let oldURL = try XCTUnwrap(url)
		let newURL = oldURL.deletingLastPathComponent().appendingPathComponent("New Name")
		let cases = [
			EvictionTestCase(description: "downloaded", accessesBefore: [oldURL], accessesAfter: [oldURL]),
			EvictionTestCase(description: "cloned", accessesBefore: [oldURL], accessesAfter: [newURL, oldURL]),
			EvictionTestCase(description: "cloned from such a file", accessesBefore: [oldURL, newURL], accessesAfter: [newURL, oldURL])
		]
		for testCase in cases {
			for isNewerInTheCloud in [false, true] {
				let message = "\(testCase.description), newer version: \(isNewerInTheCloud)"
				stubCloudThatTakesUploads(reportsDates: true)
				for url in testCase.accessesBefore {
					try await adapter.startProvidingItem(at: url)
				}
				try cachedFileManager.clearCache()
				for url in testCase.accessesAfter {
					try await adapter.startProvidingItem(at: url)
				}
				let entry = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: itemID, at: oldURL), message)
				XCTAssertNil(entry.contentHash, message)
				try WritableMapping(of: oldURL).unmap()
				XCTAssertNotEqual(entry.generationIdentifier, try oldURL.generationIdentifier(), message)

				if isNewerInTheCloud {
					stubCloudVersion("Newer", lastModifiedDate: Date(timeIntervalSince1970: 30))
					try await adapter.startProvidingItem(at: oldURL)
					XCTAssertEqual("Newer", try String(contentsOf: oldURL, encoding: .utf8), message)
				} else {
					XCTAssertEqual(testCase.accessesAfter.count * "Version 1".utf8.count, try cachedFileManager.getLocalCacheSizeInBytes(), message)
					// A needless upload would find its contents in the cloud, but fail without a connection.
					stubMissingConnection()
					adapter.recoverStuckUploads()
				}
				await adapter.awaitWorkflows()

				XCTAssertEqual([], uploads.withLock { $0.map(\.content) }, message)
				XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID), message)
				try cachedFileManager.clearCache()
				XCTAssertEqual([], try FileManager.default.contentsOfDirectory(atPath: oldURL.deletingLastPathComponent().path), message)
				try removeLocalFiles()
			}
		}
	}

	func testLatestVersionUnderAnotherNameOpensWithoutAConnection() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		try cacheLocalFile(at: oldURL)
		stubMissingConnection()

		try await adapter.startProvidingItem(at: url)
		XCTAssertEqual("Original", try String(contentsOf: url, encoding: .utf8))

		try oldURL.saveEdit()
		try await adapter.startProvidingItem(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
		XCTAssertNotNil(try uploadTaskManager.getTaskRecord(for: itemID))
	}

	func testFileWhoseLatestVersionIsGoneOpensWithoutAConnectionOnlyIfItHoldsAnEdit() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try cacheLocalFile(at: newURL)
		downloadRelease.fulfill(())
		stubMissingConnection()
		try await adapter.startProvidingItem(at: url)
		try loseMainFile(at: newURL)

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url)) { error in
			XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, error as NSError)
		}
		XCTAssertEqual("Original", try String(contentsOf: url, encoding: .utf8))

		try url.saveEdit()
		try await adapter.startProvidingItem(at: url)
		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	func testFileWhoseLatestVersionIsGoneIsDownloadedAgain() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try cacheLocalFile(at: newURL)
		stubCloudVersion("Cloud", lastModifiedDate: Date(timeIntervalSince1970: 1))
		try await adapter.startProvidingItem(at: url)
		XCTAssertEqual("Original", try String(contentsOf: url, encoding: .utf8))
		try loseMainFile(at: newURL)

		try await adapter.startProvidingItem(at: url)

		XCTAssertEqual("Cloud", try String(contentsOf: url, encoding: .utf8), "The date alone can't tell that this is the current version")
	}

	func testSaveUnderTheOldNameWhileTheDateIsCheckedIsShownAndUploaded() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		for isReported in [true, false] {
			uploads.withLock { $0.removeAll() }
			try cacheLocalFile(at: oldURL)
			stubCloudVersion("Original", lastModifiedDate: Date(timeIntervalSince1970: 1))
			let adapter = try XCTUnwrap(adapter)
			runDuringTheNextDateCheck {
				try Data("Edit".utf8).write(to: oldURL)
				if isReported {
					adapter.itemChanged(at: oldURL)
				}
			}

			try await adapter.startProvidingItem(at: url)
			XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), "Reported: \(isReported)")
			await adapter.awaitWorkflows()

			XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) }, "Reported: \(isReported)")
			try removeLocalFiles()
		}
	}

	/// The app that opened the file can still hold the version before the clone.
	func testSaveOfAFileThatWasClonedDuringTheDateCheckKeepsTheOtherVersionAsACopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		stubCloudThatTakesUploads(reportsDates: true)
		for url in try [newURL, XCTUnwrap(url)] {
			try await adapter.startProvidingItem(at: url)
		}
		// Holds the upload until the open is complete, so that the date check meets the version of the opened file.
		let uploadRelease = OneShotSignal<Void>()
		let respond = try XCTUnwrap(provider.uploadFileResponse)
		provider.uploadFileResponse = { localURL, cloudPath, replaceExisting in
			try await uploadRelease.value
			return try await respond(localURL, cloudPath, replaceExisting)
		}
		let adapter = try XCTUnwrap(adapter)
		runDuringTheNextDateCheck {
			try Data("Version 2".utf8).write(to: newURL)
			adapter.itemChanged(at: newURL)
		}

		try await adapter.startProvidingItem(at: url)
		XCTAssertEqual("Version 2", try String(contentsOf: url, encoding: .utf8))
		uploadRelease.fulfill(())
		await adapter.awaitWorkflows()
		try await saveAndUpload("Edit of Version 1", to: url)

		XCTAssertEqual(["Version 2", "Version 2", "Edit of Version 1"], uploads.withLock { $0.map(\.content) })
		XCTAssertNotEqual(cloudPath, uploads.withLock { $0.dropFirst().first?.cloudPath })
	}

	func testFileThatWasOpenedWithoutTheFullVersionCanBeEditedAfterThePurchase() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		defer {
			try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
		}
		for isFullVersion in [false, true] {
			fullVersionCheckerMock.isFullVersion = isFullVersion
			try await adapter.startProvidingItem(at: url)
			XCTAssertEqual(!isFullVersion, try FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool)
		}

		try await saveAndUpload("Edit", to: url)

		XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) })
	}

	func testOpenFailsIfTheFileIsGoneWhenItCompletes() async throws {
		try cacheLocalFile(at: url)
		stubMissingConnection()
		let cachedFileManager = try XCTUnwrap(cachedFileManager)
		runDuringTheNextDateCheck {
			try cachedFileManager.clearCache()
		}

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url)) { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, error as NSError)
		}
	}

	// MARK: - Late Reports

	func testLateReportOfAnEditThatAnOpenRegisteredUploadsNothingAgain() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		stubCloudThatTakesUploads(reportsDates: true)
		for url in try [XCTUnwrap(url), oldURL] {
			try await adapter.startProvidingItem(at: url)
		}
		try oldURL.saveEdit()

		try await adapter.startProvidingItem(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) })
		try await assertLateReportUploadsNothingButALaterSaveIsUploaded(at: oldURL)
	}

	func testLateReportOfAnEditThatADownloadRegisteredUploadsNothingAgain() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		try cacheLocalFile(at: oldURL)

		try await open(url, whileDownloading: {
			try self.write("Edit", to: oldURL)
		})

		XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) })
		try await assertLateReportUploadsNothingButALaterSaveIsUploaded(at: oldURL)
	}

	func testLateReportOfAnEditOfTheOpenedFileThatADownloadRegisteredUploadsNothingAgain() async throws {
		try cacheLocalFile(at: url)

		try await open(url, whileDownloading: {
			try self.write("Edit", to: self.url)
		})

		XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) })
		try await assertLateReportUploadsNothingButALaterSaveIsUploaded(at: url)
	}

	func testLateReportOfASaveThatRetrySentUploadsNothingAgain() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try cacheFailedUpload()
		try url.saveEdit()

		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) })
		try await assertLateReportUploadsNothingButALaterSaveIsUploaded(at: url)
	}

	func testLateReportOfASaveInAMappedFileUploadsNothingAgain() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		for (isMappedAtTheRegistration, isMappedAtTheReport) in [(true, true), (true, false), (false, true)] {
			let registrationMapping = try await uploadRecoveredEdit(at: oldURL, isMapped: isMappedAtTheRegistration)
			let reportMapping = isMappedAtTheReport ? try WritableMapping(of: oldURL) : nil
			defer {
				reportMapping?.unmap()
			}
			registrationMapping?.unmap()

			try await assertLateReportUploadsNothingButALaterSaveIsUploaded(at: oldURL, "Mapped at the registration: \(isMappedAtTheRegistration), at the report: \(isMappedAtTheReport)")

			try removeLocalFiles()
		}
	}

	func testContentsOfARecoveredEditSavedAgainAfterALaterEditAreUploaded() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		for isMapped in [false, true] {
			for replacesTheFile in [false, true] {
				try await uploadRecoveredEdit(at: oldURL, isMapped: isMapped)?.unmap()

				if replacesTheFile {
					try oldURL.saveEdit("Edition 1", options: .atomic)
				} else {
					try write("Edition 1", to: oldURL)
				}
				adapter.itemChanged(at: oldURL)
				await adapter.awaitWorkflows()

				XCTAssertEqual("Edition 1", uploads.withLock { $0.last?.content }, "Mapped: \(isMapped), replaces the file: \(replacesTheFile)")
				try removeLocalFiles()
			}
		}
	}

	func testContentsOfAReportedEditSavedAgainThroughAMappingAfterALaterEditAreUploaded() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		let recoveredMapping = try await uploadRecoveredEdit(at: oldURL, isMapped: true)
		let mapping = try XCTUnwrap(recoveredMapping)
		defer {
			mapping.unmap()
		}
		let save = {
			mapping.write("Edition 2")
			self.adapter.itemChanged(at: oldURL)
			await self.adapter.awaitWorkflows()
			XCTAssertEqual("Edition 2", self.uploads.withLock { $0.last?.content })
		}
		await save()
		try await saveAndUpload("Third", to: url)
		XCTAssertEqual("Third", uploads.withLock { $0.last?.content })

		await save()
	}

	/// Also uploads a later edit under the item's current name.
	///
	/// - Returns: The mapping through which the recovered edit was written.
	private func uploadRecoveredEdit(at oldURL: URL, isMapped: Bool, file: StaticString = #filePath, line: UInt = #line) async throws -> WritableMapping? {
		stubCloudThatTakesUploads(reportsDates: true)
		for url in try [XCTUnwrap(url), oldURL] {
			try await adapter.startProvidingItem(at: url)
		}
		// Rounds the file's date, so that a later save can restore it exactly.
		try oldURL.saveEdit("Version 1")
		let mapping = isMapped ? try WritableMapping(of: oldURL) : nil
		if let mapping = mapping {
			mapping.write("Edition 1")
		} else {
			try oldURL.saveEdit("Edition 1")
		}
		try await adapter.startProvidingItem(at: url)
		await adapter.awaitWorkflows()
		XCTAssertEqual(["Edition 1"], uploads.withLock { $0.map(\.content) }, file: file, line: line)
		try await saveAndUpload("Second", to: url)
		XCTAssertEqual("Second", uploads.withLock { $0.last?.content }, file: file, line: line)
		return mapping
	}

	/// Until the app unmaps the file, its status change date stays the same, so only the contents tell the later save apart.
	func testSaveThroughAMappingAfterARecoveredEditIsUploaded() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		stubCloudThatTakesUploads(reportsDates: true)
		for url in try [XCTUnwrap(url), oldURL] {
			try await adapter.startProvidingItem(at: url)
		}
		try oldURL.saveEdit()
		try await adapter.startProvidingItem(at: url)
		await adapter.awaitWorkflows()
		XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) })
		let statusChangeDate = try XCTUnwrap(oldURL.getStatusChangeDate())
		let mapping = try WritableMapping(of: oldURL)
		defer {
			mapping.unmap()
		}

		mapping.write("Next")
		XCTAssertEqual(statusChangeDate, oldURL.getStatusChangeDate())
		adapter.itemChanged(at: oldURL)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Edit", "Next"], uploads.withLock { $0.map(\.content) })
	}

	private func assertLateReportUploadsNothingButALaterSaveIsUploaded(at savedURL: URL, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async throws {
		let contents = uploads.withLock { $0.map(\.content) }
		adapter.itemChanged(at: savedURL)
		await adapter.awaitWorkflows()
		XCTAssertEqual(contents, uploads.withLock { $0.map(\.content) }, message, file: file, line: line)

		try await saveAndUpload("Later edit", to: savedURL)
		XCTAssertEqual("Later edit", uploads.withLock { $0.last?.content }, message, file: file, line: line)
	}

	private func saveAndUpload(_ content: String, to localURL: URL) async throws {
		try write(content, to: localURL)
		adapter.itemChanged(at: localURL)
		await adapter.awaitWorkflows()
	}

	private func loseMainFile(at localURL: URL) throws {
		try database.write { _ = try LocalCachedFileInfo.deleteAll($0) }
		try FileManager.default.removeItem(at: localURL)
	}

	private func removeLocalFiles() throws {
		try database.write { db in
			try LocalCachedFileInfo.deleteAll(db)
			try OtherLocalFile.deleteAll(db)
			try EvictedVersion.deleteAll(db)
		}
		let folderURL = url.deletingLastPathComponent()
		for name in try FileManager.default.contentsOfDirectory(atPath: folderURL.path) {
			try FileManager.default.removeItem(at: folderURL.appendingPathComponent(name))
		}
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

	/// Without an unlock in between, only the restart of the failed upload can find the waiting edit.
	func testFailedDeletionUploadsTheWaitingEditOfAFailedUploadWhoseFileIsGone() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try cacheFailedUpload()
		let otherURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		try write("Second", to: otherURL)
		try await database.write { [itemID] in try CachedFileDBManager.trackWaitingEdit(at: otherURL, ofItemWithID: itemID!, $0) }
		try FileManager.default.removeItem(at: url)
		provider.deleteFileResponse = { _ in throw CloudProviderError.noInternetConnection }

		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await adapter.awaitWorkflows()
		// The restore submits the upload, which the first wait can miss.
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Version 1", "Second"], uploads.withLock { $0.map(\.content) })
		XCTAssertEqual(.isUploaded, try getRow().statusCode)
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID))
		try await assertLateReportUploadsNothingButALaterSaveIsUploaded(at: otherURL)
	}

	@discardableResult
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

	/// Starts with an earlier version, and serves what was uploaded last.
	private func stubCloudThatTakesUploads(reportsDates: Bool) {
		uploads.withLock { $0.removeAll() }
		let version = OSAllocatedUnfairLock(initialState: (content: "Version 1", date: TimeInterval(10)))
		let cloudPath = cloudPath
		let makeItem: @Sendable (CloudPath) -> CloudItemMetadata = { cloudPath in
			let (content, date) = version.withLock { $0 }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: reportsDates ? Date(timeIntervalSince1970: date) : nil, size: content.utf8.count)
		}
		provider.fetchItemMetadataResponse = { makeItem($0) }
		provider.downloadFileResponse = { cloudPath, localURL in
			try Data(version.withLock { $0.content }.utf8).write(to: localURL)
			return makeItem(cloudPath)
		}
		provider.uploadFileResponse = { [uploads] localURL, uploadPath, _ in
			// A file that counts as edited after every upload would go on forever.
			guard uploads.withLock({ $0.count }) < 10 else {
				throw CloudProviderError.quotaInsufficient
			}
			let content = try String(contentsOf: localURL, encoding: .utf8)
			uploads.withLock { $0.append((cloudPath: uploadPath, content: content)) }
			if uploadPath == cloudPath {
				version.withLock { $0 = (content: content, date: $0.date + 10) }
			}
			return makeItem(uploadPath)
		}
	}

	private func holdUploads() throws -> (started: XCTestExpectation, release: OneShotSignal<Void>) {
		let started = XCTestExpectation(description: "Upload started")
		let release = OneShotSignal<Void>()
		let respond = try XCTUnwrap(provider.uploadFileResponse)
		provider.uploadFileResponse = { localURL, cloudPath, replaceExisting in
			started.fulfill()
			try await release.value
			return try await respond(localURL, cloudPath, replaceExisting)
		}
		return (started, release)
	}

	private func stubMissingConnection() {
		provider.fetchItemMetadataResponse = { _ in throw CloudProviderError.noInternetConnection }
		provider.downloadFileResponse = { _, _ in throw CloudProviderError.noInternetConnection }
		provider.uploadFileResponse = { _, _, _ in throw CloudProviderError.noInternetConnection }
	}

	private func runDuringTheNextDateCheck(_ action: @escaping @Sendable () throws -> Void) {
		let respond = provider.fetchItemMetadataResponse!
		let isPending = OSAllocatedUnfairLock(initialState: true)
		provider.fetchItemMetadataResponse = { cloudPath in
			if isPending.withLock({ isPending in defer { isPending = false }; return isPending }) {
				try action()
			}
			return try await respond(cloudPath)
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
	private func cacheLocalFile(at localURL: URL, recordsContentHash: Bool = false) throws {
		try write("Original", to: localURL)
		let cachingDate = Date()
		try FileManager.default.setAttributes([.modificationDate: cachingDate.addingTimeInterval(-60)], ofItemAtPath: localURL.path)
		try database.write { db in
			try LocalCachedFileInfo(lastModifiedDate: Date(timeIntervalSince1970: 1), correspondingItem: itemID, localLastModifiedDate: cachingDate.addingTimeInterval(-30), localURL: localURL, contentHash: recordsContentHash ? localURL.computeContentHash() : nil, generationIdentifier: localURL.generationIdentifier()).save(db)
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
