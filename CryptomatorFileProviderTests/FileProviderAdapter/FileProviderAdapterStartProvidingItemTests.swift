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

	func testDownloadWhoseLocksCannotBeReadLeavesNoRecord() async throws {
		metadataManagerMock.getLockScopeThrowableError = CloudTaskTestError.correctPassthrough

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url))
		XCTAssertEqual([itemID], downloadTaskManagerMock.removedTasks.map(\.correspondingItem))
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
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
		let provider = CloudProviderErrorMock()
		provider.fetchItemMetadataResponse = { CloudItemMetadata(name: $0.lastPathComponent, cloudPath: $0, itemType: .file, lastModifiedDate: Date(timeIntervalSince1970: 10), size: 14) }
		provider.downloadFileResponse = { _, _ in throw CloudProviderError.itemNotFound }

		await XCTAssertThrowsAsyncError(try await createAdapter(provider: provider).startProvidingItem(at: url))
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
		cloudProviderMock.files[cloudPath.path] = nil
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
		adapter = try makeAdapter()
		stubProvider()
	}

	private func makeAdapter(localURLProvider: LocalURLProviderType? = nil) throws -> FileProviderAdapter {
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier)
		let deletionTaskManager = DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirectory))
		return try withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			// A stalled test runner must not exceed the delay limit.
			try FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, reparentTaskManager: ReparentTaskDBManager(database: database), deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), downloadTaskManager: DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), scheduler: WorkflowScheduler(), maxParallelUploads: 2, maxParallelDownloads: 2, provider: provider, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, fileCoordinatorFactory: { [coordinatedURLs] in RecordingFileCoordinator(coordinatedURLs: coordinatedURLs) }, notificator: fileProviderItemUpdateDelegateMock, localURLProvider: localURLProvider ?? localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil, saveDelayLimit: 600)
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

	/// An app that opens the file reads it by path, so the save is based on the downloaded version. The thumbnail service can access the file in between.
	func testSaveAfterAnAppOpenedTheNewerVersionNeedsNoCopy() async throws {
		for accesses in [[FileAccessKind.byPath, .byPath], [.byPath, .byIdentifier, .byPath]] {
			try await assertUploads(["Edit"], ofASaveAfterTheDownloadAnd: accesses)
		}
	}

	/// An app with an old document makes its only access by path right before the save, however many others came before it.
	func testSaveRightAfterTheFirstAccessByPathIsUploadedAfterTheCopyOfTheCloudVersion() async throws {
		for protection in [ReplacedVersionProtection.full, .weak(saveDeadline: Date(timeIntervalSince1970: 1))] {
			try await assertUploads(["Cloud", "Edit"], ofASaveAfterTheDownloadAnd: [.byPath], startingWith: protection)
		}
	}

	func testSaveLongAfterTheFirstAccessByPathNeedsNoCopy() async throws {
		try await assertUploads(["Edit"], ofASaveAfterTheDownloadAnd: [.byPath], isLongAfterTheLastAccess: true)
	}

	/// If an older version is on the device, Files leaves the download to the app, whose only access by path is then the download itself.
	func testSaveAfterTheAppDownloadedTheNewerVersionNeedsNoCopy() async throws {
		try await assertUploads(["Edit"], ofASaveAfterTheDownloadAnd: [], downloadedBy: .byPath, startingWith: nil, isLongAfterTheLastAccess: true)
		// Some apps make another access right before the save.
		try await assertUploads(["Edit"], ofASaveAfterTheDownloadAnd: [.byPath], downloadedBy: .byPath, startingWith: nil)
	}

	/// The access of an app with an old document can be the download as well.
	func testSaveRightAfterADownloadByPathIsUploadedAfterTheCopyOfTheCloudVersion() async throws {
		try await assertUploads(["Cloud", "Edit"], ofASaveAfterTheDownloadAnd: [], downloadedBy: .byPath, startingWith: nil)
	}

	/// Quick Look never comes by path when it opens a file.
	func testSaveLongAfterAccessesByIdentifierNeedsNoCopy() async throws {
		try await assertUploads(["Edit"], ofASaveAfterTheDownloadAnd: [.byIdentifier], isLongAfterTheLastAccess: true)
		try await assertUploads(["Edit"], ofASaveAfterTheDownloadAnd: [], startingWith: .weak(saveDeadline: Date(timeIntervalSince1970: 1)))
	}

	/// The second server reports no dates, so each access downloads.
	///
	/// - Parameter protection: The state after the download, which is itself an access. `nil` leaves it as the download left it.
	private func assertUploads(_ contents: [String], ofASaveAfterTheDownloadAnd accesses: [FileAccessKind], downloadedBy downloadKind: FileAccessKind = .byIdentifier, startingWith protection: ReplacedVersionProtection? = .full, isLongAfterTheLastAccess: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws {
		for cloudDate in [Date(timeIntervalSince1970: 10), nil] {
			let message = "Date: \(String(describing: cloudDate)), download: \(downloadKind), accesses: \(accesses), starting with: \(String(describing: protection))"
			uploads.withLock { $0.removeAll() }
			downloadRelease.fulfill(())
			try cacheLocalFile(at: url)
			stubCloudVersion("Cloud", lastModifiedDate: cloudDate)
			try await adapter.startProvidingItem(at: url, kind: downloadKind)
			if let protection {
				XCTAssertEqual(.full, try cachedFileManager.getLocalCachedFileInfo(for: itemID)?.protection, message, file: file, line: line)
				try database.setProtection(protection, ofFileAt: url, ofItemWithID: itemID)
			}
			for kind in accesses {
				try await adapter.startProvidingItem(at: url, kind: kind)
			}
			if isLongAfterTheLastAccess {
				try expireSaveDeadline(ofFileAt: url)
			}

			try await saveAndUpload("Edit", to: url)

			XCTAssertEqual(contents, uploads.withLock { $0.map(\.content) }, message, file: file, line: line)
			XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), message, file: file, line: line)
		}
	}

	/// Leaves everything but the deadline as the accesses left it.
	private func expireSaveDeadline(ofFileAt url: URL) throws {
		let saveDeadline = Date(timeIntervalSince1970: 1)
		switch try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.protection {
		case .weak:
			try database.setProtection(.weak(saveDeadline: saveDeadline), ofFileAt: url, ofItemWithID: itemID)
		case .ended:
			try database.setProtection(.ended(saveDeadline: saveDeadline), ofFileAt: url, ofItemWithID: itemID)
		case .full, .some(.none), nil:
			break
		}
	}

	/// An app can still hold the version that was there before the cache was cleared.
	func testDownloadInPlaceOfAnEvictedOlderVersionDoesNotCountAsAnAccess() async throws {
		for reportsDates in [true, false] {
			let message = "Dates: \(reportsDates)"
			uploads.withLock { $0.removeAll() }
			downloadRelease.fulfill(())
			stubCloudVersion("Older", lastModifiedDate: reportsDates ? Date(timeIntervalSince1970: 5) : nil)
			try await adapter.startProvidingItem(at: url)
			try cachedFileManager.clearCache()
			stubCloudVersion("Cloud", lastModifiedDate: reportsDates ? Date(timeIntervalSince1970: 10) : nil)

			try await adapter.startProvidingItem(at: url)
			try expireSaveDeadline(ofFileAt: url)
			try await saveAndUpload("Edit", to: url)

			XCTAssertEqual(["Cloud", "Edit"], uploads.withLock { $0.map(\.content) }, message)
			try removeLocalFiles()
		}
	}

	private struct OverlapTestCase {
		let description: String
		var firstVersion: (content: String, date: Date)?
		var isEvicted = false
	}

	/// Files and the thumbnail service can both ask for the newer version before either download ends. The second download then replaces nothing.
	func testSaveLongAfterTwoOverlappingDownloadsNeedsNoCopy() async throws {
		let cloudDate = Date(timeIntervalSince1970: 10)
		let olderVersion = (content: "Older", date: Date(timeIntervalSince1970: 5))
		let cases = [
			OverlapTestCase(description: "older file", firstVersion: olderVersion),
			OverlapTestCase(description: "evicted older version", firstVersion: olderVersion, isEvicted: true),
			OverlapTestCase(description: "evicted current version", firstVersion: ("Cloud", cloudDate), isEvicted: true),
			OverlapTestCase(description: "nothing")
		]
		for testCase in cases {
			for reportsDates in [true, false] {
				let message = "\(testCase.description), dates: \(reportsDates)"
				uploads.withLock { $0.removeAll() }
				if let firstVersion = testCase.firstVersion {
					stubCloudVersion(firstVersion.content, lastModifiedDate: reportsDates ? firstVersion.date : nil)
					try await adapter.startProvidingItem(at: url)
				}
				if testCase.isEvicted {
					try cachedFileManager.clearCache()
				}
				stubCloudVersion("Cloud", lastModifiedDate: reportsDates ? cloudDate : nil)
				let downloads = try holdDownloads(count: 2)
				let opened = XCTestExpectation(description: "Opened")
				opened.expectedFulfillmentCount = 2
				for _ in 1 ... 2 {
					adapter.startProvidingItem(at: url, kind: .byIdentifier) { error in
						XCTAssertNil(error, message)
						opened.fulfill()
					}
				}
				await fulfillment(of: [downloads.started], timeout: 120.0)
				downloads.release.fulfill(())
				await fulfillment(of: [opened], timeout: 120.0)
				try expireSaveDeadline(ofFileAt: url)

				try await saveAndUpload("Edit", to: url)

				XCTAssertEqual(["Edit"], uploads.withLock { $0.map(\.content) }, message)
				try removeLocalFiles()
			}
		}
	}

	/// The access makes the clone under the item's new name, which holds the version that the item had before the rename.
	func testAccessToARenamedFileCountsLikeOneBeforeTheRename() async throws {
		let oldURL = url.deletingLastPathComponent().appendingPathComponent("Old Name")
		for protection in [ReplacedVersionProtection.full, .weak(saveDeadline: Date(timeIntervalSince1970: 1))] {
			for kind in [FileAccessKind.byIdentifier, .byPath] {
				for isLongAfterTheAccess in [true, false] {
					let message = "\(protection), \(kind), long after the access: \(isLongAfterTheAccess)"
					stubCloudThatTakesUploads(reportsDates: true)
					try await adapter.startProvidingItem(at: oldURL)
					try database.setProtection(protection, ofFileAt: oldURL, ofItemWithID: itemID)

					try await adapter.startProvidingItem(at: url, kind: kind)
					if isLongAfterTheAccess {
						try expireSaveDeadline(ofFileAt: url)
					}
					try await saveAndUpload("Edit", to: url)

					XCTAssertEqual(isLongAfterTheAccess ? ["Edit"] : ["Version 1", "Edit"], uploads.withLock { $0.map(\.content) }, message)
					try removeLocalFiles()
				}
			}
		}
	}

	/// The first access replaces the older version by a clone, and the second one ends before it.
	func testSaveAfterTwoOverlappingAccessesToACloneIsJudgedByTheLastOne() async throws {
		for isLongAfterTheLastAccess in [true, false] {
			try await uploadVersion2(to: url.deletingLastPathComponent().appendingPathComponent("New Name"))
			let dateCheck = holdNextDateCheck()
			let completed = XCTestExpectation(description: "Completed")
			adapter.startProvidingItem(at: url, kind: .byIdentifier) { error in
				XCTAssertNil(error)
				completed.fulfill()
			}
			await fulfillment(of: [dateCheck.started], timeout: 120.0)

			try await adapter.startProvidingItem(at: url, kind: .byIdentifier)
			try expireSaveDeadline(ofFileAt: url)
			dateCheck.release.fulfill(())
			await fulfillment(of: [completed], timeout: 120.0)
			if isLongAfterTheLastAccess {
				try expireSaveDeadline(ofFileAt: url)
			}
			try await saveAndUpload("Edit", to: url)

			let copies = isLongAfterTheLastAccess ? [] : ["Version 2"]
			XCTAssertEqual(["Version 2"] + copies + ["Edit"], uploads.withLock { $0.map(\.content) }, "Long after the last access: \(isLongAfterTheLastAccess)")
			try removeLocalFiles()
		}
	}

	private struct FailureTestCase {
		let description: String
		let expectedError: NSError
		let prepare: () throws -> Void
	}

	/// The app saves the old document even if its access before the save fails.
	func testSaveAfterAFailedAccessKeepsTheReplacedVersionAsACopy() async throws {
		let cases = [
			FailureTestCase(description: "refused date check", expectedError: CocoaError(.fileReadNoPermission) as NSError, prepare: {
				self.runDuringTheNextDateCheck { throw CloudProviderError.unauthorized }
			}),
			FailureTestCase(description: "cancelled", expectedError: CocoaError(.userCancelled) as NSError, prepare: {
				self.runDuringTheNextDateCheck { throw CancellationError() }
			}),
			FailureTestCase(description: "refused date check after another access counted", expectedError: CocoaError(.fileReadNoPermission) as NSError, prepare: { [database, url, itemID] in
				self.runDuringTheNextDateCheck {
					try database!.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url!, ofItemWithID: itemID!)
					throw CloudProviderError.unauthorized
				}
			}),
			FailureTestCase(description: "pending deletion", expectedError: NSFileProviderError(.noSuchItem) as NSError, prepare: {
				try self.setDeletionPending(true)
			})
		]
		for testCase in cases {
			for reportsDates in [true, false] {
				let message = "\(testCase.description), dates: \(reportsDates)"
				stubCloudThatTakesUploads(reportsDates: reportsDates)
				try await adapter.startProvidingItem(at: url)
				try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: itemID)
				try testCase.prepare()

				await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url, kind: .byPath)) { error in
					XCTAssertEqual(testCase.expectedError, error as NSError, message)
				}
				try setDeletionPending(false)
				try await saveAndUpload("Edit", to: url)

				XCTAssertEqual(["Version 1", "Edit"], uploads.withLock { $0.map(\.content) }, message)
				try removeLocalFiles()
			}
		}
	}

	/// The app saves the old document even if its access before the save never ends.
	func testSaveAfterAnAccessThatTheExtensionDidNotFinishKeepsTheReplacedVersionAsACopy() async throws {
		for reportsDates in [true, false] {
			let message = "Dates: \(reportsDates)"
			stubCloudThatTakesUploads(reportsDates: reportsDates)
			try await adapter.startProvidingItem(at: url)
			try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: itemID)
			let dateCheck = holdNextDateCheck()
			let completed = XCTestExpectation(description: "Completed")
			adapter.startProvidingItem(at: url, kind: .byPath) { _ in completed.fulfill() }
			await fulfillment(of: [dateCheck.started], timeout: 120.0)
			let abandonedAdapter = adapter

			adapter = try makeAdapter()
			try write("Edit", to: url)
			adapter.recoverStuckUploads()
			await adapter.awaitWorkflows()

			XCTAssertEqual(["Version 1", "Edit"], uploads.withLock { $0.map(\.content) }, message)
			dateCheck.release.fulfill(())
			await fulfillment(of: [completed], timeout: 120.0)
			await abandonedAdapter?.awaitWorkflows()
			try removeLocalFiles()
		}
	}

	/// If the failed access counted as well, the two together would end the protection.
	func testSaveAfterAnAccessThatFailsLateAndASecondOneKeepsTheReplacedVersionAsACopy() async throws {
		for reportsDates in [true, false] {
			let message = "Dates: \(reportsDates)"
			stubCloudThatTakesUploads(reportsDates: reportsDates)
			adapter = try makeAdapter()
			try await adapter.startProvidingItem(at: url)
			try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: itemID)
			// The second lookup of an access comes once the file is in place.
			adapter = try makeAdapter(localURLProvider: LookupObservingURLProvider(skippedLookups: 1) {
				try self.setDeletionPending(true)
			})

			await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url, kind: .byPath)) { error in
				XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, error as NSError, message)
			}
			try setDeletionPending(false)
			try await adapter.startProvidingItem(at: url, kind: .byPath)
			try await saveAndUpload("Edit", to: url)

			XCTAssertEqual(["Version 1", "Edit"], uploads.withLock { $0.map(\.content) }, message)
			try removeLocalFiles()
		}
	}

	/// The app gets the file all the same, so its save has to be protected like one after a failed access.
	func testSaveAfterAnAccessThatCannotBeRecordedKeepsTheReplacedVersionAsACopy() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try await adapter.startProvidingItem(at: url)
		try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: itemID)
		// Refuses only the state after an access by path.
		try await database.write { try $0.execute(sql: "CREATE TRIGGER refuseAccess BEFORE UPDATE ON cachedFiles WHEN NOT NEW.replacedAnotherVersion BEGIN SELECT RAISE(ABORT, 'Refused'); END") }

		try await adapter.startProvidingItem(at: url, kind: .byPath)

		try await database.write { try $0.execute(sql: "DROP TRIGGER refuseAccess") }
		try await saveAndUpload("Edit", to: url)
		XCTAssertEqual(["Version 1", "Edit"], uploads.withLock { $0.map(\.content) })
	}

	/// If the app got the file, nothing would protect its save in case the extension ends.
	func testAccessWhoseStartCannotBeRecordedFails() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try await adapter.startProvidingItem(at: url)
		try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: itemID)
		try await database.write { try $0.execute(sql: "CREATE TRIGGER refuseStart BEFORE UPDATE ON cachedFiles WHEN NEW.replacedAnotherVersion AND NEW.protectSavesBefore IS NULL BEGIN SELECT RAISE(ABORT, 'Refused'); END") }

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url, kind: .byPath)) { error in
			XCTAssert(error is DatabaseError, "\(error)")
		}
	}

	/// Hides the item, so that looking it up fails.
	private func setDeletionPending(_ isPending: Bool) throws {
		try database.write { db in
			if isPending {
				try DeletionTaskRecord(correspondingItem: itemID, cloudPath: cloudPath, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, itemType: .file).insert(db)
			} else {
				try DeletionTaskRecord.deleteAll(db)
			}
		}
	}

	func testSaveOfTheOpenedVersionThatAnAppMappedBeforeNeedsNoCopy() async throws {
		downloadRelease.fulfill(())
		try cacheLocalFile(at: url)
		for kind in [FileAccessKind.byIdentifier, .byPath] {
			try await adapter.startProvidingItem(at: url, kind: kind)
		}
		let mapping = try WritableMapping(of: url)
		try await adapter.startProvidingItem(at: url, kind: .byPath)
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
		// An app reads the file by path when it opens it, and the system provides it again before the app writes a save.
		try await adapter.startProvidingItem(at: url, kind: .byPath)
		try await adapter.startProvidingItem(at: url, kind: .byPath)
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
			provider.uploadFileResponse = { localURL, cloudPath, mode in
				uploadStarted.fulfill()
				guard !isOffline else {
					throw CloudProviderError.noInternetConnection
				}
				try await uploadRelease.value
				return try await respond(localURL, cloudPath, mode)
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
			for (isCacheCleared, isAccessedByPath) in [(false, false), (false, true), (true, false), (true, true)] {
				let message = "Dates: \(reportsDates), cleared: \(isCacheCleared), accessed by path: \(isAccessedByPath)"
				try await uploadVersion2(to: newURL, reportsDates: reportsDates, clearsCache: isCacheCleared)

				try await adapter.startProvidingItem(at: url)
				XCTAssertEqual(.full, try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.protection, "The access that brings another version must not count, \(message)")
				if isAccessedByPath {
					// The system can access the file once more right before the save.
					try await adapter.startProvidingItem(at: url, kind: .byPath)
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
		for kind in [FileAccessKind.byIdentifier, .byPath] {
			try await adapter.startProvidingItem(at: url, kind: kind)
		}
		try await saveAndUpload("Edit of Version 1", to: url)

		try await saveAndUpload("Second edit", to: url)
		try await adapter.startProvidingItem(at: url, kind: .byPath)
		try await saveAndUpload("Third edit", to: url)

		XCTAssertEqual(["Version 2", "Version 2", "Edit of Version 1", "Second edit", "Third edit"], uploads.withLock { $0.map(\.content) })
	}

	/// The other upload sends the contents that the waiting file was cloned from, so only the protection tells that the waiting save is based on another version.
	func testSaveOfAnOldDocumentThatWaitsForAnotherUploadKeepsTheReplacedVersionAsACopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try await uploadVersion2(to: newURL)
		for kind in [FileAccessKind.byIdentifier, .byPath] {
			try await adapter.startProvidingItem(at: url, kind: kind)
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
	func testUnreportedSaveThatGoesBeforeAnotherSaveIsJudgedByItsOwnTime() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for isSavedBeforeTheDeadline in [true, false] {
			for isAccessedBeforeTheSave in [false, true] {
				try await uploadVersion2(to: newURL)
				try await adapter.startProvidingItem(at: url)
				try write("Edit of Version 1", to: url)
				// Passed in both cases by the time of the other save's report.
				let saveDeadline = try isSavedBeforeTheDeadline ? Date() : XCTUnwrap(url.getStatusChangeDate()).addingTimeInterval(-1)
				try database.setProtection(.ended(saveDeadline: saveDeadline), ofFileAt: url, ofItemWithID: itemID)
				if isAccessedBeforeTheSave {
					try await adapter.startProvidingItem(at: newURL)
				}
				try write("Edit of Version 2", to: newURL)

				adapter.itemChanged(at: newURL)
				await adapter.awaitWorkflows()

				let message = "Saved before the deadline: \(isSavedBeforeTheDeadline), accessed before the save: \(isAccessedBeforeTheSave)"
				let copies = isSavedBeforeTheDeadline ? ["Version 2"] : []
				XCTAssertEqual(["Version 2"] + copies + ["Edit of Version 1", "Edit of Version 1", "Edit of Version 2"], uploads.withLock { $0.map(\.content) }, message)
				XCTAssertEqual([true] + copies.map { _ in false } + [true, false, true], uploads.withLock { $0.map { $0.cloudPath == cloudPath } }, message)
				try removeLocalFiles()
			}
		}
	}

	func testReportedSaveIsJudgedByItsOwnTimeAndNotByThatOfItsReport() async throws {
		for isSavedBeforeTheDeadline in [true, false] {
			stubCloudThatTakesUploads(reportsDates: true)
			try await adapter.startProvidingItem(at: url)
			try write("Edit", to: url)
			let saveDeadline = try isSavedBeforeTheDeadline ? Date() : XCTUnwrap(url.getStatusChangeDate()).addingTimeInterval(-1)
			try database.setProtection(.weak(saveDeadline: saveDeadline), ofFileAt: url, ofItemWithID: itemID)
			try await Task.sleep(for: .milliseconds(10))

			adapter.itemChanged(at: url)
			await adapter.awaitWorkflows()

			XCTAssertEqual(isSavedBeforeTheDeadline ? ["Version 1", "Edit"] : ["Edit"], uploads.withLock { $0.map(\.content) }, "Saved before the deadline: \(isSavedBeforeTheDeadline)")
			try removeLocalFiles()
		}
	}

	/// The end of the mapping moves the status change date, so the time has to be read before anything else.
	func testReportedSaveThroughAMappingThatEndsMeanwhileIsJudgedByTheTimeOfTheReport() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try await adapter.startProvidingItem(at: url)
		let mapping = try WritableMapping(of: url)
		mapping.write("Edition 1")
		let localURLProvider = LookupObservingURLProvider { [database, url, itemID] in
			try database!.setProtection(.ended(saveDeadline: Date()), ofFileAt: url!, ofItemWithID: itemID!)
			Thread.sleep(forTimeInterval: 0.01)
			mapping.unmap()
		}
		adapter = try makeAdapter(localURLProvider: localURLProvider)

		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Version 1", "Edition 1"], uploads.withLock { $0.map(\.content) })
	}

	func testSaveThroughAMappingThatIsReportedLongAfterTheLastAccessNeedsNoCopy() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try await adapter.startProvidingItem(at: url)
		try database.setProtection(.ended(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: itemID)
		let mapping = try WritableMapping(of: url)
		defer { mapping.unmap() }
		mapping.write("Edition 1")

		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Edition 1"], uploads.withLock { $0.map(\.content) })
	}

	/// The maintenance mode refuses the registration and the record of its failure, but not the judgment.
	func testReportedSaveInMaintenanceModeIsJudgedBeforeRetryRegistersIt() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try await adapter.startProvidingItem(at: url)
		try write("Edit", to: url)
		try database.setProtection(.ended(saveDeadline: Date()), ofFileAt: url, ofItemWithID: itemID)
		let maintenanceManager = MaintenanceDBManager(database: database)
		try maintenanceManager.enableMaintenanceMode()

		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID))
		try await Task.sleep(for: .milliseconds(10))
		try url.moveStatusChangeDate()
		try maintenanceManager.disableMaintenanceMode(operationID: "Test")
		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		let taskRecord = try XCTUnwrap(uploadTaskManager.getTaskRecord(for: itemID))
		XCTAssertNil(taskRecord.baseCloudDate)
		XCTAssertNil(taskRecord.baseContentHash)
		await adapter.awaitWorkflows()
		XCTAssertEqual(["Version 1", "Edit"], uploads.withLock { $0.map(\.content) })
	}

	/// The file can lose the time of the save before the upload goes on.
	func testUnlockJudgesAnEditBehindAnUploadThatNeedsTheOpenApp() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for (saveDelay, expectedProtection) in [(-1, .full), (1, .none)] as [(TimeInterval, ReplacedVersionProtection)] {
			let message = "Saved \(saveDelay) s after the deadline"
			stubCloudThatTakesUploads(reportsDates: true)
			for url in try [newURL, XCTUnwrap(url)] {
				try await adapter.startProvidingItem(at: url)
			}
			try write("Paused", to: newURL)
			let registeredUpload = try uploadTaskManager.registerUpload(forItemWithID: itemID, localURL: newURL, lastModifiedDate: nil)
			let taskRecord = try XCTUnwrap(registeredUpload).taskRecord
			_ = try uploadTaskManager.recordFailure(of: taskRecord, error: UploadPauseError.needsOpenApp as NSError, finishedTransfer: nil)
			try write("Edit", to: url)
			try database.setProtection(.ended(saveDeadline: XCTUnwrap(url.getStatusChangeDate()).addingTimeInterval(-saveDelay)), ofFileAt: url, ofItemWithID: itemID)

			adapter.recoverStuckUploads()
			await adapter.awaitWorkflows()

			XCTAssertEqual(expectedProtection, try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.protection, message)
			let storedRecord = try XCTUnwrap(uploadTaskManager.getTaskRecord(for: itemID), message)
			XCTAssertEqual(taskRecord.attemptID, storedRecord.attemptID, message)
			XCTAssertEqual(.needsOpenApp, storedRecord.failedWithError as? UploadPauseError, message)
			XCTAssertEqual([], uploads.withLock { $0.map(\.content) }, message)
			try uploadTaskManager.removeTaskRecord(for: itemID)
			try itemMetadataManager.setStatusCode(to: .isUploaded, forItemWithID: itemID)
			try removeLocalFiles()
		}
	}

	private struct RetryTestCase {
		let description: String
		var isGoneInTheCloud = false
		var isCreationRefused = false
		var hasNameCollision = false
		let expectedUploads: [String]
	}

	/// Retry takes the unchanged newer version for the file to upload, and must not make it the base of the save, however it ends.
	func testSaveOfAnOldDocumentDuringARetryWithoutAnEditKeepsTheReplacedVersionAsACopy() async throws {
		let cases = [
			RetryTestCase(description: "found", expectedUploads: ["Version 1", "Edit"]),
			RetryTestCase(description: "created again", isGoneInTheCloud: true, expectedUploads: ["Version 1", "Version 1", "Edit"]),
			RetryTestCase(description: "found after a refused creation", isGoneInTheCloud: true, isCreationRefused: true, expectedUploads: ["Version 1", "Edit"]),
			RetryTestCase(description: "created after a name collision", hasNameCollision: true, expectedUploads: ["Version 1", "Version 1", "Edit"])
		]
		for testCase in cases {
			stubCloudThatTakesUploads(reportsDates: true)
			try await adapter.startProvidingItem(at: url)
			try database.setProtection(.full, ofFileAt: url, ofItemWithID: itemID)
			try itemMetadataManager.setStatusCode(to: .uploadError, forItemWithID: itemID)
			if testCase.hasNameCollision {
				_ = try uploadTaskManager.recordFailure(forItemWithID: itemID, savedFileURL: nil, error: NSFileProviderError(.filenameCollision) as NSError)
			}
			if testCase.isGoneInTheCloud {
				runDuringTheNextDateCheck { throw CloudProviderError.itemNotFound }
			}
			let respond = try XCTUnwrap(provider.uploadFileResponse)
			let isRefused = OSAllocatedUnfairLock(initialState: testCase.isCreationRefused)
			provider.uploadFileResponse = { localURL, cloudPath, mode in
				if isRefused.withLock({ isRefused in defer { isRefused = false }; return isRefused }) {
					throw CloudProviderError.itemAlreadyExists
				}
				return try await respond(localURL, cloudPath, mode)
			}
			let sendsTheFile = testCase.hasNameCollision || testCase.isGoneInTheCloud && !testCase.isCreationRefused
			let transfer = try sendsTheFile ? holdUploads() : holdDownloads(count: 1)
			adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
			await fulfillment(of: [transfer.started], timeout: 120.0)

			try write("Edit", to: url)
			adapter.itemChanged(at: url)
			transfer.release.fulfill(())
			await adapter.awaitWorkflows()

			XCTAssertEqual(testCase.expectedUploads, uploads.withLock { $0.map(\.content) }, testCase.description)
			try removeLocalFiles()
		}
	}

	/// The collision leaves the record without a known base, so only the finished upload tells what the later save is based on.
	func testSaveDuringTheUploadAfterANameCollisionNeedsNoCopyOfTheEarlierOne() async throws {
		stubCloudThatTakesUploads(reportsDates: true)
		try await adapter.startProvidingItem(at: url)
		_ = try uploadTaskManager.recordFailure(forItemWithID: itemID, savedFileURL: nil, error: NSFileProviderError(.filenameCollision) as NSError)
		let upload = try holdUploads()
		adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await fulfillment(of: [upload.started], timeout: 120.0)

		try write("Edit", to: url)
		adapter.itemChanged(at: url)
		upload.release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Version 1", "Edit"], uploads.withLock { $0.map(\.content) })
	}

	/// The later save is based on the earlier one, which Retry finds in the cloud. An old document's save has no known base itself.
	func testSaveDuringARetryOfAnUploadWhoseAnswerWasLostNeedsNoCopyOfTheEarlierOne() async throws {
		for protection in [ReplacedVersionProtection.none, .full] {
			stubCloudThatTakesUploads(reportsDates: true)
			try await adapter.startProvidingItem(at: url)
			try database.setProtection(protection, ofFileAt: url, ofItemWithID: itemID)
			let respond = try XCTUnwrap(provider.uploadFileResponse)
			provider.uploadFileResponse = { [cloudPath] localURL, uploadPath, mode in
				let cloudItemMetadata = try await respond(localURL, uploadPath, mode)
				guard uploadPath != cloudPath else {
					throw CloudProviderError.noInternetConnection
				}
				return cloudItemMetadata
			}
			try await saveAndUpload("Edit 1", to: url)
			provider.uploadFileResponse = respond
			let comparison = try holdDownloads(count: 1)
			adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
			await fulfillment(of: [comparison.started], timeout: 120.0)

			try write("Edit 2", to: url)
			adapter.itemChanged(at: url)
			comparison.release.fulfill(())
			await adapter.awaitWorkflows()

			let copies = protection == .full ? ["Version 1"] : []
			XCTAssertEqual(copies + ["Edit 1", "Edit 2"], uploads.withLock { $0.map(\.content) }, "\(protection)")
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

	/// The access leaves the edited file to its report. If it counted, the save would lose its protection.
	func testSaveOfAnOldDocumentThatIsAccessedBeforeItsReportKeepsTheReplacedVersionAsACopy() async throws {
		for reportsDates in [true, false] {
			let message = "Dates: \(reportsDates)"
			stubCloudThatTakesUploads(reportsDates: reportsDates)
			try await adapter.startProvidingItem(at: url)
			try write("Edit", to: url)
			try database.setProtection(.ended(saveDeadline: Date()), ofFileAt: url, ofItemWithID: itemID)

			try await adapter.startProvidingItem(at: url, kind: .byPath)

			// Without dates, the access downloads, and the download registers the edit.
			if reportsDates {
				XCTAssertEqual(.full, try cachedFileManager.getLocalCachedFileInfo(for: itemID)?.protection)
				XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID))
			}
			adapter.itemChanged(at: url)
			await adapter.awaitWorkflows()
			XCTAssertEqual(["Version 1", "Edit"], uploads.withLock { $0.map(\.content) }, message)
			try removeLocalFiles()
		}
	}

	func testSaveWhoseExtensionEndedBeforeTheReportIsJudgedByItsOwnTime() async throws {
		for reportsDates in [true, false] {
			for isSavedBeforeTheDeadline in [true, false] {
				let message = "Dates: \(reportsDates), saved before the deadline: \(isSavedBeforeTheDeadline)"
				stubCloudThatTakesUploads(reportsDates: reportsDates)
				try await adapter.startProvidingItem(at: url)
				try write("Edit", to: url)
				let saveDeadline = try isSavedBeforeTheDeadline ? Date() : XCTUnwrap(url.getStatusChangeDate()).addingTimeInterval(-1)
				try database.setProtection(.ended(saveDeadline: saveDeadline), ofFileAt: url, ofItemWithID: itemID)
				XCTAssertNil(try uploadTaskManager.getTaskRecord(for: itemID), message)
				// Lets the deadline pass before the recovery.
				try await Task.sleep(for: .milliseconds(10))

				adapter = try makeAdapter()
				adapter.recoverStuckUploads()
				await adapter.awaitWorkflows()

				XCTAssertEqual(isSavedBeforeTheDeadline ? ["Version 1", "Edit"] : ["Edit"], uploads.withLock { $0.map(\.content) }, message)
				try removeLocalFiles()
			}
		}
	}

	func testUnreportedSaveKeepsTheReplacedVersionOnlyIfAnAccessMayBeUnrecorded() async throws {
		for reportsDates in [true, false] {
			for mayHaveUnrecordedAccess in [true, false] {
				let message = "Dates: \(reportsDates), unrecorded access: \(mayHaveUnrecordedAccess)"
				stubCloudThatTakesUploads(reportsDates: reportsDates)
				try await adapter.startProvidingItem(at: url)
				try database.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: itemID)
				try write("Edit", to: url)

				if mayHaveUnrecordedAccess {
					try await database.write { try LocalCachedFileInfo.assumeUnrecordedAccesses(in: $0) }
				}

				adapter = try makeAdapter()
				adapter.recoverStuckUploads()
				await adapter.awaitWorkflows()

				let contents = mayHaveUnrecordedAccess ? ["Version 1", "Edit"] : ["Edit"]
				XCTAssertEqual(contents, uploads.withLock { $0.map(\.content) }, message)
				adapter.itemChanged(at: url)
				await adapter.awaitWorkflows()
				XCTAssertEqual(contents, uploads.withLock { $0.map(\.content) }, "Late report, \(message)")
				try removeLocalFiles()
			}
		}
	}

	/// If the save counted as based on "Version 2", Retry would replace that version once the folder is back.
	func testSaveOfAnOldDocumentInAVanishedFolderCountsAsBasedOnAnUnknownVersion() async throws {
		try await uploadVersion2(to: url.deletingLastPathComponent().appendingPathComponent("New Name"))
		for kind in [FileAccessKind.byIdentifier, .byPath] {
			try await adapter.startProvidingItem(at: url, kind: kind)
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

	/// The cloud holds "Version 2" when the save is registered, so only the protection tells that the save is based on another version.
	private func assertUnreportedSaveOfAnOldDocumentKeepsTheReplacedVersionAsACopy(reportsDates: Bool = true, file: StaticString = #filePath, line: UInt = #line, _ action: (_ newURL: URL, _ save: @escaping @Sendable () throws -> Void) async throws -> Void) async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		try await uploadVersion2(to: newURL, reportsDates: reportsDates)
		for kind in [FileAccessKind.byIdentifier, .byPath] {
			try await adapter.startProvidingItem(at: url, kind: kind)
		}

		try await action(newURL) { [url] in try Data("Edit of Version 1".utf8).write(to: url!) }
		await adapter.awaitWorkflows()
		let contents = uploads.withLock { $0.map(\.content) }
		XCTAssertEqual("Edit of Version 1", contents.last, "The save has to be registered before its report", file: file, line: line)
		adapter.itemChanged(at: url)
		await adapter.awaitWorkflows()

		XCTAssertEqual(contents, uploads.withLock { $0.map(\.content) }, file: file, line: line)
		XCTAssertEqual(["Version 2"], uploads.withLock { $0.filter { $0.cloudPath != cloudPath }.map(\.content) }, file: file, line: line)
	}

	func testAccessUnderAnotherNameLongBeforeASaveCausesNoCopy() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		// The first access makes the clone.
		for accesses in [[FileAccessKind.byIdentifier, .byPath], [.byPath]] {
			try await uploadVersion2(to: newURL)
			for kind in accesses {
				try await adapter.startProvidingItem(at: url, kind: kind)
			}
			try await adapter.startProvidingItem(at: newURL, kind: .byPath)
			try expireSaveDeadline(ofFileAt: url)

			try await saveAndUpload("Edit of Version 2", to: url)

			XCTAssertEqual(["Version 2", "Edit of Version 2"], uploads.withLock { $0.map(\.content) }, "\(accesses)")
			try removeLocalFiles()
		}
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
	func testAccessByPathCountsAlthoughItClonesTheSameVersionAgain() async throws {
		let newURL = url.deletingLastPathComponent().appendingPathComponent("New Name")
		for (protection, copies) in [(ReplacedVersionProtection.full, ["Version 2"]), (.ended(saveDeadline: Date(timeIntervalSinceNow: 600)), [])] {
			try await uploadVersion2(to: newURL)
			try await adapter.startProvidingItem(at: url)
			try database.setProtection(protection, ofFileAt: url, ofItemWithID: itemID)
			let generationIdentifier = try url.generationIdentifier()
			try WritableMapping(of: newURL).unmap()

			try await adapter.startProvidingItem(at: url, kind: .byPath)

			XCTAssertNotEqual(generationIdentifier, try url.generationIdentifier(), "The file has to be cloned again")
			try await saveAndUpload("Edit of Version 1", to: url)
			XCTAssertEqual(["Version 2"] + copies + ["Edit of Version 1"], uploads.withLock { $0.map(\.content) }, "\(protection)")
			try removeLocalFiles()
		}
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
		provider.uploadFileResponse = { localURL, cloudPath, mode in
			try await uploadRelease.value
			return try await respond(localURL, cloudPath, mode)
		}
		let adapter = try XCTUnwrap(adapter)
		runDuringTheNextDateCheck {
			try Data("Version 2".utf8).write(to: newURL)
			adapter.itemChanged(at: newURL)
		}

		try await adapter.startProvidingItem(at: url)
		XCTAssertEqual("Version 2", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual(.full, try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.protection, "The access that brings another version must not count")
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
		provider.uploadFileResponse = { localURL, cloudPath, mode in
			let response = try await respond(localURL, cloudPath, mode)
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
		adapter.startProvidingItem(at: url, kind: .byIdentifier) { error in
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
		provider.uploadFileResponse = { localURL, cloudPath, mode in
			started.fulfill()
			try await release.value
			return try await respond(localURL, cloudPath, mode)
		}
		return (started, release)
	}

	private func holdDownloads(count: Int) throws -> (started: XCTestExpectation, release: OneShotSignal<Void>) {
		let started = XCTestExpectation(description: "Downloads started")
		started.expectedFulfillmentCount = count
		let release = OneShotSignal<Void>()
		let respond = try XCTUnwrap(provider.downloadFileResponse)
		provider.downloadFileResponse = { cloudPath, localURL in
			started.fulfill()
			try await release.value
			return try await respond(cloudPath, localURL)
		}
		return (started, release)
	}

	private func holdNextDateCheck() -> (started: XCTestExpectation, release: OneShotSignal<Void>) {
		let started = XCTestExpectation(description: "Date check started")
		let release = OneShotSignal<Void>()
		runDuringTheNextDateCheck {
			started.fulfill()
			try await release.value
		}
		return (started, release)
	}

	private func stubMissingConnection() {
		provider.fetchItemMetadataResponse = { _ in throw CloudProviderError.noInternetConnection }
		provider.downloadFileResponse = { _, _ in throw CloudProviderError.noInternetConnection }
		provider.uploadFileResponse = { _, _, _ in throw CloudProviderError.noInternetConnection }
	}

	private func runDuringTheNextDateCheck(_ action: @escaping @Sendable () async throws -> Void) {
		let respond = provider.fetchItemMetadataResponse!
		let isPending = OSAllocatedUnfairLock(initialState: true)
		provider.fetchItemMetadataResponse = { cloudPath in
			if isPending.withLock({ isPending in defer { isPending = false }; return isPending }) {
				try await action()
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

/// Runs the action once, when the adapter looks up the item of a URL after the skipped lookups. The adapter makes its first lookup before it waits for the database.
///
/// @unchecked Sendable: test double, never touched concurrently
private final class LookupObservingURLProvider: LocalURLProviderType, @unchecked Sendable {
	private var skippedLookups: Int
	private var action: (() throws -> Void)?

	init(skippedLookups: Int = 0, action: @escaping () throws -> Void) {
		self.skippedLookups = skippedLookups
		self.action = action
	}

	var domainIdentifier: NSFileProviderDomainIdentifier {
		guard skippedLookups == 0 else {
			skippedLookups -= 1
			return .test
		}
		let action = action
		self.action = nil
		XCTAssertNoThrow(try action?())
		return .test
	}

	func itemIdentifierDirectoryURLForItem(withPersistentIdentifier _: NSFileProviderItemIdentifier) -> URL? {
		return nil
	}
}
