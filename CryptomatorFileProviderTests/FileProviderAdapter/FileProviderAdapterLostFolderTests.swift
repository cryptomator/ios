//
//  FileProviderAdapterLostFolderTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderAdapterLostFolderTests: FileProviderAdapterDatabaseTestCase {
	private var provider: CloudProviderErrorMock!
	private let requests = OSAllocatedUnfairLock(initialState: [String]())
	/// What Files got to know about each move of `submitMove(of:to:with:)`.
	private let waitingMoveResults = MoveResults()

	override func setUp() async throws {
		try await super.setUp()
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

		await submitMove(of: fileID, to: identifier(targetID), with: adapter)
		try cleanUpEmptyFolder(withID: outerID)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: targetID))
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFile /Source/File"], requests.withLock { $0 })
		XCTAssertEqual([MoveResults.describe(FileProviderAdapterError.parentFolderNotFound)], waitingMoveResults.all)
		XCTAssertEqual(ItemPlace(parentID: sourceID, name: "Renamed"), try itemMetadataManager.getCachedMetadata(for: fileID)?.place)
	}

	func testFileThatAWaitingMoveTakesOutOfADeletedFolderKeepsItsEdit() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheFileWithAFailedEdit(parentID: rootID)
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Move started")
		setUpProvider(holding: ["moveFile /File": release], started: started)
		let adapter = try createDatabaseAdapter()
		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(folderID))
		await fulfillment(of: [started], timeout: 120.0)

		await submitMove(of: fileID, to: .rootContainer, with: adapter)
		try await adapter.deleteItem(withIdentifier: identifier(folderID))
		XCTAssertNil(try itemMetadataManager.getVisibleCachedMetadata(for: fileID), "The deletion hides the file")
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFile /File", "moveFile /Folder/File", "deleteFolder /Folder"], requests.withLock { $0 })
		XCTAssertEqual(["File"], waitingMoveResults.all)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: folderID))
		XCTAssertEqual(ItemPlace(parentID: rootID, name: "File"), try itemMetadataManager.getCachedMetadata(for: fileID)?.place)
		XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
		XCTAssertNotNil(try uploadTaskManager.getTaskRecord(for: fileID))
		let lastSignal = try XCTUnwrap(fileProviderItemUpdateDelegateMock.signalUpdateForAlsoNotifyingReceivedInvocations.last)
		XCTAssertEqual(identifier(fileID), lastSignal.item.itemIdentifier, "Files dropped the file together with the folder")
		XCTAssertEqual(.rootContainer, lastSignal.item.parentItemIdentifier)
	}

	func testFileWhoseFirstMoveIsRefusedIsStillMovedOutOfTheDeletedFolders() async throws {
		let sourceID = try cacheItem(named: "Source", type: .folder, parentID: rootID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: rootID)
		let fileID = try cacheFileWithAFailedEdit(parentID: sourceID)
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Move started")
		let requests = requests
		provider.moveFileResponse = { source, target in
			let isFirst = requests.withLock { requests in
				requests.append("moveFile \(source.path) \(target.path)")
				return requests.count == 1
			}
			if isFirst {
				started.fulfill()
				try await release.value
				throw CloudProviderError.invalidPath
			}
		}
		let adapter = try createDatabaseAdapter()
		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(targetID))
		await fulfillment(of: [started], timeout: 120.0)

		try await adapter.deleteItem(withIdentifier: identifier(sourceID))
		await submitMove(of: fileID, to: .rootContainer, with: adapter)
		try await adapter.deleteItem(withIdentifier: identifier(targetID))
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFile /Source/File /Target/File", "moveFile /Source/File /File", "deleteFolder /Target"], getMovesAndDeletions())
		XCTAssertNotNil(try itemMetadataManager.getVisibleCachedMetadata(for: sourceID))
		XCTAssertEqual(rootID, try itemMetadataManager.getVisibleCachedMetadata(for: fileID)?.parentID)
		XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
	}

	func testWaitingMoveThatIsRefusedKeepsTheDeletedFolderThatHoldsItsFile() async throws {
		for isTargetInFolder in [false, true] {
			try setUpDatabase()
			requests.withLock { $0.removeAll() }
			let waitingMoveResults = MoveResults()
			let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
			let targetID = try cacheItem(named: "Target", type: .folder, parentID: isTargetInFolder ? folderID : rootID)
			let fileID = try cacheFileWithAFailedEdit(parentID: rootID)
			let release = OneShotSignal<Void>()
			let started = XCTestExpectation(description: "Move started")
			setUpProvider(holding: ["moveFile /File": release], started: started)
			let adapter = try createDatabaseAdapter()
			_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(folderID))
			await fulfillment(of: [started], timeout: 120.0)

			adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(targetID), newName: nil, completionHandler: waitingMoveResults.handler)
			await drainMainQueue()
			try await adapter.deleteItem(withIdentifier: identifier(folderID))
			_ = try cacheItem(named: "File", type: .file, parentID: targetID)
			release.fulfill(())
			await adapter.awaitWorkflows()

			XCTAssertEqual(["moveFile /File"], getMovesAndDeletions(), "Would delete the file as well")
			XCTAssertEqual([MoveResults.describe(isTargetInFolder ? FileProviderAdapterError.parentFolderNotFound : NSFileProviderError(.filenameCollision))], waitingMoveResults.all)
			XCTAssertNotNil(try itemMetadataManager.getVisibleCachedMetadata(for: folderID))
			XCTAssertEqual(folderID, try itemMetadataManager.getVisibleCachedMetadata(for: fileID)?.parentID)
			XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
		}
	}

	func testWaitingRenameThatIsRefusedLeavesTheDeletionOfItsFolder() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheItem(named: "File", type: .file, parentID: folderID)
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Rename started")
		setUpProvider(holding: ["moveFile /Folder/File": release], started: started)
		let adapter = try createDatabaseAdapter()
		_ = try await adapter.renameItem(withIdentifier: identifier(fileID), toName: "First")
		await fulfillment(of: [started], timeout: 120.0)

		adapter.renameItem(withIdentifier: identifier(fileID), toName: "Second", completionHandler: waitingMoveResults.handler)
		await drainMainQueue()
		try await adapter.deleteItem(withIdentifier: identifier(folderID))
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFile /Folder/File", "deleteFolder /Folder"], getMovesAndDeletions())
		XCTAssertEqual([MoveResults.describe(FileProviderAdapterError.parentFolderNotFound)], waitingMoveResults.all)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: folderID))
	}

	/// The last move was requested before the file came into the folder, so the deletion of the folder doesn't wait for it.
	func testDeletionOfAFolderIsRefusedWhileAnEarlierMoveOutOfItStillWaits() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: rootID)
		let fileID = try cacheFileWithAFailedEdit(parentID: rootID)
		let releaseFile = OneShotSignal<Void>()
		let releaseTarget = OneShotSignal<Void>()
		setUpProvider(holding: ["moveFile /File": releaseFile, "moveFolder /Target": releaseTarget])
		let adapter = try createDatabaseAdapter()
		_ = try await adapter.renameItem(withIdentifier: identifier(targetID), toName: "Renamed Target")
		_ = try await adapter.renameItem(withIdentifier: identifier(fileID), toName: "Renamed")
		await submitMove(of: fileID, to: identifier(folderID), with: adapter)
		await submitMove(of: fileID, to: identifier(targetID), with: adapter)

		releaseFile.fulfill(())
		try await waitUntil {
			try itemMetadataManager.getCachedMetadata(for: fileID)?.parentID == folderID && reparentTaskManager.getTaskRecord(for: fileID) == nil
		}
		try await adapter.deleteItem(withIdentifier: identifier(folderID))
		try await waitUntil { try deletionTaskManager.getTaskRecord(for: folderID) == nil }
		releaseTarget.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFile /File", "moveFile /Renamed", "moveFile /Folder/Renamed"], getMovesAndDeletions().filter { $0 != "moveFolder /Target" })
		XCTAssertNotNil(try itemMetadataManager.getVisibleCachedMetadata(for: folderID))
		XCTAssertEqual(targetID, try itemMetadataManager.getVisibleCachedMetadata(for: fileID)?.parentID)
		XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
	}

	/// The rows still show the target in the deleted folder, because its second move waits.
	func testFileGoesBackIntoADeletedFolderThatItsTargetIsAboutToLeave() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: folderID)
		let fileID = try cacheFileWithAFailedEdit(parentID: folderID)
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Rename started")
		setUpProvider(holding: ["moveFolder /Folder/Target": release], started: started)
		let requests = requests
		provider.moveFileResponse = { source, _ in
			requests.withLock { $0.append("moveFile \(source.path)") }
			throw CloudProviderError.invalidPath
		}
		let adapter = try createDatabaseAdapter()
		_ = try await adapter.renameItem(withIdentifier: identifier(targetID), toName: "Renamed")
		await fulfillment(of: [started], timeout: 120.0)

		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(targetID))
		await submitMove(of: targetID, to: .rootContainer, with: adapter)
		try await adapter.deleteItem(withIdentifier: identifier(folderID))
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFolder /Folder/Target", "moveFile /Folder/File", "moveFolder /Folder/Renamed"], getMovesAndDeletions(), "Would delete the file as well")
		XCTAssertNotNil(try itemMetadataManager.getVisibleCachedMetadata(for: folderID))
		XCTAssertEqual(folderID, try itemMetadataManager.getVisibleCachedMetadata(for: fileID)?.parentID)
		XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
	}

	func testWaitingMoveOfADeletedFileLeavesTheDeletionOfItsFolder() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: rootID)
		let fileID = try cacheItem(named: "File", type: .file, parentID: rootID)
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Move started")
		setUpProvider(holding: ["moveFile /File": release], started: started)
		let adapter = try createDatabaseAdapter()
		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(folderID))
		await fulfillment(of: [started], timeout: 120.0)

		await submitMove(of: fileID, to: identifier(targetID), with: adapter)
		try await adapter.deleteItem(withIdentifier: identifier(fileID))
		try await adapter.deleteItem(withIdentifier: identifier(folderID))
		release.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual([MoveResults.describe(NSFileProviderError(.noSuchItem))], waitingMoveResults.all)
		XCTAssertEqual("deleteFolder /Folder", getMovesAndDeletions().last)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: folderID))
	}

	// MARK: - Deletion That Waits for Its Admission

	/// Nothing has recorded the deletion yet when the move fails.
	func testFolderDeletionIsRefusedOnceAFailedMoveBroughtItsFileBack() async throws {
		for (error, isDeletedFirst) in [(CloudProviderError.invalidPath, false), (.invalidPath, true), (nil, false), (nil, true)] {
			try setUpDatabase()
			requests.withLock { $0.removeAll() }
			let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
			let targetID = try cacheItem(named: "Target", type: .folder, parentID: rootID)
			let fileID = try cacheFileWithAFailedEdit(parentID: folderID)
			let release = OneShotSignal<Void>()
			setUpProvider(holding: ["moveFile /Folder/File": release])
			let (adapter, heldCleanup) = try await createAdapterWithHeldAdmissions()
			let results = MoveResults()

			if isDeletedFirst {
				await submitDeletion(of: folderID, with: adapter, results)
			}
			_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(targetID))
			if !isDeletedFirst {
				await submitDeletion(of: folderID, with: adapter, results)
			}
			if let error = error {
				release.reject(error)
			} else {
				release.fulfill(())
			}
			try await waitUntil { try reparentTaskManager.getTaskRecord(for: fileID) == nil }
			XCTAssertEqual([], results.all)
			heldCleanup.release()
			await adapter.awaitWorkflows()

			XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
			if error == nil {
				assertDeleted(folderID, after: ["moveFile /Folder/File"], results)
			} else {
				try await assertKept(folderID, holding: fileID, after: ["moveFile /Folder/File"], results, with: adapter)
			}
		}
	}

	/// The rows show the file in the subfolder, so it seemed to leave together with that one.
	func testFolderDeletionIsRefusedOnceAFileThatWasToLeaveWithASubfolderIsBack() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let subfolderID = try cacheItem(named: "Subfolder", type: .folder, parentID: folderID)
		let fileID = try cacheFileWithAFailedEdit(parentID: folderID)
		let release = OneShotSignal<Void>()
		setUpProvider(holding: ["moveFile /Folder/File": release])
		let (adapter, heldCleanup) = try await createAdapterWithHeldAdmissions()

		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(subfolderID))
		await submitMove(of: subfolderID, to: .rootContainer, with: adapter)
		let results = await submitDeletion(of: folderID, with: adapter)
		release.reject(CloudProviderError.invalidPath)
		try await waitUntil { try reparentTaskManager.getTaskRecord(for: fileID) == nil }
		heldCleanup.release()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["Subfolder"], waitingMoveResults.all)
		XCTAssertEqual("Edit", try readLocalFile(ofItemWithID: fileID))
		try await assertKept(folderID, holding: fileID, after: ["moveFile /Folder/File"], results, with: adapter)
	}

	func testFolderDeletionIsRefusedOnceAWaitingMoveOutOfItWasRefused() async throws {
		for isTaken in [true, false] {
			try setUpDatabase()
			requests.withLock { $0.removeAll() }
			let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
			let targetID = try cacheItem(named: "Target", type: .folder, parentID: rootID)
			let fileID = try cacheFileWithAFailedEdit(parentID: rootID)
			let release = OneShotSignal<Void>()
			setUpProvider(holding: ["moveFile /File": release])
			let (adapter, heldCleanup) = try await createAdapterWithHeldAdmissions()

			_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(folderID))
			await submitMove(of: fileID, to: identifier(targetID), with: adapter)
			let results = await submitDeletion(of: folderID, with: adapter)
			if isTaken {
				_ = try cacheItem(named: "File", type: .file, parentID: targetID)
				release.fulfill(())
				try await waitUntil { waitingMoveResults.all.count == 1 }
				heldCleanup.release()
			} else {
				// The second move still waits for the first one, and the deletion waits for both.
				heldCleanup.release()
				try await waitUntil { results.all.count == 1 }
				release.fulfill(())
			}
			await adapter.awaitWorkflows()

			if isTaken {
				try await assertKept(folderID, holding: fileID, after: ["moveFile /File"], results, with: adapter)
			} else {
				assertDeleted(folderID, after: ["moveFile /File", "moveFile /Folder/File"], results)
				XCTAssertEqual(targetID, try itemMetadataManager.getVisibleCachedMetadata(for: fileID)?.parentID)
			}
		}
	}

	/// The move of a folder waits for its own admission, so it has neither a record nor a lock when the deletion is requested.
	func testFolderDeletionIsRefusedOnceTheAdmissionOfAMoveOutOfItFailed() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let subfolderID = try cacheItem(named: "Subfolder", type: .folder, parentID: folderID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: rootID)
		let (adapter, heldCleanup) = try await createAdapterWithHeldAdmissions()

		await submitMove(of: subfolderID, to: identifier(targetID), with: adapter)
		let results = await submitDeletion(of: folderID, with: adapter)
		_ = try cacheItem(named: "Subfolder", type: .folder, parentID: targetID)
		heldCleanup.release()
		await adapter.awaitWorkflows()

		XCTAssertEqual([MoveResults.describe(NSFileProviderError(.filenameCollision))], waitingMoveResults.all)
		try await assertKept(folderID, holding: subfolderID, after: [], results, with: adapter)
	}

	func testFolderDeletionIsRefusedOnceAMoveOutOfItWasRefusedAtOnce() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: rootID)
		_ = try cacheItem(named: "File", type: .file, parentID: targetID)
		let fileID = try cacheFileWithAFailedEdit(parentID: rootID)
		let release = OneShotSignal<Void>()
		setUpProvider(holding: ["moveFile /File": release])
		let (adapter, heldCleanup) = try await createAdapterWithHeldAdmissions()

		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(folderID))
		let results = await submitDeletion(of: folderID, with: adapter)
		await submitMove(of: fileID, to: identifier(targetID), with: adapter)
		XCTAssertEqual([MoveResults.describe(NSFileProviderError(.filenameCollision))], waitingMoveResults.all)
		release.fulfill(())
		heldCleanup.release()
		await adapter.awaitWorkflows()

		try await assertKept(folderID, holding: fileID, after: ["moveFile /File"], results, with: adapter)
	}

	func testFailedRenameAndFinishedMovesIntoAFolderLeaveItsWaitingDeletion() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheItem(named: "File", type: .file, parentID: folderID)
		let otherFileID = try cacheItem(named: "Other", type: .file, parentID: rootID)
		let otherFolderID = try cacheItem(named: "Other Folder", type: .folder, parentID: rootID)
		let release = OneShotSignal<Void>()
		setUpProvider(holding: ["moveFile /Folder/File": release])
		let (adapter, heldCleanup) = try await createAdapterWithHeldAdmissions()

		_ = try await adapter.renameItem(withIdentifier: identifier(fileID), toName: "Renamed")
		_ = try await adapter.reparentItem(withIdentifier: identifier(otherFileID), toParentItemWithIdentifier: identifier(folderID))
		await submitMove(of: otherFolderID, to: identifier(folderID), with: adapter)
		let results = await submitDeletion(of: folderID, with: adapter)
		release.reject(CloudProviderError.invalidPath)
		try await waitUntil { try reparentTaskManager.getInterruptedMoves().isEmpty }
		heldCleanup.release()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["nothing"], results.all)
		XCTAssertEqual("deleteFolder /Folder", getMovesAndDeletions().last)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: folderID))
	}

	/// Folder operations wait for their admission until the cleanup is released.
	private func createAdapterWithHeldAdmissions() async throws -> (FileProviderAdapter, HeldCleanup) {
		moveLeftoverLockManagerMock.clearEntries()
		moveLeftoverLockManagerMock.seedEntry()
		let heldCleanup = HeldCleanup()
		let generation = createMoveLeftoverLockGeneration(provider: heldCleanup.provider)
		generation.lock.scheduleCleanUp()
		await fulfillment(of: [heldCleanup.started], timeout: 120.0)
		return try (createDatabaseAdapter(provider: provider, moveLeftoverLock: generation), heldCleanup)
	}

	@discardableResult
	private func submitDeletion(of folderID: Int64, with adapter: FileProviderAdapter, _ results: MoveResults = MoveResults()) async -> MoveResults {
		adapter.deleteItem(withIdentifier: identifier(folderID)) { results.handler(nil, $0) }
		await drainMainQueue()
		return results
	}

	/// Also deletes the folder again, which nothing stands in the way of anymore.
	private func assertKept(_ folderID: Int64, holding itemID: Int64, after expectedRequests: [String], _ results: MoveResults, with adapter: FileProviderAdapter, file: StaticString = #filePath, line: UInt = #line) async throws {
		XCTAssertEqual([MoveResults.describe(CocoaError(.fileWriteNoPermission))], results.all, file: file, line: line)
		XCTAssertEqual(expectedRequests, getMovesAndDeletions(), "Would delete the item as well", file: file, line: line)
		XCTAssertNotNil(try itemMetadataManager.getVisibleCachedMetadata(for: folderID), file: file, line: line)
		XCTAssertEqual(folderID, try itemMetadataManager.getVisibleCachedMetadata(for: itemID)?.parentID, file: file, line: line)

		let laterResults = await submitDeletion(of: folderID, with: adapter)
		await adapter.awaitWorkflows()
		assertDeleted(folderID, after: expectedRequests, laterResults, file: file, line: line)
	}

	private func assertDeleted(_ folderID: Int64, after expectedRequests: [String], _ results: MoveResults, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(["nothing"], results.all, file: file, line: line)
		XCTAssertEqual(expectedRequests + ["deleteFolder /Folder"], getMovesAndDeletions(), file: file, line: line)
		XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: folderID), file: file, line: line)
	}

	/// Leaves out the uploads, because a folder whose deletion is cancelled resumes those in it.
	private func getMovesAndDeletions() -> [String] {
		return requests.withLock { $0 }.filter { $0.hasPrefix("move") || $0.hasPrefix("delete") }
	}

	private func cacheFileWithAFailedEdit(parentID: Int64) throws -> Int64 {
		let fileID = try cacheEditedFile(parentID: parentID)
		_ = try uploadTaskManager.recordFailure(forItemWithID: fileID, savedFileURL: nil, error: NSFileProviderError(.serverUnreachable) as NSError)
		return fileID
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

	/// The root's row carries the placeholder flag from the initial migration.
	func testMoveWithinAndIntoTheRootIsSent() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let renamedID = try cacheItem(named: "File", type: .file, parentID: rootID)
		let movedID = try cacheItem(named: "Moved", type: .file, parentID: folderID)
		let adapter = try createDatabaseAdapter()

		_ = try await adapter.renameItem(withIdentifier: identifier(renamedID), toName: "Renamed")
		await adapter.awaitWorkflows()
		_ = try await adapter.reparentItem(withIdentifier: identifier(movedID), toParentItemWithIdentifier: .rootContainer)
		await adapter.awaitWorkflows()

		XCTAssertEqual(true, try itemMetadataManager.getCachedMetadata(for: rootID)?.isPlaceholderItem)
		XCTAssertEqual(["moveFile /File", "moveFile /Folder/Moved"], requests.withLock { $0 })
		XCTAssertEqual("Renamed", try itemMetadataManager.getCachedMetadata(for: renamedID)?.name)
		XCTAssertEqual(rootID, try itemMetadataManager.getCachedMetadata(for: movedID)?.parentID)
	}

	func testMoveOutOfALostFolderIsSent() async throws {
		for keepsFolder in [false, true] {
			let sourceID = try cacheItem(named: "Source \(keepsFolder)", type: .folder, parentID: rootID)
			let targetID = try cacheItem(named: "Target \(keepsFolder)", type: .folder, parentID: rootID)
			let fileID = try cacheEditedFile(parentID: sourceID)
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
		XCTAssertEqual([MoveResults.describe(FileProviderAdapterError.parentFolderNotFound)], waitingMoveResults.all)
		XCTAssertEqual(firstTargetID, try itemMetadataManager.getCachedMetadata(for: fileID)?.parentID)
	}

	func testRefusedMoveWhoseSourceIsGoneAsWellKeepsTheEditAtTheTarget() async throws {
		let outerID = try cacheItem(named: "Outer", type: .folder, parentID: rootID)
		let sourceID = try cacheItem(named: "Source", type: .folder, parentID: outerID)
		let targetID = try cacheItem(named: "Target", type: .folder, parentID: outerID)
		let fileID = try cacheEditedFile(parentID: sourceID)

		let adapter = try await startMove(of: fileID, to: targetID) {
			_ = try self.cachedFileManager.removeVanishedItem(withID: outerID)
		}
		await adapter.awaitWorkflows()

		XCTAssertEqual(["fetch /Outer/Source/File", "upload /Outer/Source/File"], requests.withLock { $0 })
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

	/// Lets the move wait for the upload of the file until the change happened, and a move to a later target for the move before it.
	private func startMove(of fileID: Int64, to targetID: Int64, _ laterTargetIDs: Int64..., deleting deletedID: Int64? = nil, change: () throws -> Void) async throws -> FileProviderAdapter {
		let release = OneShotSignal<Void>()
		let started = XCTestExpectation(description: "Upload started")
		try setUpProvider(holding: ["upload \(itemMetadataManager.getCloudPath(for: fileID).path)": release], started: started)
		let adapter = try createDatabaseAdapter()
		try upload(fileID, with: adapter)
		await fulfillment(of: [started], timeout: 120.0)
		_ = try await adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(targetID))
		for laterTargetID in laterTargetIDs {
			await submitMove(of: fileID, to: identifier(laterTargetID), with: adapter)
		}
		if let deletedID = deletedID {
			try await adapter.deleteItem(withIdentifier: identifier(deletedID))
		}
		try change()
		release.fulfill(())
		return adapter
	}

	/// For a move that waits for an earlier one, and so completes only once that one ended.
	private func submitMove(of fileID: Int64, to parentIdentifier: NSFileProviderItemIdentifier, with adapter: FileProviderAdapter) async {
		adapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: parentIdentifier, newName: nil, completionHandler: waitingMoveResults.handler)
		await drainMainQueue()
	}

	func testFilesIsToldToListAFolderAgainThatIsLostOrBack() async throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let fileID = try cacheFileWithAFailedEdit(parentID: folderID)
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
		let fileID = try cacheFileWithAFailedEdit(parentID: folderID)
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
		let fileID = try cacheFileWithAFailedEdit(parentID: folderID)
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
		return try createDatabaseAdapter(provider: provider)
	}

	/// The clean-up of a listing that found nothing in the folder.
	private func cleanUpEmptyFolder(withID id: Int64) throws {
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: .test, provider: provider, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager)
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: id)
		try taskExecutor.cleanUpNoLongerInTheCloudExistingItems(insideParentID: id)
	}

	/// The cloud holds the lost folder again.
	private func listFolderAgain(named name: String) throws {
		let listedFolder = ItemMetadata(name: name, type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		_ = try itemMetadataManager.cacheListedMetadata([listedFolder], caseMatching: .insert, mayReturnLostFolders: true)
	}

	private func upload(_ id: Int64, with adapter: FileProviderAdapter) throws {
		try adapter.uploadFile(taskRecord: XCTUnwrap(uploadTaskManager.getTaskRecord(for: id)), itemIdentifier: identifier(id))
	}

	/// With a registered upload that nothing has scheduled yet.
	private func cacheEditedFile(named name: String = "File", parentID: Int64, isPlaceholderItem: Bool = false) throws -> Int64 {
		let id = try cacheItem(named: name, type: .file, parentID: parentID, isPlaceholderItem: isPlaceholderItem)
		let localURL = try writeLocalFile(ofItemWithID: id, named: name, content: "Edit")
		_ = try uploadTaskManager.registerUpload(forItemWithID: id, localURL: localURL, lastModifiedDate: nil)
		return id
	}

	private func storeContentHashOfAnEarlierAttempt(forItemWithID id: Int64) async throws {
		let contentHash = try await XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id)).localURL.contentHash()
		XCTAssert(try uploadTaskManager.storeSentContentHash(contentHash, replacing: nil, for: XCTUnwrap(uploadTaskManager.getTaskRecord(for: id))))
	}

	private func fetchRows() throws -> [ItemMetadata] {
		return try database.read { try ItemMetadata.order(ItemMetadata.Columns.id).fetchAll($0) }
	}
}
