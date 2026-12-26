//
//  LostFolderGuardTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import os
import XCTest
@testable import CryptomatorFileProvider

@MainActor
class LostFolderGuardTests: XCTestCase {
	private var database: DatabaseQueue!
	private var itemMetadataManager: ItemMetadataDBManager!
	private var provider: CloudTaskExecutorTestCase.CloudProviderErrorMock!
	private let requests = OSAllocatedUnfairLock(initialState: [String]())
	private var outerFolderID: Int64!
	private var folderID: Int64!
	private var fileID: Int64!

	private let source = CloudPath("/Outer/Folder/File")
	private let target = CloudPath("/Target")
	private let localURL = URL(fileURLWithPath: "/Local")

	override func setUp() async throws {
		try await super.setUp()
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		itemMetadataManager = ItemMetadataDBManager(database: database)
		outerFolderID = try cacheItem(named: "Outer", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		folderID = try cacheItem(named: "Folder", type: .folder, parentID: outerFolderID)
		fileID = try cacheItem(named: "File", type: .file, parentID: folderID)
		provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
		let requests = requests
		let metadata = CloudItemMetadata(name: "File", cloudPath: source, itemType: .file, lastModifiedDate: nil, size: 42)
		provider.fetchItemMetadataResponse = { cloudPath in
			requests.withLock { $0.append("fetchItemMetadata \(cloudPath.path)") }
			return metadata
		}
		provider.fetchItemListResponse = { cloudPath, pageToken in
			requests.withLock { $0.append("fetchItemList \(cloudPath.path) \(pageToken ?? "-")") }
			return CloudItemList(items: [metadata], nextPageToken: "Next")
		}
		provider.downloadFileResponse = { cloudPath, localURL in
			requests.withLock { $0.append("downloadFile \(cloudPath.path) \(localURL.path)") }
			return metadata
		}
		provider.uploadFileResponse = { localURL, cloudPath, replaceExisting in
			requests.withLock { $0.append("uploadFile \(localURL.path) \(cloudPath.path) \(replaceExisting)") }
			return metadata
		}
		provider.createFolderResponse = { cloudPath in requests.withLock { $0.append("createFolder \(cloudPath.path)") } }
		provider.deleteFileResponse = { cloudPath in requests.withLock { $0.append("deleteFile \(cloudPath.path)") } }
		provider.deleteFolderResponse = { cloudPath in requests.withLock { $0.append("deleteFolder \(cloudPath.path)") } }
		provider.moveFileResponse = { source, target in requests.withLock { $0.append("moveFile \(source.path) \(target.path)") } }
		provider.moveFolderResponse = { source, target in requests.withLock { $0.append("moveFolder \(source.path) \(target.path)") } }
	}

	func testEveryRequestArrivesUnchangedUnlessAFolderIsGone() async throws {
		let guardedProvider = createGuard()

		try await sendEveryRequest(through: guardedProvider)

		XCTAssertEqual([
			"fetchItemMetadata /Outer/Folder/File",
			"fetchItemList /Outer/Folder/File Page",
			"downloadFile /Outer/Folder/File /Local",
			"uploadFile /Local /Outer/Folder/File true",
			"uploadFile /Local /Outer/Folder/File false",
			"createFolder /Outer/Folder/File",
			"deleteFile /Outer/Folder/File",
			"deleteFolder /Outer/Folder/File",
			"moveFile /Outer/Folder/File /Target",
			"moveFolder /Outer/Folder/File /Target"
		], requests.withLock { $0 })
	}

	func testTaskCreationHooksArriveAtTheProvider() async throws {
		let guardedProvider = createGuard()

		_ = try await guardedProvider.downloadFile(from: source, to: localURL, progress: nil, onTaskCreation: { _ in })
		_ = try await guardedProvider.uploadFile(from: localURL, to: source, replaceExisting: false, progress: nil, onTaskCreation: { _ in })

		XCTAssertNotNil(provider.downloadFileReceivedOnTaskCreation)
		XCTAssertNotNil(provider.uploadFileReceivedOnTaskCreation)
	}

	func testNoRequestArrivesOnceAFolderAboveIsGone() async throws {
		for goneFolderID in try [XCTUnwrap(outerFolderID), XCTUnwrap(folderID)] {
			let guardedProvider = createGuard()
			_ = try await guardedProvider.fetchItemMetadata(at: source)
			requests.withLock { $0.removeAll() }

			try setIsGone(true, goneFolderID)
			let refusals = await countRefusals(of: guardedProvider)

			XCTAssertEqual(10, refusals)
			XCTAssertEqual([], requests.withLock { $0 })

			try setIsGone(false, goneFolderID)
			_ = try await guardedProvider.fetchItemMetadata(at: source)
			XCTAssertEqual(["fetchItemMetadata /Outer/Folder/File"], requests.withLock { $0 })
		}
	}

	func testFolderThatWaitingWorkWasCreatedInCountsAfterEveryLocalChange() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let changes: [(String, () throws -> Void)] = [
			("folder above was renamed", { try self.itemMetadataManager.setName(to: "Renamed", forItemWithID: self.outerFolderID) }),
			("item was moved out", {
				let file = try XCTUnwrap(self.itemMetadataManager.getCachedMetadata(for: self.fileID))
				file.parentID = rootID
				try self.database.update(file)
			}),
			("row was removed", { try self.itemMetadataManager.removeItemMetadata(with: self.fileID) })
		]
		for (description, change) in changes {
			let guardedProvider = createGuard()
			try change()
			try setIsGone(true, folderID)

			await XCTAssertThrowsAsyncError(try await guardedProvider.createFolder(at: source), description) { error in
				XCTAssertEqual(.invalidPath, error as? CloudProviderError, description)
			}

			try setIsGone(false, folderID)
			if try itemMetadataManager.getCachedMetadata(for: fileID) != nil {
				let file = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID))
				file.parentID = folderID
				try database.update(file)
			}
		}
		XCTAssertEqual([], requests.withLock { $0 })
	}

	/// The clean-up removes a vanished folder instead of marking it when the only edit in it was moved out.
	func testRemovedFolderThatWaitingWorkWasCreatedInCounts() async throws {
		let guardedProvider = createGuard()
		let file = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID))
		file.parentID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try database.update(file)
		try itemMetadataManager.removeItemMetadata(with: outerFolderID)

		let refusals = await countRefusals(of: guardedProvider)

		XCTAssertEqual(10, refusals)
		XCTAssertEqual([], requests.withLock { $0 })
	}

	func testFinishedTransferIsRefusedOnceItsFolderIsGone() throws {
		let guardedProvider = createGuard()
		XCTAssertNoThrow(try guardedProvider.refuseFinishedTransfer())

		try setIsGone(true, folderID)

		XCTAssertThrowsError(try guardedProvider.refuseFinishedTransfer()) { error in
			XCTAssertEqual(.noSuchItem, (error as? NSFileProviderError)?.code, "`invalidPath` would say that nothing was sent")
		}
	}

	/// A refused move can have put the item back into the lost folder. For a move, the item can be there because of a later one.
	func testFolderThatTheItemIsInByNowCountsExceptForAMove() async throws {
		let lostFolderID = try cacheItem(named: "Lost", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let guardedProvider = createGuard()
		let file = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: fileID))
		file.parentID = lostFolderID
		try database.update(file)
		try setIsGone(true, lostFolderID)

		let refusals = await countRefusals(of: guardedProvider)
		try guardedProvider.refuseFinishedTransfer()

		XCTAssertEqual(8, refusals)
		XCTAssertEqual(["moveFile /Outer/Folder/File /Target", "moveFolder /Outer/Folder/File /Target"], requests.withLock { $0 })
	}

	func testGoneFolderBesideTheItemChangesNothing() async throws {
		let siblingID = try cacheItem(named: "Sibling", type: .folder, parentID: outerFolderID)
		try setIsGone(true, siblingID)

		_ = try await createGuard().fetchItemMetadata(at: source)

		XCTAssertEqual(1, requests.withLock { $0.count })
	}

	private func createGuard() -> LostFolderGuard {
		return LostFolderGuard(provider: provider, itemMetadataManager: itemMetadataManager, itemID: fileID)
	}

	private func requestSenders(for provider: CloudProvider) -> [() async throws -> Void] {
		let (source, target, localURL) = (source, target, localURL)
		return [
			{ _ = try await provider.fetchItemMetadata(at: source) },
			{ _ = try await provider.fetchItemList(forFolderAt: source, withPageToken: "Page") },
			{ _ = try await provider.downloadFile(from: source, to: localURL, progress: nil, onTaskCreation: nil) },
			{ _ = try await provider.uploadFile(from: localURL, to: source, replaceExisting: true, progress: nil, onTaskCreation: nil) },
			{ _ = try await provider.uploadFile(from: localURL, to: source, replaceExisting: false, progress: nil, onTaskCreation: nil) },
			{ try await provider.createFolder(at: source) },
			{ try await provider.deleteFile(at: source) },
			{ try await provider.deleteFolder(at: source) },
			{ try await provider.moveFile(from: source, to: target) },
			{ try await provider.moveFolder(from: source, to: target) }
		]
	}

	private func sendEveryRequest(through provider: CloudProvider) async throws {
		for send in requestSenders(for: provider) {
			try await send()
		}
	}

	private func countRefusals(of provider: CloudProvider) async -> Int {
		var refusals = 0
		for send in requestSenders(for: provider) {
			do {
				try await send()
			} catch CloudProviderError.invalidPath {
				refusals += 1
			} catch {
				XCTFail("Threw the wrong error: \(error)")
			}
		}
		return refusals
	}

	private func setIsGone(_ isGone: Bool, _ id: Int64) throws {
		let itemMetadata = try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
		itemMetadata.isGoneFromTheCloud = isGone
		try database.update(itemMetadata)
	}

	private func cacheItem(named name: String, type: CloudItemType, parentID: Int64) throws -> Int64 {
		let itemMetadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		return try XCTUnwrap(itemMetadata.id)
	}
}
