//
//  FileProviderAdapterStartProvidingItemTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 08.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderAdapterStartProvidingItemTests: FileProviderAdapterTestCase {
	private let itemID: Int64 = 2
	private let cloudPath = CloudPath("/File 1")
	private lazy var itemMetadata = ItemMetadata(id: 2, name: "File 1", type: .file, size: 14, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
	private lazy var itemDirectory = tmpDirectory.appendingPathComponent("/\(itemID)")
	private lazy var url = itemDirectory.appendingPathComponent("File 1")
	private let localChangedFileContent = "Local changed file content"
	private var scratchFolderNamesBeforeStart = Set<String>()
	private var scratchFolderDuringImport: URL?

	override func setUp() async throws {
		try await super.setUp()
		try metadataManagerMock.cacheMetadata(itemMetadata)
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
	}

	func testStartProvidingItemNoLocalVersion() async throws {
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		assertMetadataUpdated()
		assertItemRemovedFromWorkingSet()
		XCTAssertEqual([itemID], downloadTaskManagerMock.removedTasks.map(\.correspondingItem))
	}

	func testStartProvidingItemWithUpToDateLocalVersion() async throws {
		try await simulateExistingLocalFileByDownloadingFile()
		XCTAssert(FileManager.default.fileExists(atPath: url.path))
		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		XCTAssertEqual(1, metadataManagerMock.updatedMetadata.count, "Unexpected change of cached metadata.")
		assertItemRemovedFromWorkingSet()
	}

	func testStartProvidingItemWithOlderLocalVersion() async throws {
		try await simulateExistingLocalFileByDownloadingFile()

		simulateFileChangeInTheCloud()

		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		XCTAssertEqual(2, metadataManagerMock.updatedMetadata.count)
		XCTAssertEqual(ItemStatus.isUploaded, metadataManagerMock.updatedMetadata[0].statusCode)
		assertItemRemovedFromWorkingSet()
	}

	func testStartProvidingItemWithConflictingLocalVersion() async throws {
		let conflictingItemDirectory = try prepareConflictingLocalVersion()
		recordScratchFolderDuringImport(returning: conflictingItemDirectory)

		try await adapter.startProvidingItem(at: url)
		assertNewestVersionDownloaded(localURL: url, cloudPath: cloudPath, itemID: itemID)
		XCTAssertEqual(1, uploadTaskManagerMock.createNewTaskRecordForCallsCount)
		XCTAssertEqual([itemID], uploadTaskManagerMock.removeTaskRecordForReceivedInvocations.filter { $0 == itemID })

		let conflictingLocalCachedFileInfo = try XCTUnwrap(cachedFileManagerMock.cachedLocalFileInfo[3])
		XCTAssertEqual(3, conflictingLocalCachedFileInfo.correspondingItem)
		XCTAssert(conflictingLocalCachedFileInfo.localURL.path.hasPrefix(conflictingItemDirectory.path))
		XCTAssertEqual(localChangedFileContent, try String(contentsOf: conflictingLocalCachedFileInfo.localURL, encoding: .utf8))
		assertItemRemovedFromWorkingSet()
		XCTAssertEqual([NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)], localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierReceivedInvocations)
		try assertScratchFolderRemoved()
		await adapter.awaitWorkflows()
	}

	func testStartProvidingItemWithConflictingLocalVersionKeepsLocalVersionIfImportFails() async throws {
		_ = try prepareConflictingLocalVersion()
		recordScratchFolderDuringImport(returning: nil)

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url))
		assertLocalFileKept(at: url, content: Data(localChangedFileContent.utf8))
		XCTAssertNil(cachedFileManagerMock.cachedLocalFileInfo[3])
		XCTAssertFalse(uploadTaskManagerMock.removeTaskRecordForReceivedInvocations.contains(itemID))
		try assertScratchFolderRemoved()
	}

	func testStartProvidingItemWithConflictingLocalVersionAndFailedDownload() async throws {
		let conflictingItemDirectory = try prepareConflictingLocalVersion()
		recordScratchFolderDuringImport(returning: conflictingItemDirectory)
		downloadTaskManagerMock.stubCloudPath = CloudPath("/Missing File")

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url)) { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, error as NSError)
		}
		let conflictingLocalCachedFileInfo = try XCTUnwrap(cachedFileManagerMock.cachedLocalFileInfo[3])
		XCTAssertEqual(localChangedFileContent, try String(contentsOf: conflictingLocalCachedFileInfo.localURL, encoding: .utf8))
		XCTAssertEqual([itemID], uploadTaskManagerMock.removeTaskRecordForReceivedInvocations.filter { $0 == itemID })
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		try assertScratchFolderRemoved()
		await adapter.awaitWorkflows()
	}

	func testStartProvidingItemWithConflictingLocalVersionAndFailedBookkeepingAfterDownload() async throws {
		let conflictingItemDirectory = try prepareConflictingLocalVersion()
		recordScratchFolderDuringImport(returning: conflictingItemDirectory)
		// The original's upload task record is removed after the import and before the download, so arming the error there fails the download's bookkeeping but not the import's.
		let cachedFileManagerMock = try XCTUnwrap(cachedFileManagerMock)
		let originalItemID = itemID
		uploadTaskManagerMock.removeTaskRecordForClosure = { id in
			if id == originalItemID {
				cachedFileManagerMock.cacheLocalFileInfoThrowableError = MockError.notMocked
			}
		}

		await XCTAssertThrowsAsyncError(try await adapter.startProvidingItem(at: url))
		let conflictingLocalCachedFileInfo = try XCTUnwrap(cachedFileManagerMock.cachedLocalFileInfo[3])
		XCTAssertEqual(localChangedFileContent, try String(contentsOf: conflictingLocalCachedFileInfo.localURL, encoding: .utf8))
		assertLocalFileKept(at: url, content: Data("Updated File 1 content".utf8))
		try assertScratchFolderRemoved()
		await adapter.awaitWorkflows()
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
		XCTAssertEqual(2, metadataManagerMock.updatedMetadata.count)
		XCTAssertEqual(ItemStatus.isUploaded, metadataManagerMock.updatedMetadata[0].statusCode)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.removeItemFromWorkingSetWithCalled)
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

	func assertMetadataUpdated() {
		XCTAssertEqual(1, metadataManagerMock.updatedMetadata.count)
		XCTAssertEqual(ItemStatus.isUploaded, metadataManagerMock.updatedMetadata[0].statusCode)
	}

	private func assertItemRemovedFromWorkingSet() {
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

	/// - Returns: The local folder of the conflict copy.
	private func prepareConflictingLocalVersion() throws -> URL {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		// Create local folder for conflicting item
		let conflictingItemDirectory = tmpDirectory.appendingPathComponent("3")
		try FileManager.default.createDirectory(at: conflictingItemDirectory, withIntermediateDirectories: false)

		try localChangedFileContent.write(to: url, atomically: true, encoding: .utf8)

		// Simulate a failed upload
		let localCachedFileInfo = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: itemID, localLastModifiedDate: Date(timeIntervalSince1970: 0), localURL: url)
		cachedFileManagerMock.cachedLocalFileInfo[itemID] = localCachedFileInfo
		let uploadTaskRecord = UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: Date(), uploadErrorCode: NSFileProviderError(.serverUnreachable).errorCode, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
		let failedUploadItemID = itemID
		uploadTaskManagerMock.getTaskRecordForClosure = {
			guard failedUploadItemID == $0 else {
				return nil
			}
			return uploadTaskRecord
		}

		simulateFileChangeInTheCloud()
		return conflictingItemDirectory
	}

	/// The import asks for the conflict copy's local folder while the copy of the local file is in its scratch folder.
	private func recordScratchFolderDuringImport(returning conflictingItemDirectory: URL?) {
		scratchFolderNamesBeforeStart = scratchFolderNames()
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { [unowned self] _ in
			let newScratchFolderNames = scratchFolderNames().subtracting(scratchFolderNamesBeforeStart)
			XCTAssertEqual(1, newScratchFolderNames.count)
			if let newScratchFolderName = newScratchFolderNames.first {
				let scratchFolder = AppTemporaryDirectory.url().appendingPathComponent(newScratchFolderName, isDirectory: true)
				scratchFolderDuringImport = scratchFolder
				let copiedFiles = (try? FileManager.default.contentsOfDirectory(at: scratchFolder, includingPropertiesForKeys: nil)) ?? []
				XCTAssertEqual(1, copiedFiles.count)
				XCTAssertEqual(localChangedFileContent, copiedFiles.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
			}
			return conflictingItemDirectory
		}
	}

	private func assertScratchFolderRemoved() throws {
		let scratchFolder = try XCTUnwrap(scratchFolderDuringImport)
		XCTAssertFalse(FileManager.default.fileExists(atPath: scratchFolder.path))
		XCTAssertEqual(scratchFolderNamesBeforeStart, scratchFolderNames())
	}

	private func scratchFolderNames() -> Set<String> {
		return Set((try? FileManager.default.contentsOfDirectory(atPath: AppTemporaryDirectory.url().path)) ?? [])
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
			XCTAssertEqual(NSFileProviderError(.notAuthenticated) as NSError, error as NSError)
		}
	}

	// MARK: - Helpers

	class WorkFlowSchedulerStartProvidingItemMock: WorkflowScheduler {
		override func schedule<T>(_ workflow: Workflow<T>) async throws -> T {
			// Ignore UploadTasks to test the conflicting local version DB entries
			if workflow.task is UploadTask {
				throw MockError.notMocked
			}
			return try await super.schedule(workflow)
		}
	}
}
