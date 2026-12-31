//
//  FileProviderAdapterMoveItemTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 07.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Dependencies
import Foundation
import os
import XCTest
@testable import CryptomatorFileProvider

class FileProviderAdapterMoveItemTests: FileProviderAdapterTestCase {
	func testMoveItemLocally() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let parentItemID: Int64 = 2
		let itemID: Int64 = 3

		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Folder/RenamedTest.txt")
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let targetParentCloudPath = CloudPath("/Folder/")
		let newParentItemMetadata = ItemMetadata(id: parentItemID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([itemMetadata, newParentItemMetadata])

		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		let parentItemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: parentItemID)
		let newName = "RenamedTest.txt"
		let result = try adapter.moveItemLocally(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: newName)
		let item = result.item
		XCTAssertEqual(newName, item.filename)
		XCTAssertEqual(parentItemIdentifier, item.parentItemIdentifier)
		XCTAssertEqual(itemIdentifier, item.itemIdentifier)
		XCTAssertEqual(ItemStatus.isUploading, item.metadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, item.metadata.name)

		XCTAssertEqual(3, metadataManagerMock.cachedMetadata.count)
		XCTAssertEqual(itemMetadata, metadataManagerMock.cachedMetadata[itemID])

		XCTAssertEqual(newName, itemMetadata.name)
		XCTAssertEqual(newParentItemMetadata.id, itemMetadata.parentID)
		XCTAssertEqual(ItemStatus.isUploading, itemMetadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, itemMetadata.name)

		let reparentTaskRecord = result.reparentTask.taskRecord
		XCTAssertEqual(itemID, reparentTaskRecord.correspondingItem)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, reparentTaskRecord.oldParentID)
		XCTAssertEqual(parentItemID, reparentTaskRecord.newParentID)
		XCTAssertEqual(sourceCloudPath, reparentTaskRecord.sourceCloudPath)
		XCTAssertEqual(targetCloudPath, reparentTaskRecord.targetCloudPath)
	}

	func testMoveItemLocallyOnlyNameChanged() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/RenamedTest.txt")
		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[itemID] = itemMetadata
		let itemIdentifier = try NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: XCTUnwrap(itemMetadata.id))
		let newName = "RenamedTest.txt"
		let result = try adapter.moveItemLocally(withIdentifier: itemIdentifier, toParentItemWithIdentifier: nil, newName: newName)
		let item = result.item
		XCTAssertEqual(newName, item.filename)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual(itemIdentifier, item.itemIdentifier)
		XCTAssertEqual(ItemStatus.isUploading, item.metadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, item.metadata.name)

		XCTAssertEqual(2, metadataManagerMock.cachedMetadata.count)
		XCTAssertEqual(itemMetadata, metadataManagerMock.cachedMetadata[itemID])

		XCTAssertEqual(newName, itemMetadata.name)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, itemMetadata.parentID)
		XCTAssertEqual(ItemStatus.isUploading, itemMetadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, itemMetadata.name)

		let reparentTaskRecord = result.reparentTask.taskRecord
		XCTAssertEqual(itemID, reparentTaskRecord.correspondingItem)
		XCTAssertEqual(sourceCloudPath, reparentTaskRecord.sourceCloudPath)
		XCTAssertEqual(targetCloudPath, reparentTaskRecord.targetCloudPath)
	}

	func testCaseOnlyRenameIsNotACollision() async throws {
		let folderIdentifier = try cacheFolder(named: "folder")
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let provider = VaultProviderMock()
		let adapter = createAdapter(provider: provider)

		let folder = try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "Folder")
		await adapter.awaitWorkflows()
		let file = try await adapter.renameItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3), toName: "Test.txt")
		await adapter.awaitWorkflows()

		XCTAssertEqual("Folder", folder?.filename)
		XCTAssertEqual("Test.txt", file?.filename)
		XCTAssertEqual(["moveFolder /folder /Folder", "moveFile /test.txt /Test.txt"], provider.calls)
	}

	func testRenameNormalizesNameToNFC() throws {
		let itemIdentifier = try cacheFolder(named: "Folder")
		// Foundation's normalization would turn the second name into "Ä".
		for (name, nfcName) in [("Anha\u{308}nge", "Anh\u{E4}nge"), ("\u{10041}\u{308}", "\u{10041}\u{308}")] {
			let result = try adapter.moveItemLocally(withIdentifier: itemIdentifier, toParentItemWithIdentifier: nil, newName: name)

			XCTAssertEqual(Array(nfcName.utf8), Array(result.item.filename.utf8))
		}
	}

	func testRenameToUnchangedNameIsACollision() throws {
		let itemIdentifier = try cacheFolder(named: "Folder")

		assertRenameIsACollision(of: itemIdentifier, to: "Folder")
	}

	func testCaseOnlyRenameBesideAnotherCaseVariantIsACollision() throws {
		let itemIdentifier = try cacheFolder(named: "folder")
		// The renamed item has the lower id, so a path lookup without an exact match finds it and not the other item.
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "FOLDER", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		assertRenameIsACollision(of: itemIdentifier, to: "Folder")
	}

	private func assertRenameIsACollision(of itemIdentifier: NSFileProviderItemIdentifier, to newName: String, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertThrowsError(try adapter.moveItemLocally(withIdentifier: itemIdentifier, toParentItemWithIdentifier: nil, newName: newName), file: file, line: line) { error in
			XCTAssertEqual(NSFileProviderError.filenameCollision.rawValue, (error as NSError).code, file: file, line: line)
		}
		XCTAssert(reparentTaskManagerMock.reparentTasks.isEmpty, file: file, line: line)
	}

	func testMovedFileShowsItsUnsentSave() throws {
		let itemIdentifier = try cacheFileWithUnsentSave(named: "Edited.txt", sizeInBytes: 11)

		let result = try adapter.moveItemLocally(withIdentifier: itemIdentifier, toParentItemWithIdentifier: nil, newName: "Renamed.txt")

		XCTAssertEqual(11, result.item.documentSize)
	}

	func testCollisionReportsTheUnsentSaveOfTheExistingFile() throws {
		_ = try cacheFileWithUnsentSave(named: "Edited.txt", sizeInBytes: 11)
		let folderIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 4)
		metadataManagerMock.cachedMetadata[4] = ItemMetadata(id: 4, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		XCTAssertThrowsError(try adapter.moveItemLocally(withIdentifier: folderIdentifier, toParentItemWithIdentifier: nil, newName: "Edited.txt")) { error in
			let existingItem = (error as NSError).userInfo[NSFileProviderErrorItemKey] as? FileProviderItem
			XCTAssertEqual(11, existingItem?.documentSize)
		}
	}

	private func cacheFileWithUnsentSave(named name: String, sizeInBytes: Int) throws -> NSFileProviderItemIdentifier {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: name, type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		let localURL = tmpDirectory.appendingPathComponent(name)
		try Data(count: sizeInBytes).write(to: localURL)
		try cachedFileManagerMock.cacheLocalFileInfo(for: 3, localURL: localURL, lastModifiedDate: nil)
		uploadTaskManagerMock.getTaskRecordForClosure = { id in
			id == 3 ? UploadTaskRecord(correspondingItem: id, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date()) : nil
		}
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)
	}

	func testMoveItemLocallyOnlyParentChanged() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let parentItemID: Int64 = 2
		let itemID: Int64 = 3

		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Folder/Test.txt")
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let targetParentCloudPath = CloudPath("/Folder/")
		let newParentItemMetadata = ItemMetadata(id: parentItemID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([itemMetadata, newParentItemMetadata])

		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		let parentItemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: parentItemID)
		let result = try adapter.moveItemLocally(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: nil)
		let item = result.item
		XCTAssertEqual("Test.txt", item.filename)
		XCTAssertEqual(parentItemIdentifier, item.parentItemIdentifier)
		XCTAssertEqual(itemIdentifier, item.itemIdentifier)
		XCTAssertEqual(ItemStatus.isUploading, item.metadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, item.metadata.name)

		XCTAssertEqual(3, metadataManagerMock.cachedMetadata.count)
		XCTAssertEqual(itemMetadata, metadataManagerMock.cachedMetadata[itemID])

		XCTAssertEqual("Test.txt", itemMetadata.name)
		XCTAssertEqual(parentItemID, itemMetadata.parentID)
		XCTAssertEqual(ItemStatus.isUploading, itemMetadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, itemMetadata.name)
		let reparentTaskRecord = result.reparentTask.taskRecord

		XCTAssertEqual(itemID, reparentTaskRecord.correspondingItem)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, reparentTaskRecord.oldParentID)
		XCTAssertEqual(parentItemID, reparentTaskRecord.newParentID)
		XCTAssertEqual(sourceCloudPath, reparentTaskRecord.sourceCloudPath)
		XCTAssertEqual(targetCloudPath, reparentTaskRecord.targetCloudPath)
	}

	func testMoveFolderLocallyUpdatesDescendantCloudPaths() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let sourceParentID: Int64 = 2
		let movedFolderID: Int64 = 3
		let childFileID: Int64 = 4
		let targetParentID: Int64 = 5

		// Initial tree:
		// /
		// |- A/
		// |  |- B/
		// |     |- C.txt
		// |- Target/
		let sourceParent = ItemMetadata(id: sourceParentID, name: "A", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let movedFolder = ItemMetadata(id: movedFolderID, name: "B", type: .folder, size: nil, parentID: sourceParentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let childFile = ItemMetadata(id: childFileID, name: "C.txt", type: .file, size: 100, parentID: movedFolderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let targetParent = ItemMetadata(id: targetParentID, name: "Target", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([sourceParent, movedFolder, childFile, targetParent])

		let movedFolderIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: movedFolderID)
		let targetParentIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetParentID)

		// Move B from /A/B/ to /Target/B/.
		// Because cloudPath is derived from the parentID chain, the descendant must follow the move automatically.
		_ = try adapter.moveItemLocally(withIdentifier: movedFolderIdentifier, toParentItemWithIdentifier: targetParentIdentifier, newName: nil)

		// Sanity check for the folder row itself.
		XCTAssertEqual(targetParentID, movedFolder.parentID)
		XCTAssertEqual(CloudPath("/Target/B"), try metadataManagerMock.getCloudPath(for: movedFolderID))

		// Regression check for #450:
		// The child's parentID is unchanged, but its derived cloudPath must reflect the new chain.
		// Otherwise path-based metadata lookups, subtree queries, enumeration, deletion bookkeeping,
		// and follow-up remote operations can use the stale location.
		XCTAssertEqual(movedFolderID, childFile.parentID)
		XCTAssertEqual(CloudPath("/Target/B/C.txt"), try metadataManagerMock.getCloudPath(for: childFileID))
		XCTAssertEqual(childFileID, try metadataManagerMock.getCachedMetadata(for: CloudPath("/Target/B/C.txt"))?.id)
		XCTAssertNil(try metadataManagerMock.getCachedMetadata(for: CloudPath("/A/B/C.txt")))
	}

	func testMoveFolderLocallyUpdatesDeepDescendantCloudPaths() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let sourceParentID: Int64 = 2
		let movedFolderID: Int64 = 3
		let middleFolderID: Int64 = 4
		let deepFileID: Int64 = 5
		let targetParentID: Int64 = 6

		// Initial tree:
		// /
		// |- A/
		// |  |- B/
		// |     |- C/
		// |        |- D.txt
		// |- Target/
		let sourceParent = ItemMetadata(id: sourceParentID, name: "A", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let movedFolder = ItemMetadata(id: movedFolderID, name: "B", type: .folder, size: nil, parentID: sourceParentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let middleFolder = ItemMetadata(id: middleFolderID, name: "C", type: .folder, size: nil, parentID: movedFolderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let deepFile = ItemMetadata(id: deepFileID, name: "D.txt", type: .file, size: 100, parentID: middleFolderID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let targetParent = ItemMetadata(id: targetParentID, name: "Target", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([sourceParent, movedFolder, middleFolder, deepFile, targetParent])

		let movedFolderIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: movedFolderID)
		let targetParentIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetParentID)
		_ = try adapter.moveItemLocally(withIdentifier: movedFolderIdentifier, toParentItemWithIdentifier: targetParentIdentifier, newName: nil)

		XCTAssertEqual(targetParentID, movedFolder.parentID)
		XCTAssertEqual(CloudPath("/Target/B"), try metadataManagerMock.getCloudPath(for: movedFolderID))
		XCTAssertEqual(movedFolderID, middleFolder.parentID)
		XCTAssertEqual(CloudPath("/Target/B/C"), try metadataManagerMock.getCloudPath(for: middleFolderID))
		XCTAssertEqual(middleFolderID, deepFile.parentID)
		XCTAssertEqual(CloudPath("/Target/B/C/D.txt"), try metadataManagerMock.getCloudPath(for: deepFileID))
	}

	func testRenameItem() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/RenamedTest.txt")
		let itemID: Int64 = 2
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[itemID] = itemMetadata
		let newName = "RenamedTest.txt"
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		let heldMove = HeldMove()
		let adapter = createAdapter(provider: heldMove.provider)
		let item = try await adapter.renameItem(withIdentifier: itemIdentifier, toName: newName)
		await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
		let fileProviderItem = try XCTUnwrap(item)

		XCTAssertEqual(newName, fileProviderItem.filename)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, fileProviderItem.parentItemIdentifier)
		XCTAssertEqual(itemIdentifier, fileProviderItem.itemIdentifier)
		XCTAssertEqual(ItemStatus.isUploading, fileProviderItem.metadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, fileProviderItem.metadata.name)

		XCTAssertEqual(2, metadataManagerMock.cachedMetadata.count)
		XCTAssertEqual(itemMetadata, metadataManagerMock.cachedMetadata[itemID])

		XCTAssertEqual(newName, itemMetadata.name)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, itemMetadata.parentID)
		XCTAssertEqual(ItemStatus.isUploading, itemMetadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, itemMetadata.name)

		let reparentTaskRecord = try XCTUnwrap(reparentTaskManagerMock.reparentTasks[itemID])
		XCTAssertEqual(itemID, reparentTaskRecord.correspondingItem)
		XCTAssertEqual(sourceCloudPath, reparentTaskRecord.sourceCloudPath)
		XCTAssertEqual(targetCloudPath, reparentTaskRecord.targetCloudPath)

		heldMove.letMoveFinish.yield()
		await adapter.awaitWorkflows()
		XCTAssertEqual([reparentTaskRecord], reparentTaskManagerMock.finishMoveReceivedInvocations)
	}

	func testReparentItem() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)

		let parentItemID: Int64 = 2
		let itemID: Int64 = 3

		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Folder/Test.txt")
		let itemMetadata = ItemMetadata(id: itemID, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let targetParentCloudPath = CloudPath("/Folder/")
		let newParentItemMetadata = ItemMetadata(id: parentItemID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata([itemMetadata, newParentItemMetadata])

		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		let parentItemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: parentItemID)
		let heldMove = HeldMove()
		let adapter = createAdapter(provider: heldMove.provider)
		let item = try await adapter.reparentItem(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier)
		await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
		let fileProviderItem = try XCTUnwrap(item)
		XCTAssertEqual("Test.txt", fileProviderItem.filename)
		XCTAssertEqual(parentItemIdentifier, fileProviderItem.parentItemIdentifier)
		XCTAssertEqual(itemIdentifier, fileProviderItem.itemIdentifier)
		XCTAssertEqual(ItemStatus.isUploading, fileProviderItem.metadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, fileProviderItem.metadata.name)

		XCTAssertEqual(3, metadataManagerMock.cachedMetadata.count)
		XCTAssertEqual(itemMetadata, metadataManagerMock.cachedMetadata[itemID])

		XCTAssertEqual("Test.txt", itemMetadata.name)
		XCTAssertEqual(parentItemID, itemMetadata.parentID)
		XCTAssertEqual(ItemStatus.isUploading, itemMetadata.statusCode)
		XCTAssertEqual(targetCloudPath.lastPathComponent, itemMetadata.name)

		let reparentTaskRecord = try XCTUnwrap(reparentTaskManagerMock.reparentTasks[itemID])
		XCTAssertEqual(itemID, reparentTaskRecord.correspondingItem)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, reparentTaskRecord.oldParentID)
		XCTAssertEqual(parentItemID, reparentTaskRecord.newParentID)
		XCTAssertEqual(sourceCloudPath, reparentTaskRecord.sourceCloudPath)
		XCTAssertEqual(targetCloudPath, reparentTaskRecord.targetCloudPath)

		heldMove.letMoveFinish.yield()
		await adapter.awaitWorkflows()
		XCTAssertEqual([reparentTaskRecord], reparentTaskManagerMock.finishMoveReceivedInvocations)
	}

	/// Holds every file move at the provider until `letMoveFinish` yields, so that a test sees the pending record however the workflow and the test interleave.
	private struct HeldMove {
		let provider = CloudProviderErrorMock()
		let moveStarted = XCTestExpectation(description: "Move started")
		let letMoveFinish: AsyncStream<Void>.Continuation

		init(failingWith error: Error? = nil) {
			let (moveMayFinish, letMoveFinish) = AsyncStream<Void>.makeStream()
			self.letMoveFinish = letMoveFinish
			let moveStarted = moveStarted
			provider.moveFileResponse = { _, _ in
				moveStarted.fulfill()
				for await _ in moveMayFinish {
					break
				}
				if let error = error {
					throw error
				}
			}
		}
	}

	func testMovesSubmittedFromBackgroundThreadReachProviderInSubmissionOrder() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let itemID: Int64 = 2
		metadataManagerMock.cachedMetadata[itemID] = ItemMetadata(id: itemID, name: "a", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let movedPaths = OSAllocatedUnfairLock(initialState: [[String]]())
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { sourceCloudPath, targetCloudPath in
			if sourceCloudPath == CloudPath("/a") {
				try await Task.sleep(for: .milliseconds(200))
			}
			movedPaths.withLock { $0.append([sourceCloudPath.path, targetCloudPath.path]) }
		}
		let adapter = createAdapter(provider: provider)
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)

		await withCheckedContinuation { continuation in
			DispatchQueue.global().async {
				adapter.renameItem(withIdentifier: itemIdentifier, toName: "b") { _, _ in }
				adapter.renameItem(withIdentifier: itemIdentifier, toName: "c") { _, _ in }
				continuation.resume()
			}
		}
		await adapter.awaitWorkflows()

		XCTAssertEqual([["/a", "/b"], ["/b", "/c"]], movedPaths.withLock { $0 })
	}

	func testDownloadSubmittedBeforeRenameFromBackgroundThreadUsesOriginalPath() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let itemID: Int64 = 2
		metadataManagerMock.cachedMetadata[itemID] = ItemMetadata(id: itemID, name: "a", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemDirectory = tmpDirectory.appendingPathComponent("\(itemID)")
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		let url = itemDirectory.appendingPathComponent("a")
		let providerCalls = OSAllocatedUnfairLock(initialState: [String]())
		let downloadStarted = XCTestExpectation(description: "Download started")
		let downloadRelease = OneShotSignal<Void>()
		let moveStarted = OneShotSignal<Void>()
		let provider = CloudProviderErrorMock()
		provider.downloadFileResponse = { cloudPath, localURL in
			providerCalls.withLock { $0.append("download \(cloudPath.path)") }
			downloadStarted.fulfill()
			try await downloadRelease.value
			try Data("Content".utf8).write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 7)
		}
		provider.moveFileResponse = { sourceCloudPath, targetCloudPath in
			providerCalls.withLock { $0.append("move \(sourceCloudPath.path) \(targetCloudPath.path)") }
			moveStarted.fulfill(())
		}
		let adapter = createAdapter(provider: provider)
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)
		let downloadCompleted = XCTestExpectation(description: "Download completed")

		await withCheckedContinuation { continuation in
			DispatchQueue.global().async {
				adapter.startProvidingItem(at: url, kind: .byIdentifier) { error in
					XCTAssertNil(error)
					downloadCompleted.fulfill()
				}
				adapter.renameItem(withIdentifier: itemIdentifier, toName: "b") { _, _ in }
				continuation.resume()
			}
		}
		await fulfillment(of: [downloadStarted], timeout: 120.0)
		await assertStaysBlocked { try await moveStarted.value }
		downloadRelease.fulfill(())
		await fulfillment(of: [downloadCompleted], timeout: 120.0)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["download /a", "move /a /b"], providerCalls.withLock { $0 })
	}

	// MARK: - Move Leftover Lock

	func testFolderMoveWithSourceRemainingKeepsEntryUntilCleanupResolves() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let cleanedUp = XCTestExpectation(description: "Cleanup ran")
		provider.responses.cleanupMoveSource = { _ in
			cleanedUp.fulfill()
			return .resolved
		}
		let generation = createMoveLeftoverLockGeneration(provider: provider)
		let adapter = createAdapter(provider: provider, moveLeftoverLock: generation)

		_ = try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "b")
		await adapter.awaitWorkflows()
		await fulfillment(of: [cleanedUp], timeout: 120.0)
		// Queues behind the scheduled cleanup, which still holds the mutex.
		let outcome = await generation.lock.cleanUp()
		XCTAssertEqual(.noEntries, outcome)
		XCTAssertEqual(["addEntry", "removeEntry"], moveLeftoverLockManagerMock.calls)
	}

	func testFolderRenameProceedsOnceCleanupResolves() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		let item = try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "b")
		await adapter.awaitWorkflows()
		XCTAssertEqual("b", item?.filename)
		XCTAssertEqual(["cleanupMoveSource", "moveFolder /a /b"], provider.calls)
	}

	func testFolderRenameIsRefusedWhileCleanupStaysUnresolved() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "b")) { error in
			XCTAssertEqual(NSCocoaErrorDomain, (error as NSError).domain)
			XCTAssertEqual(CocoaError.Code.fileWriteNoPermission.rawValue, (error as NSError).code)
			XCTAssertEqual(MoveLeftoverLockError.folderMoveLocked(name: "a").localizedDescription, error.localizedDescription)
		}
		XCTAssertEqual("a", metadataManagerMock.cachedMetadata[2]?.name)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		XCTAssertEqual(["cleanupMoveSource"], provider.calls)
	}

	func testFileRenameIsNeverPaused() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		metadataManagerMock.cachedMetadata[2] = ItemMetadata(id: 2, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		_ = try await adapter.renameItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), toName: "b.txt")
		await adapter.awaitWorkflows()
		XCTAssertEqual(["moveFile /a.txt /b.txt"], provider.calls)
	}

	func testFolderMoveIntoOwnSubfolderIsRefused() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "sub", type: .folder, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let adapter = createAdapter(provider: VaultProviderMock())

		await XCTAssertThrowsAsyncError(try await adapter.reparentItem(withIdentifier: folderIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3))) { error in
			XCTAssertEqual(NSCocoaErrorDomain, (error as NSError).domain)
			XCTAssertEqual(CocoaError.Code.fileWriteNoPermission.rawValue, (error as NSError).code)
		}
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, metadataManagerMock.cachedMetadata[2]?.parentID)
		XCTAssertEqual(CloudPath("/a"), try metadataManagerMock.getCloudPath(for: 2))
		XCTAssert(reparentTaskManagerMock.reparentTasks.isEmpty)
	}

	func testFolderMoveIntoSiblingWithSharedPrefixIsAllowed() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "ab", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let provider = VaultProviderMock()
		let adapter = createAdapter(provider: provider)

		_ = try await adapter.reparentItem(withIdentifier: folderIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3))
		await adapter.awaitWorkflows()
		XCTAssertEqual(["moveFolder /a /ab/a"], provider.calls)
	}

	func testFolderRenamesWaitingOnCleanupKeepSubmissionOrder() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		moveLeftoverLockManagerMock.seedEntry()
		let heldCleanup = HeldCleanup()
		let generation = createMoveLeftoverLockGeneration(provider: heldCleanup.provider)
		generation.lock.scheduleCleanUp()
		await fulfillment(of: [heldCleanup.started], timeout: 120.0)
		let adapter = createAdapter(provider: heldCleanup.provider, moveLeftoverLock: generation)
		let completedNames = OSAllocatedUnfairLock(initialState: [String]())

		await withCheckedContinuation { continuation in
			DispatchQueue.global().async {
				adapter.renameItem(withIdentifier: folderIdentifier, toName: "b") { item, _ in
					let name = item?.filename ?? "error"
					completedNames.withLock { $0.append(name) }
				}
				adapter.renameItem(withIdentifier: folderIdentifier, toName: "c") { item, _ in
					let name = item?.filename ?? "error"
					completedNames.withLock { $0.append(name) }
				}
				continuation.resume()
			}
		}
		await drainMainQueue()
		XCTAssert(completedNames.withLock { $0 }.isEmpty)
		heldCleanup.release()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["b", "c"], completedNames.withLock { $0 })
		XCTAssertEqual(["moveFolder /a /b", "moveFolder /b /c"], heldCleanup.provider.calls.filter { $0.hasPrefix("moveFolder") })
	}

	/// The entries clear before the first rename's admission task can run, so only an admission reserved in `submit` keeps the second rename waiting.
	func testAdmissionIsReservedBeforeItsTaskStarts() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		moveLeftoverLockManagerMock.seedEntry()
		let heldCleanup = HeldCleanup()
		let generation = createMoveLeftoverLockGeneration(provider: heldCleanup.provider)
		generation.lock.scheduleCleanUp()
		await fulfillment(of: [heldCleanup.started], timeout: 120.0)
		let adapter = createAdapter(provider: heldCleanup.provider, moveLeftoverLock: generation)
		let lockManager = try XCTUnwrap(moveLeftoverLockManagerMock)
		let completedNames = OSAllocatedUnfairLock(initialState: [String]())

		// Enqueued in one main-actor turn, so the main queue runs the first submission, the clear and the second submission before the first admission task.
		await MainActor.run {
			adapter.renameItem(withIdentifier: folderIdentifier, toName: "b") { item, _ in
				let name = item?.filename ?? "error"
				completedNames.withLock { $0.append(name) }
			}
			DispatchQueue.main.async {
				lockManager.clearEntries()
			}
			adapter.renameItem(withIdentifier: folderIdentifier, toName: "c") { item, _ in
				let name = item?.filename ?? "error"
				completedNames.withLock { $0.append(name) }
			}
		}
		await drainMainQueue()
		XCTAssert(completedNames.withLock { $0 }.isEmpty)
		heldCleanup.release()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["b", "c"], completedNames.withLock { $0 })
	}

	func testFolderRenameWaitsBehindPendingAdmissionAfterEntriesClear() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		moveLeftoverLockManagerMock.seedEntry()
		let heldCleanup = HeldCleanup()
		let generation = createMoveLeftoverLockGeneration(provider: heldCleanup.provider)
		generation.lock.scheduleCleanUp()
		await fulfillment(of: [heldCleanup.started], timeout: 120.0)
		let adapter = createAdapter(provider: heldCleanup.provider, moveLeftoverLock: generation)
		let completedNames = OSAllocatedUnfairLock(initialState: [String]())

		adapter.renameItem(withIdentifier: folderIdentifier, toName: "b") { item, _ in
			let name = item?.filename ?? "error"
			completedNames.withLock { $0.append(name) }
		}
		await drainMainQueue()
		moveLeftoverLockManagerMock.clearEntries()
		adapter.renameItem(withIdentifier: folderIdentifier, toName: "c") { item, _ in
			let name = item?.filename ?? "error"
			completedNames.withLock { $0.append(name) }
		}
		await drainMainQueue()
		XCTAssert(completedNames.withLock { $0 }.isEmpty)
		heldCleanup.release()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["b", "c"], completedNames.withLock { $0 })
	}

	func testThrowingLocalMoveReleasesItsAdmission() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "taken", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		let generation = createMoveLeftoverLockGeneration(provider: provider)
		let adapter = createAdapter(provider: provider, moveLeftoverLock: generation)

		await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "taken")) { error in
			XCTAssertEqual(NSFileProviderErrorDomain, (error as NSError).domain)
			XCTAssertEqual(NSFileProviderError.filenameCollision.rawValue, (error as NSError).code)
		}
		moveLeftoverLockManagerMock.seedEntry()
		_ = try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "b")
		await adapter.awaitWorkflows()
		await assertFinishes {
			try await generation.lock.drainForMaintenance {}
		}
	}

	/// A provider whose first cleanup holds the vault's mutex until `release()`.
	private final class HeldCleanup: Sendable {
		let provider = VaultProviderMock()
		let started = XCTestExpectation(description: "Cleanup started")
		private let releaseSignal = OneShotSignal<Void>()

		init() {
			let isFirstCleanup = OSAllocatedUnfairLock(initialState: true)
			let started = started
			let releaseSignal = releaseSignal
			provider.responses.cleanupMoveSource = { _ in
				if isFirstCleanup.withLock({ isFirst in
					defer { isFirst = false }
					return isFirst
				}) {
					started.fulfill()
					try await releaseSignal.value
				}
				return .resolved
			}
		}

		func release() {
			releaseSignal.fulfill(())
		}
	}

	/// Lets the submissions already on the main queue run, without waiting for the tasks they start.
	private func drainMainQueue() async {
		await withCheckedContinuation { continuation in
			DispatchQueue.main.async {
				continuation.resume()
			}
		}
	}

	private func cacheFolder(named name: String) throws -> NSFileProviderItemIdentifier {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		metadataManagerMock.cachedMetadata[2] = ItemMetadata(id: 2, name: name, type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)
	}

	func testFailedMoveReleasesItsTaskRecord() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let folderID: Int64 = 2
		metadataManagerMock.cachedMetadata[folderID] = ItemMetadata(id: folderID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let heldMove = HeldMove(failingWith: CloudProviderError.noInternetConnection)
		let adapter = createAdapter(provider: heldMove.provider)

		_ = try await adapter.reparentItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID), toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID))
		await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
		XCTAssertNotNil(reparentTaskManagerMock.reparentTasks[fileID])
		heldMove.letMoveFinish.yield()
		await adapter.awaitWorkflows()

		XCTAssertNil(reparentTaskManagerMock.reparentTasks[fileID])
		XCTAssertEqual([fileID], reparentTaskManagerMock.finishMoveReceivedInvocations.map { $0.correspondingItem })
		XCTAssertEqual([[.rootContainer, NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
	}

	func testCommittedFolderMoveFailureRelistsBothFolders() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		let targetID: Int64 = 3
		metadataManagerMock.cachedMetadata[targetID] = ItemMetadata(id: targetID, name: "Target", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.noInternetConnection
		}
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		_ = try await adapter.reparentItem(withIdentifier: folderIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetID))
		await adapter.awaitWorkflows()

		XCTAssertEqual([2], reparentTaskManagerMock.finishMoveReceivedInvocations.map { $0.correspondingItem })
		XCTAssertEqual([[.rootContainer, NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testFailedMoveKeepsTaskRecordOfLaterMove() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let (firstMoveMayFail, failFirstMove) = AsyncStream<Void>.makeStream()
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { sourceCloudPath, _ in
			guard sourceCloudPath.lastPathComponent == "a.txt" else {
				return
			}
			for await _ in firstMoveMayFail {
				break
			}
			throw CloudProviderError.noInternetConnection
		}
		let adapter = createAdapter(provider: provider)
		let fileIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID)

		_ = try await adapter.renameItem(withIdentifier: fileIdentifier, toName: "b.txt")
		_ = try await adapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt")
		failFirstMove.yield()
		await adapter.awaitWorkflows()

		// The failed move found its record replaced, so only the later move's own outcome released it. The folders were still listed again.
		XCTAssertEqual(["b.txt", "c.txt"], reparentTaskManagerMock.finishMoveReceivedInvocations.map { $0.targetCloudPath.lastPathComponent })
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[fileID])
		XCTAssertEqual("c.txt", reparentTaskManagerMock.associatedItemMetadata[fileID]?.name)
		XCTAssertEqual([[.rootContainer, .rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testMoveRefusedForTakenTargetPutsItemBack() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let folderID: Int64 = 2
		metadataManagerMock.cachedMetadata[folderID] = ItemMetadata(id: folderID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let moves = OSAllocatedUnfairLock(initialState: [String]())
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { sourceCloudPath, targetCloudPath in
			moves.withLock { $0.append("\(sourceCloudPath.path) -> \(targetCloudPath.path)") }
			throw CloudProviderError.itemAlreadyExists
		}
		let adapter = createAdapter(provider: provider)

		_ = try await adapter.reparentItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID), toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID))
		await adapter.awaitWorkflows()

		XCTAssertEqual(["/a.txt -> /Folder/a.txt"], moves.withLock { $0 })
		let restoredMetadata = try XCTUnwrap(metadataManagerMock.cachedMetadata[fileID])
		XCTAssertEqual("a.txt", restoredMetadata.name)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, restoredMetadata.parentID)
		XCTAssertEqual(.isUploaded, restoredMetadata.statusCode)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[fileID])
		XCTAssertEqual([.rootContainer], fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map { $0.parentItemIdentifier })
		XCTAssertEqual([[NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testSucceededMoveKeepsItemAtItsTarget() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { _, _ in }
		let adapter = createAdapter(provider: provider)

		_ = try await adapter.renameItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID), toName: "b.txt")
		await adapter.awaitWorkflows()

		let signalledItems = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.compactMap { $0 as? FileProviderItem }
		XCTAssertEqual([NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID)], signalledItems.map(\.itemIdentifier))
		XCTAssertEqual(["b.txt"], signalledItems.map(\.metadata.name))
		XCTAssertEqual([.isUploaded], signalledItems.map(\.metadata.statusCode))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForAlsoNotifyingCalled)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.requestRelistOfCalled)
	}

	func testSucceededMoveAcrossFoldersAlsoUpdatesTheSourceReader() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let folderID: Int64 = 2
		metadataManagerMock.cachedMetadata[folderID] = ItemMetadata(id: folderID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { _, _ in }
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		let adapter = createAdapter(provider: provider, notificator: notificator)
		// Stands in for a download that finished before the move was admitted and signalled the item at its source afterwards. The source reader has read the item there.
		let initialAnchor = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: FileProviderItem(metadata: ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test))
		guard case let .changes(_, sourceReaderAnchor) = notificator.containerChanges(for: .rootContainer, since: initialAnchor, listingAnchor: nil, limit: nil) else {
			return XCTFail("The source reader's anchor expired")
		}

		_ = try await adapter.reparentItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID), toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID))
		await adapter.awaitWorkflows()

		guard case let .changes(items, _) = notificator.containerChanges(for: .rootContainer, since: sourceReaderAnchor, listingAnchor: nil, limit: nil) else {
			return XCTFail("The source reader's anchor expired")
		}
		XCTAssertEqual([folderID], items.compactMap { ($0 as? FileProviderItem)?.metadata.parentID })
	}

	func testSucceededMoveAcrossFoldersTellsItsSourceEvenWhenALaterMoveOwnsTheItem() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let firstFolderID: Int64 = 2
		let secondFolderID: Int64 = 4
		metadataManagerMock.cachedMetadata[firstFolderID] = ItemMetadata(id: firstFolderID, name: "First", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[secondFolderID] = ItemMetadata(id: secondFolderID, name: "Second", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let (firstMoveMaySucceed, letFirstMoveSucceed) = AsyncStream<Void>.makeStream()
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { sourceCloudPath, _ in
			guard sourceCloudPath == CloudPath("/a.txt") else {
				return
			}
			for await _ in firstMoveMaySucceed {
				break
			}
		}
		let adapter = createAdapter(provider: provider)
		let fileIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID)
		let firstFolderIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: firstFolderID)

		_ = try await adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: firstFolderIdentifier)
		_ = try await adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: secondFolderID))
		letFirstMoveSucceed.yield()
		await adapter.awaitWorkflows()

		XCTAssertEqual([[.rootContainer], [firstFolderIdentifier]], fileProviderItemUpdateDelegateMock.signalUpdateForAlsoNotifyingReceivedInvocations.map(\.extraContainers))
	}

	func testMoveOnlyRelistsItsSourceWhileItsItemIsBeingDeleted() async throws {
		let deletedFiles = try await deleteItemWhileItsMoveIsPending(refusingTheMove: false) { adapter, fileIdentifier in
			_ = try await adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))
		}

		XCTAssertEqual(["/Folder/a.txt"], deletedFiles)
		XCTAssertEqual([3], reparentTaskManagerMock.finishMoveReceivedInvocations.map(\.correspondingItem))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForAlsoNotifyingCalled)
		XCTAssertEqual([[.rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testRenameOnlyRelistsItsFolderWhileItsItemIsBeingDeleted() async throws {
		let deletedFiles = try await deleteItemWhileItsMoveIsPending(refusingTheMove: false) { adapter, fileIdentifier in
			_ = try await adapter.renameItem(withIdentifier: fileIdentifier, toName: "b.txt")
		}

		XCTAssertEqual(["/b.txt"], deletedFiles)
		XCTAssertEqual([3], reparentTaskManagerMock.finishMoveReceivedInvocations.map(\.correspondingItem))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForCalled)
		XCTAssertEqual([[.rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testRefusedMoveFailsTheDeletionAndShowsTheItemAtItsSourceWhileItIsBeingDeleted() async throws {
		let deletedFiles = try await deleteItemWhileItsMoveIsPending(refusingTheMove: true) { adapter, fileIdentifier in
			_ = try await adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))
		}

		let restoredMetadata = try XCTUnwrap(reparentTaskManagerMock.associatedItemMetadata[3])
		XCTAssertEqual("a.txt", restoredMetadata.name, "The refused move must have put the item back")
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, restoredMetadata.parentID)
		XCTAssert(deletedFiles.isEmpty, "The deletion must not delete at the target")
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty)
		XCTAssertNil(deletionTaskManagerMock.deletionTasks[3])
		XCTAssertEqual([NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)], fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map(\.itemIdentifier))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.signalUpdateForAlsoNotifyingCalled)
		XCTAssertEqual([[.rootContainer], [NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	/// Seeds the file 3 named a.txt next to the folder 2 named Folder in the root, moves the file with `move`, deletes it while the move is pending, then lets the move finish. Returns the paths of the deleted files.
	private func deleteItemWhileItsMoveIsPending(refusingTheMove: Bool, move: (FileProviderAdapter, NSFileProviderItemIdentifier) async throws -> Void) async throws -> [String] {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		metadataManagerMock.cachedMetadata[2] = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let (moveMayFinish, letMoveFinish) = AsyncStream<Void>.makeStream()
		let moveStarted = XCTestExpectation(description: "Move started")
		let provider = CloudProviderErrorMock()
		provider.moveFileResponse = { _, _ in
			moveStarted.fulfill()
			for await _ in moveMayFinish {
				break
			}
			if refusingTheMove {
				throw CloudProviderError.invalidPath
			}
		}
		let deletedFiles = OSAllocatedUnfairLock(initialState: [String]())
		provider.deleteFileResponse = { cloudPath in
			deletedFiles.withLock { $0.append(cloudPath.path) }
		}
		let adapter = createAdapter(provider: provider)
		let fileIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)

		try await move(adapter, fileIdentifier)
		await fulfillment(of: [moveStarted], timeout: 120.0)
		try await adapter.deleteItem(withIdentifier: fileIdentifier)
		XCTAssertNotNil(deletionTaskManagerMock.deletionTasks[3], "The deletion must be pending when the move finishes")
		letMoveFinish.yield()
		await adapter.awaitWorkflows()
		return deletedFiles.withLock { $0 }
	}

	func testMoveIntoPendingDeleteFolderIsRefused() async throws {
		let folderIdentifier = try cacheFolder(named: "Folder")
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Folder"))
		let fileMetadata = ItemMetadata(id: 3, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		metadataManagerMock.cachedMetadata[3] = fileMetadata

		await XCTAssertThrowsAsyncError(try await adapter.reparentItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3), toParentItemWithIdentifier: folderIdentifier)) { error in
			guard case FileProviderAdapterError.parentFolderNotFound = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, fileMetadata.parentID)
		XCTAssert(reparentTaskManagerMock.reparentTasks.isEmpty)
	}

	func testAdmitMoveFailureLeavesItemUnmoved() async throws {
		let fileMetadata = ItemMetadata(id: 3, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		_ = try cacheFolder(named: "Folder")
		metadataManagerMock.cachedMetadata[3] = fileMetadata
		reparentTaskManagerMock.admitMoveThrowableError = CloudTaskTestError.correctPassthrough

		await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3), toName: "b.txt"))

		XCTAssertEqual("a.txt", fileMetadata.name)
		XCTAssertEqual(.isUploaded, fileMetadata.statusCode)
		XCTAssert(reparentTaskManagerMock.reparentTasks.isEmpty)
		XCTAssertNil(metadataManagerMock.persistedSnapshots[3], "Wrote the row of the refused move")
	}

	func testValidateItemName() throws {
		try adapter.validateItemName("Foo.pages")
		try adapter.validateItemName("Foo..pages")
		try adapter.validateItemName("Foo Bar.pages")
		try adapter.validateItemName("Foo")
		try adapter.validateItemName(".foo")
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Foo."), localizedDescription: ItemNameValidatorError.nameEndsWithPeriod.localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Foo "), localizedDescription: ItemNameValidatorError.nameEndsWithSpace.localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo\\o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter("\\").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo/o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter("/").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo:o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter(":").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo*o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter("*").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo?o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter("?").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo\"o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter("\"").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo<o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter("<").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo>o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter(">").localizedDescription)
		try assertThrowsInvalidNameCocoaError(adapter.validateItemName("Fo|o"), localizedDescription: ItemNameValidatorError.nameContainsIllegalCharacter("|").localizedDescription)
	}

	private func assertThrowsInvalidNameCocoaError(_ expression: @autoclosure () throws -> Void, localizedDescription: String) {
		let expectedError = CocoaError(.fileWriteInvalidFileName, userInfo: [
			NSLocalizedDescriptionKey: localizedDescription,
			NSLocalizedFailureReasonErrorKey: ""
		])
		XCTAssertThrowsError(try expression()) { error in
			XCTAssertEqual(expectedError, error as? CocoaError)
		}
	}
}
