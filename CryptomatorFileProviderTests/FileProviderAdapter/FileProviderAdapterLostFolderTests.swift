//
//  FileProviderAdapterLostFolderTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

/// Runs on a real database, because the doubles don't keep what exists on this device alone.
class FileProviderAdapterLostFolderTests: FileProviderAdapterTestCase {
	private var database: DatabaseQueue!
	private var itemMetadataManager: ItemMetadataDBManager!
	private var cachedFileManager: CachedFileDBManager!
	private var uploadTaskManager: UploadTaskDBManager!
	private var deletionTaskManager: DeletionTaskDBManager!
	private var reparentTaskManager: ReparentTaskDBManager!
	private var provider: CloudProviderErrorMock!
	private let requests = OSAllocatedUnfairLock(initialState: [String]())
	private let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue

	override func setUp() async throws {
		try await super.setUp()
		let tmpDirectory = tmpDirectory!
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier)
		itemMetadataManager = ItemMetadataDBManager(database: database)
		cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirectory))
		uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
		deletionTaskManager = DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirectory))
		reparentTaskManager = try ReparentTaskDBManager(database: database)
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { identifier in
			identifier.databaseValue.map { tmpDirectory.appendingPathComponent(String($0), isDirectory: true) }
		}
		provider = CloudProviderErrorMock()
		setUpProvider(holding: [:])
	}

	/// - Parameter releases: The requests that wait for a signal, by path or by request and path.
	private func setUpProvider(holding releases: [String: OneShotSignal<Void>], started: XCTestExpectation? = nil) {
		let requests = requests
		let receive: @Sendable (String, CloudPath) async throws -> Void = { request, cloudPath in
			requests.withLock { $0.append("\(request) \(cloudPath.path)") }
			if let release = releases[cloudPath.path] ?? releases["\(request) \(cloudPath.path)"] {
				started?.fulfill()
				try await release.value
			}
		}
		provider.fetchItemMetadataResponse = { cloudPath in
			try await receive("fetch", cloudPath)
			throw CloudProviderError.itemNotFound
		}
		provider.uploadFileResponse = { localURL, cloudPath, _ in
			let size = try Data(contentsOf: localURL).count
			try await receive("upload", cloudPath)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: size)
		}
		provider.downloadFileResponse = { cloudPath, _ in
			try await receive("download", cloudPath)
			throw CloudProviderError.itemNotFound
		}
		provider.createFolderResponse = { try await receive("createFolder", $0) }
		provider.moveFileResponse = { source, _ in try await receive("moveFile", source) }
		provider.deleteFileResponse = { try await receive("deleteFile", $0) }
		provider.deleteFolderResponse = { try await receive("deleteFolder", $0) }
		provider.moveFolderResponse = { source, _ in try await receive("moveFolder", source) }
		provider.fetchItemListResponse = { _, _ in CloudItemList(items: []) }
	}

	func testWaitingWorkSendsNothingOnceItsFolderIsLost() async throws {
		for renamesParent in [false, true] {
			let outerID = try cacheItem(named: "Outer \(renamesParent)", type: .folder, parentID: rootID)
			let folderID = try cacheItem(named: "Folder", type: .folder, parentID: outerID)
			let fileID = try cacheEditedFile(parentID: folderID)
			let blockerID = try cacheEditedFile(named: "Blocker \(renamesParent)", parentID: rootID, isPlaceholderItem: true)
			let release = OneShotSignal<Void>()
			let started = XCTestExpectation(description: "All permits taken")
			started.expectedFulfillmentCount = 3
			setUpProvider(holding: ["/Blocker \(renamesParent)": release, "/First \(renamesParent)": release, "/Second \(renamesParent)": release], started: started)
			let adapter = try createDatabaseAdapter()
			try upload(blockerID, with: adapter)
			_ = try await adapter.createDirectory(withName: "First \(renamesParent)", inParentItemIdentifier: .rootContainer)
			_ = try await adapter.createDirectory(withName: "Second \(renamesParent)", inParentItemIdentifier: .rootContainer)
			await fulfillment(of: [started], timeout: 120.0)

			try upload(fileID, with: adapter)
			_ = try await adapter.createDirectory(withName: "New", inParentItemIdentifier: identifier(folderID))
			if renamesParent {
				_ = try await adapter.renameItem(withIdentifier: identifier(outerID), toName: "Renamed")
			}
			try cleanUpEmptyFolder(withID: outerID)
			release.fulfill(())
			await adapter.awaitWorkflows()

			XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: folderID)?.isGoneFromTheCloud)
			XCTAssertEqual([], requests.withLock { $0 }.filter { $0.contains("/Folder") }, "Renames the parent: \(renamesParent)")
			XCTAssertEqual(true, try uploadTaskManager.getTaskRecord(for: fileID)?.failed(with: .noSuchItem))
			XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
		}
	}

	func testWaitingMoveIntoAFolderThatIsLostLeavesTheItemWhereItIs() async throws {
		for movesFolder in [false, true] {
			let sourceID = try cacheItem(named: "Source \(movesFolder)", type: .folder, parentID: rootID)
			let subfolderID = try cacheItem(named: "Subfolder", type: .folder, parentID: sourceID)
			let outerID = try cacheItem(named: "Outer \(movesFolder)", type: .folder, parentID: rootID)
			let targetID = try cacheItem(named: "Target", type: .folder, parentID: outerID)
			let fileID = try cacheEditedFile(parentID: movesFolder ? subfolderID : sourceID, isPlaceholderItem: true)
			let movedID = movesFolder ? subfolderID : fileID
			let release = OneShotSignal<Void>()
			let started = XCTestExpectation(description: "Upload started")
			try setUpProvider(holding: [itemMetadataManager.getCloudPath(for: fileID).path: release], started: started)
			let adapter = try createDatabaseAdapter()
			try upload(fileID, with: adapter)
			await fulfillment(of: [started], timeout: 120.0)

			_ = try await adapter.reparentItem(withIdentifier: identifier(movedID), toParentItemWithIdentifier: identifier(targetID))
			try cleanUpEmptyFolder(withID: outerID)
			XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: targetID)?.isGoneFromTheCloud)
			release.fulfill(())
			await adapter.awaitWorkflows()

			XCTAssertEqual([], requests.withLock { $0 }.filter { $0.hasPrefix("move") })
			let movedItem = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: movedID))
			XCTAssertEqual(sourceID, movedItem.parentID)
			XCTAssertFalse(movedItem.isGoneFromTheCloud)
			XCTAssertEqual(.isUploaded, try itemMetadataManager.getCachedMetadata(for: fileID)?.statusCode, "The upload went to a folder that still exists")
			XCTAssertNil(try uploadTaskManager.getTaskRecord(for: fileID))
		}
	}

	/// The clean-up removes the folder instead of marking it, because the file has nothing unsent.
	func testWaitingMoveIntoAFolderThatIsRemovedLeavesTheFileWhereItIs() async throws {
		let sourceID = try cacheItem(named: "Source", type: .folder, parentID: rootID)
		let outerID = try cacheItem(named: "Outer", type: .folder, parentID: rootID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: outerID)
		let fileID = try cacheItem(named: "File", type: .file, parentID: sourceID)
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Rename started")
		setUpProvider(holding: ["/Source/File": release], started: started)
		let adapter = try createDatabaseAdapter()
		_ = try await adapter.renameItem(withIdentifier: identifier(fileID), toName: "Renamed")
		await fulfillment(of: [started], timeout: 120.0)

		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(targetID))
		try cleanUpEmptyFolder(withID: outerID)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: targetID))
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFile /Source/File"], requests.withLock { $0 })
		XCTAssert(fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations.contains([identifier(sourceID), identifier(targetID)]), "Shows the file at its place again")
	}

	func testEditWhoseUploadRanWhenItsFolderGotLostStaysUntilRetry() async throws {
		for (isPlaceholderItem, findsItsContents) in [(true, false), (false, true), (true, true)] {
			let folderName = "Folder \(isPlaceholderItem) \(findsItsContents)"
			let folderID = try cacheItem(named: folderName, type: .folder, parentID: rootID)
			let fileID = try cacheEditedFile(parentID: folderID, isPlaceholderItem: isPlaceholderItem)
			if isPlaceholderItem, findsItsContents {
				try await storeContentHashOfAnEarlierAttempt(forItemWithID: fileID)
			}
			let release = OneShotSignal<Void>()
			let started = XCTestExpectation(description: "Transfer started")
			setUpProvider(holding: [:])
			let requests = requests
			let metadata = CloudItemMetadata(name: "File", cloudPath: CloudPath("/\(folderName)/File"), itemType: .file, lastModifiedDate: Date(timeIntervalSince1970: 10), size: 4)
			provider.fetchItemMetadataResponse = { _ in metadata }
			let receive: @Sendable (String) async throws -> Void = { request in
				requests.withLock { $0.append(request) }
				started.fulfill()
				try await release.value
			}
			provider.uploadFileResponse = { _, _, _ in
				try await receive("upload")
				return metadata
			}
			provider.downloadFileResponse = { _, localURL in
				try await receive("download")
				try Data("Edit".utf8).write(to: localURL)
				return metadata
			}
			let adapter = try createDatabaseAdapter()
			try upload(fileID, with: adapter)
			await fulfillment(of: [started], timeout: 120.0)

			try cleanUpEmptyFolder(withID: rootID)
			release.fulfill(())
			await adapter.awaitWorkflows()
			try cleanUpEmptyFolder(withID: rootID)

			XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: folderID)?.isGoneFromTheCloud)
			XCTAssertEqual(true, try uploadTaskManager.getTaskRecord(for: fileID)?.failed(with: .noSuchItem))
			XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
			XCTAssertEqual(isPlaceholderItem, try itemMetadataManager.getCachedMetadata(for: fileID)?.isPlaceholderItem, "A deletion could take another item's file")
			XCTAssertNil(try uploadTaskManager.getTaskRecord(for: fileID)?.baseCloudDate, "Retry could replace another version without a copy")

			try listFolderAgain(named: folderName)
			adapter.retryUpload(for: identifier(fileID))
			await adapter.awaitWorkflows()
			await adapter.awaitWorkflows()

			XCTAssertEqual([findsItsContents ? "download" : "upload", "download"], requests.withLock { $0 }, "Recognizes the file that it sent")
			XCTAssertNil(try uploadTaskManager.getTaskRecord(for: fileID))
			let file = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID))
			XCTAssertEqual(.isUploaded, file.statusCode)
			XCTAssertFalse(file.isPlaceholderItem)
			requests.withLock { $0.removeAll() }
		}
	}

	func testFileDeletedInALostFolderStaysInTheCloudWhenTheFolderIsBackBeforeTheDeletionRuns() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheEditedFile(parentID: folderID)
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Upload started")
		setUpProvider(holding: ["upload /Folder/File": release], started: started)
		let adapter = try createDatabaseAdapter()
		try upload(fileID, with: adapter)
		await fulfillment(of: [started], timeout: 120.0)
		try cleanUpEmptyFolder(withID: rootID)
		XCTAssert(try itemMetadataManager.isLost(itemWithID: fileID))

		let deleteAccepted = XCTestExpectation(description: "Delete accepted")
		adapter.deleteItem(withIdentifier: identifier(fileID)) { error in
			XCTAssertNil(error)
			deleteAccepted.fulfill()
		}
		XCTAssertNil(try deletionTaskManager.getTaskRecord(for: fileID), "The deletion still waits for the main actor")
		try listFolderAgain(named: "Folder")
		XCTAssertFalse(try itemMetadataManager.isLost(itemWithID: fileID))
		await fulfillment(of: [deleteAccepted], timeout: 120.0)
		XCTAssertNotNil(try deletionTaskManager.getTaskRecord(for: fileID), "The deletion still waits for the upload")
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["fetch /Folder/File", "upload /Folder/File"], requests.withLock { $0 })
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: fileID))
		XCTAssertEqual([identifier(folderID)], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations.last, "Shows the file of the cloud")
	}

	func testMoveOutOfALostFolderIsSent() async throws {
		for keepsFolder in [false, true] {
			let sourceID = try cacheItem(named: "Source \(keepsFolder)", type: .folder, parentID: rootID)
			let targetID = try cacheItem(named: "Target \(keepsFolder)", type: .folder, parentID: rootID)
			let fileID = try cacheEditedFile(parentID: sourceID, isPlaceholderItem: true)
			if keepsFolder {
				_ = try uploadTaskManager.recordFailure(forItemWithID: cacheEditedFile(named: "Other", parentID: sourceID), savedFileURL: nil, error: NSFileProviderError(.serverUnreachable) as NSError)
			}
			let adapter = try await startMove(of: fileID, to: targetID) {
				let removal = try self.cachedFileManager.removeVanishedItem(withID: sourceID)
				XCTAssertEqual(!keepsFolder, removal.removedIDs.contains(sourceID))
			}
			await adapter.awaitWorkflows()

			XCTAssertEqual(["moveFile /Source \(keepsFolder)/File"], requests.withLock { $0 }.filter { $0.hasPrefix("move") })
			XCTAssertEqual(targetID, try itemMetadataManager.getCachedMetadata(for: fileID)?.parentID)
			requests.withLock { $0.removeAll() }
		}
	}

	func testEarlierMoveIsSentWhenOnlyTheTargetOfTheLaterOneIsLost() async throws {
		let sourceID = try cacheItem(named: "Source", type: .folder, parentID: rootID)
		let firstTargetID = try cacheItem(named: "First", type: .folder, parentID: rootID)
		let outerID = try cacheItem(named: "Outer", type: .folder, parentID: rootID)
		let secondTargetID = try cacheItem(named: "Second", type: .folder, parentID: outerID)
		let fileID = try cacheEditedFile(parentID: sourceID, isPlaceholderItem: true)

		let adapter = try await startMove(of: fileID, to: firstTargetID, secondTargetID) {
			try self.cleanUpEmptyFolder(withID: outerID)
		}
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFile /Source/File"], requests.withLock { $0 }.filter { $0.hasPrefix("move") })
		XCTAssertEqual(firstTargetID, try itemMetadataManager.getCachedMetadata(for: fileID)?.parentID)
	}

	func testRefusedMoveWhoseSourceIsGoneAsWellKeepsTheEditAtTheTarget() async throws {
		let outerID = try cacheItem(named: "Outer", type: .folder, parentID: rootID)
		let sourceID = try cacheItem(named: "Source", type: .folder, parentID: outerID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: outerID)
		let fileID = try cacheEditedFile(parentID: sourceID, isPlaceholderItem: true)

		let adapter = try await startMove(of: fileID, to: targetID) {
			_ = try self.cachedFileManager.removeVanishedItem(withID: outerID)
		}
		await adapter.awaitWorkflows()

		XCTAssertEqual(["upload /Outer/Source/File"], requests.withLock { $0 })
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: sourceID))
		XCTAssertEqual(targetID, try itemMetadataManager.getCachedMetadata(for: fileID)?.parentID)
		XCTAssertEqual(true, try uploadTaskManager.getTaskRecord(for: fileID)?.failed(with: .noSuchItem))
		XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
		XCTAssertEqual([], try reparentTaskManager.getTaskRecordsForItemsWhichAreSoon(in: targetID))
		XCTAssert(fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations.contains([identifier(sourceID), identifier(targetID)]))
	}

	func testRefusedMoveCancelsTheDeletionOfTheFolderThatTheItemLeft() async throws {
		for keepsFile in [true, false] {
			let sourceID = try cacheItem(named: "Source \(keepsFile)", type: .folder, parentID: rootID)
			let outerID = try cacheItem(named: "Outer \(keepsFile)", type: .folder, parentID: rootID)
			let targetID = try cacheItem(named: "Target", type: .folder, parentID: outerID)
			let fileID = try cacheEditedFile(parentID: sourceID, isPlaceholderItem: true)

			let adapter = try await startMove(of: fileID, to: targetID, deleting: sourceID) {
				if !keepsFile {
					// Without an edit, the file goes together with the target.
					try self.uploadTaskManager.removeTaskRecord(for: fileID)
					_ = try self.database.write { try LocalCachedFileInfo.deleteOne($0, key: fileID) }
					try self.itemMetadataManager.removeItemMetadata(with: targetID)
				}
				try self.cleanUpEmptyFolder(withID: outerID)
			}
			await adapter.awaitWorkflows()

			XCTAssertEqual(["upload /Source \(keepsFile)/File"], requests.withLock { $0 }, "Would delete the file as well")
			XCTAssertNotNil(try itemMetadataManager.getVisibleCachedMetadata(for: sourceID))
			if keepsFile {
				XCTAssertEqual(sourceID, try itemMetadataManager.getVisibleCachedMetadata(for: fileID)?.parentID)
				XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
			}
			requests.withLock { $0.removeAll() }
		}
	}

	/// Lets the move wait for the upload of the file until the change happened.
	private func startMove(of fileID: Int64, to targetIDs: Int64..., deleting deletedID: Int64? = nil, change: () throws -> Void) async throws -> FileProviderAdapter {
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Upload started")
		try setUpProvider(holding: ["upload \(itemMetadataManager.getCloudPath(for: fileID).path)": release], started: started)
		let adapter = try createDatabaseAdapter()
		try upload(fileID, with: adapter)
		await fulfillment(of: [started], timeout: 120.0)
		for targetID in targetIDs {
			_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(targetID))
		}
		if let deletedID = deletedID {
			try await adapter.deleteItem(withIdentifier: identifier(deletedID))
		}
		try change()
		release.fulfill(())
		return adapter
	}

	func testFilesIsToldToListAFolderAgainThatIsLostOrBack() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheEditedFile(parentID: folderID)
		_ = try uploadTaskManager.recordFailure(forItemWithID: fileID, savedFileURL: nil, error: NSFileProviderError(.serverUnreachable) as NSError)
		let adapter = try createDatabaseAdapter()

		_ = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)
		XCTAssertEqual([[identifier(folderID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)

		provider.fetchItemListResponse = { _, _ in
			CloudItemList(items: [CloudItemMetadata(name: "Folder", cloudPath: CloudPath("/Folder"), itemType: .folder, lastModifiedDate: nil, size: nil)])
		}
		_ = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)
		XCTAssertEqual([[identifier(folderID)], [identifier(folderID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testRetrySendsTheEditOnceTheFolderIsBack() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheEditedFile(parentID: folderID)
		_ = try uploadTaskManager.recordFailure(forItemWithID: fileID, savedFileURL: nil, error: NSFileProviderError(.serverUnreachable) as NSError)
		try cleanUpEmptyFolder(withID: rootID)
		let adapter = try createDatabaseAdapter()

		adapter.retryUpload(for: identifier(fileID))
		await adapter.awaitWorkflows()
		await adapter.awaitWorkflows()
		XCTAssertEqual([], requests.withLock { $0 })
		XCTAssertEqual(true, try uploadTaskManager.getTaskRecord(for: fileID)?.failed(with: .noSuchItem))

		try listFolderAgain(named: "Folder")
		adapter.retryUpload(for: identifier(fileID))
		await adapter.awaitWorkflows()
		await adapter.awaitWorkflows()
		XCTAssertEqual(["fetch /Folder/File", "upload /Folder/File"], requests.withLock { $0 })
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: fileID))
	}

	func testFileWithoutItsCopyIsNotDownloadedFromALostFolder() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheEditedFile(parentID: folderID)
		_ = try uploadTaskManager.recordFailure(forItemWithID: fileID, savedFileURL: nil, error: NSFileProviderError(.serverUnreachable) as NSError)
		try cleanUpEmptyFolder(withID: rootID)
		let url = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: fileID)).localURL
		try FileManager.default.removeItem(at: url)

		await XCTAssertThrowsAsyncError(try await createDatabaseAdapter().startProvidingItem(at: url)) { error in
			XCTAssertEqual(.noSuchItem, (error as? NSFileProviderError)?.code)
		}

		XCTAssertEqual([], requests.withLock { $0 })
		XCTAssertNotNil(try uploadTaskManager.getTaskRecord(for: fileID))
	}

	func testLostFolderRefusesChanges() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let subfolderID = try cacheItem(named: "Subfolder", type: .folder, parentID: folderID)
		let fileID = try cacheEditedFile(parentID: subfolderID)
		let otherFolderID = try cacheItem(named: "Other", type: .folder, parentID: rootID)
		_ = try cachedFileManager.removeVanishedItem(withID: folderID)
		let importedURL = tmpDirectory.appendingPathComponent("Imported")
		try Data("Imported".utf8).write(to: importedURL)
		let rows = try fetchRows()
		let adapter = try createDatabaseAdapter()
		let otherIdentifier = identifier(otherFolderID)

		for lostFolderIdentifier in [identifier(folderID), identifier(subfolderID)] {
			await XCTAssertThrowsAsyncError(try await adapter.importDocument(at: importedURL, toParentItemIdentifier: lostFolderIdentifier))
			await XCTAssertThrowsAsyncError(try await adapter.createDirectory(withName: "New", inParentItemIdentifier: lostFolderIdentifier))
			await XCTAssertThrowsAsyncError(try await adapter.reparentItem(withIdentifier: otherIdentifier, toParentItemWithIdentifier: lostFolderIdentifier))
		}
		for lostItemIdentifier in [folderID, subfolderID, fileID].map(identifier) {
			await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: lostItemIdentifier, toName: "Renamed")) { error in
				XCTAssertEqual(.fileWriteNoPermission, (error as? CocoaError)?.code)
			}
			await XCTAssertThrowsAsyncError(try await adapter.reparentItem(withIdentifier: lostItemIdentifier, toParentItemWithIdentifier: otherIdentifier)) { error in
				XCTAssertEqual(.fileWriteNoPermission, (error as? CocoaError)?.code)
			}
		}
		await adapter.awaitWorkflows()

		XCTAssertEqual(rows, try fetchRows())
		XCTAssertEqual([], requests.withLock { $0 })
	}

	/// The creation of the package already runs when its folder is found lost.
	func testPackageWhoseFolderIsLostKeepsItsFilesAsFailed() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let packageURL = tmpDirectory.appendingPathComponent("Package", isDirectory: true)
		try FileManager.default.createDirectory(at: packageURL.appendingPathComponent("Contents"), withIntermediateDirectories: true)
		try Data("Outer".utf8).write(to: packageURL.appendingPathComponent("Outer"))
		try Data("Inner".utf8).write(to: packageURL.appendingPathComponent("Contents/Inner"))
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Creation started")
		setUpProvider(holding: ["/Folder/Package": release], started: started)
		let adapter = try createDatabaseAdapter()

		adapter.importPackage(at: packageURL, toParentItemIdentifier: identifier(folderID)) { _, error in
			XCTAssertNil(error)
		}
		await fulfillment(of: [started], timeout: 120.0)
		try cleanUpEmptyFolder(withID: rootID)
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["createFolder /Folder/Package"], requests.withLock { $0 })
		let importedFiles = try fetchRows().filter { $0.type == .file }
		XCTAssertEqual(["Inner", "Outer"], importedFiles.map(\.name).sorted())
		for file in importedFiles {
			let id = try XCTUnwrap(file.id)
			XCTAssertEqual(.uploadError, file.statusCode)
			XCTAssertNotNil(try uploadTaskManager.getTaskRecord(for: id)?.uploadErrorCode, file.name)
			XCTAssertEqual(file.name, try readLocalFile(ofItemWithID: id))
		}
	}

	private func createDatabaseAdapter() throws -> FileProviderAdapter {
		return try withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			try FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), downloadTaskManager: DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), scheduler: WorkflowScheduler(), maxParallelUploads: 1, maxParallelDownloads: 1, provider: provider, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, notificator: fileProviderItemUpdateDelegateMock, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil)
		}
	}

	/// The clean-up of a listing that found nothing in the folder.
	private func cleanUpEmptyFolder(withID id: Int64) throws {
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: itemEnumerationTaskManagerMock)
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: id)
		try taskExecutor.cleanUpNoLongerInTheCloudExistingItems(insideParentID: id)
	}

	/// The cloud holds the lost folder again.
	private func listFolderAgain(named name: String) throws {
		let listedFolder = ItemMetadata(name: name, type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		_ = try itemMetadataManager.cacheListedMetadata([listedFolder], caseMatching: .insert, mayReturnLostFolders: true)
	}

	private func identifier(_ id: Int64) -> NSFileProviderItemIdentifier {
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: id)
	}

	private func upload(_ id: Int64, with adapter: FileProviderAdapter) throws {
		try adapter.uploadFile(taskRecord: XCTUnwrap(uploadTaskManager.getTaskRecord(for: id)), itemIdentifier: identifier(id))
	}

	private func cacheItem(named name: String, type: CloudItemType, parentID: Int64, isPlaceholderItem: Bool = false) throws -> Int64 {
		let itemMetadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: isPlaceholderItem)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		return try XCTUnwrap(itemMetadata.id)
	}

	/// With a registered upload that nothing has scheduled yet.
	private func cacheEditedFile(named name: String = "File", parentID: Int64, isPlaceholderItem: Bool = false) throws -> Int64 {
		let id = try cacheItem(named: name, type: .file, parentID: parentID, isPlaceholderItem: isPlaceholderItem)
		let localURL = try XCTUnwrap(localURLProviderMock.urlForItem(withPersistentIdentifier: identifier(id), itemName: name))
		try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
		try Data("Edit".utf8).write(to: localURL)
		_ = try uploadTaskManager.registerUpload(forItemWithID: id, localURL: localURL, lastModifiedDate: nil)
		return id
	}

	private func storeContentHashOfAnEarlierAttempt(forItemWithID id: Int64) async throws {
		let contentHash = try await XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id)).localURL.contentHash()
		XCTAssert(try uploadTaskManager.storeSentContentHash(contentHash, replacing: nil, for: XCTUnwrap(uploadTaskManager.getTaskRecord(for: id))))
	}

	private func readLocalFile(ofItemWithID id: Int64) throws -> String {
		return try String(contentsOf: XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id)).localURL, encoding: .utf8)
	}

	private func fetchRows() throws -> [ItemMetadata] {
		return try database.read { try ItemMetadata.order(ItemMetadata.Columns.id).fetchAll($0) }
	}
}
