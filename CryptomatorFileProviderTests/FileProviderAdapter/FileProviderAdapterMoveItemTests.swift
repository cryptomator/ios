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
	private let dependencyFactory = WorkflowDependencyFactory()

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

	/// Holds every file move at the provider until `letMoveFinish` yields or ends, so that a test sees the pending record however the workflow and the test interleave.
	private struct HeldMove {
		let provider = CloudProviderErrorMock()
		let moveStarted = XCTestExpectation(description: "Move started")
		let letMoveFinish: AsyncStream<Void>.Continuation
		private let recordedMoves = OSAllocatedUnfairLock(initialState: [String]())

		/// The moves that the cloud was asked for.
		var moves: [String] {
			return recordedMoves.withLock { $0 }
		}

		/// - Parameter error: Fails the first move.
		init(failingWith error: Error? = nil) {
			let (moveMayFinish, letMoveFinish) = AsyncStream<Void>.makeStream()
			self.letMoveFinish = letMoveFinish
			let moveStarted = moveStarted
			let recordedMoves = recordedMoves
			moveStarted.assertForOverFulfill = false
			provider.moveFileResponse = { sourceCloudPath, targetCloudPath in
				let isFirstMove = recordedMoves.withLock { moves in
					moves.append("\(sourceCloudPath.path) -> \(targetCloudPath.path)")
					return moves.count == 1
				}
				moveStarted.fulfill()
				for await _ in moveMayFinish {
					break
				}
				if isFirstMove, let error = error {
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
		let otherFolderIdentifier = cacheItem(withID: 3, named: "other", type: .folder)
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
			adapter.renameItem(withIdentifier: otherFolderIdentifier, toName: "c") { item, _ in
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
		let otherFolderIdentifier = cacheItem(withID: 3, named: "other", type: .folder)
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
		adapter.renameItem(withIdentifier: otherFolderIdentifier, toName: "c") { item, _ in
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

	private func cacheFolder(named name: String) throws -> NSFileProviderItemIdentifier {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		metadataManagerMock.cachedMetadata[2] = ItemMetadata(id: 2, name: name, type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)
	}

	private func cacheItem(withID id: Int64, named name: String, type: CloudItemType, parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue) -> NSFileProviderItemIdentifier {
		metadataManagerMock.cachedMetadata[id] = ItemMetadata(id: id, name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: id)
	}

	func testFailedMoveReleasesItsTaskRecord() async throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let folderID: Int64 = 2
		metadataManagerMock.cachedMetadata[folderID] = ItemMetadata(id: folderID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let heldMove = HeldMove(failingWith: CloudProviderError.noInternetConnection)
		let lookups = OSAllocatedUnfairLock(initialState: [String]())
		heldMove.provider.fetchItemMetadataResponse = { cloudPath in
			lookups.withLock { $0.append(cloudPath.path) }
			throw CloudProviderError.itemNotFound
		}
		let adapter = createAdapter(provider: heldMove.provider)

		_ = try await adapter.reparentItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID), toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: folderID))
		await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
		XCTAssertNotNil(reparentTaskManagerMock.reparentTasks[fileID])
		heldMove.letMoveFinish.yield()
		await adapter.awaitWorkflows()

		XCTAssertNil(reparentTaskManagerMock.reparentTasks[fileID])
		XCTAssertEqual(["/a.txt", "/Folder/a.txt"], lookups.withLock { $0 })
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, metadataManagerMock.cachedMetadata[fileID]?.parentID)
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
		let lookups = OSAllocatedUnfairLock(initialState: [String]())
		provider.responses.fetchItemMetadata = { cloudPath in
			lookups.withLock { $0.append(cloudPath.path) }
			throw CloudProviderError.itemNotFound
		}
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		_ = try await adapter.reparentItem(withIdentifier: folderIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetID))
		await adapter.awaitWorkflows()

		XCTAssertEqual(["/Target/a"], lookups.withLock { $0 })
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, metadataManagerMock.cachedMetadata[2]?.parentID)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		XCTAssertEqual([[.rootContainer, NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetID)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testLaterMoveStartsFromTheOutcomeOfAFailedOne() async throws {
		let heldMove = HeldMove(failingWith: CloudProviderError.noInternetConnection)
		let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		let results = MoveResults()

		adapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt", completionHandler: results.handler)
		await drainMainQueue()
		XCTAssertEqual([], results.all, "The later move has to wait")
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["/a.txt -> /b.txt", "/a.txt -> /c.txt"], heldMove.moves)
		XCTAssertEqual(["c.txt"], results.all)
		XCTAssertEqual(["c.txt"], reparentTaskManagerMock.finishMoveReceivedInvocations.map { $0.targetCloudPath.lastPathComponent })
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[3])
		XCTAssertEqual("c.txt", reparentTaskManagerMock.associatedItemMetadata[3]?.name)
		XCTAssertEqual([[.rootContainer, .rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testMoveRefusedForTakenTargetPutsItemBack() async throws {
		let (moves, folderIdentifier) = try await moveFileToATakenName(whoseSuffixIsTaken: true)

		XCTAssertEqual(2, moves.count)
		XCTAssertEqual("/a.txt -> /Folder/a.txt", moves.first)
		let restoredMetadata = try XCTUnwrap(metadataManagerMock.cachedMetadata[3])
		XCTAssertEqual("a.txt", restoredMetadata.name)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, restoredMetadata.parentID)
		XCTAssertEqual(.isUploaded, restoredMetadata.statusCode)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[3])
		XCTAssertEqual([.rootContainer], fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map { $0.parentItemIdentifier })
		XCTAssertEqual([[.rootContainer, folderIdentifier]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	func testMoveToATakenNameShowsTheItemUnderItsNameWithASuffix() async throws {
		let (moves, folderIdentifier) = try await moveFileToATakenName(whoseSuffixIsTaken: false)

		let signalledItem = try XCTUnwrap(fileProviderItemUpdateDelegateMock.signalUpdateForAlsoNotifyingReceivedInvocations.first?.item as? FileProviderItem)
		XCTAssertNotNil(signalledItem.filename.wholeMatch(of: /a \([0-9A-F]{5}\)\.txt/), signalledItem.filename)
		XCTAssertEqual(folderIdentifier, signalledItem.parentItemIdentifier)
		XCTAssertEqual(["/a.txt -> /Folder/a.txt", "/a.txt -> /Folder/\(signalledItem.filename)"], moves)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[3])
		XCTAssertEqual([[.rootContainer, folderIdentifier]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
	}

	/// Moves the file 3 named a.txt from the root into the folder 2 named Folder, where the cloud holds another file of its name. Returns the moves that the cloud was asked for.
	private func moveFileToATakenName(whoseSuffixIsTaken isSuffixTaken: Bool) async throws -> (moves: [String], folderIdentifier: NSFileProviderItemIdentifier) {
		let folderIdentifier = try cacheFolder(named: "Folder")
		metadataManagerMock.cachedMetadata[3] = ItemMetadata(id: 3, name: "a.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let moves = OSAllocatedUnfairLock(initialState: [String]())
		let provider = CloudProviderErrorMock()
		provider.reportFiles(from: Date(timeIntervalSince1970: 0))
		provider.moveFileResponse = { sourceCloudPath, targetCloudPath in
			moves.withLock { $0.append("\(sourceCloudPath.path) -> \(targetCloudPath.path)") }
			if isSuffixTaken || targetCloudPath == CloudPath("/Folder/a.txt") {
				throw CloudProviderError.itemAlreadyExists
			}
		}
		let adapter = createAdapter(provider: provider)

		_ = try await adapter.reparentItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3), toParentItemWithIdentifier: folderIdentifier)
		await adapter.awaitWorkflows()
		return (moves.withLock { $0 }, folderIdentifier)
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

	func testListingDuringARenameToATakenNameIsRepeatedOnceTheItemHasItsSuffix() async throws {
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = { $0.map { _ in nil } }
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let fileID: Int64 = 3
		metadataManagerMock.cachedMetadata[fileID] = ItemMetadata(id: fileID, name: "a.txt", type: .file, size: 42, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let moveStarted = XCTestExpectation(description: "Move started")
		let (moveMayFinish, letMoveFinish) = AsyncStream<Void>.makeStream()
		let provider = CloudProviderErrorMock()
		provider.reportFiles(from: Date(timeIntervalSince1970: 0))
		provider.moveFileResponse = { _, targetCloudPath in
			guard targetCloudPath == CloudPath("/b.txt") else {
				return
			}
			moveStarted.fulfill()
			for await _ in moveMayFinish {
				break
			}
			throw CloudProviderError.itemAlreadyExists
		}
		provider.fetchItemListResponse = { _, _ in
			CloudItemList(items: ["a.txt", "b.txt"].map { CloudItemMetadata(name: $0, cloudPath: CloudPath("/\($0)"), itemType: .file, lastModifiedDate: nil, size: 7) })
		}
		let adapter = createAdapter(provider: provider)

		_ = try await adapter.renameItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: fileID), toName: "b.txt")
		await fulfillment(of: [moveStarted], timeout: 120.0)
		let itemList = try await adapter.enumerateItems(for: .rootContainer, withPageToken: nil)

		XCTAssertEqual([fileID], itemList.items.map(\.metadata.id))
		XCTAssertEqual([42], itemList.items.map(\.metadata.size))
		XCTAssertFalse(fileProviderItemUpdateDelegateMock.requestRelistOfCalled)

		letMoveFinish.yield()
		await adapter.awaitWorkflows()

		let renamedMetadata = try XCTUnwrap(metadataManagerMock.cachedMetadata[fileID])
		XCTAssertNotNil(renamedMetadata.name.wholeMatch(of: /b \([0-9A-F]{5}\)\.txt/), renamedMetadata.name)
		XCTAssertEqual([[.rootContainer, .rootContainer]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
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

	func testMovesAcrossFoldersInARowEachTellTheirSource() async throws {
		let firstFolderIdentifier = try cacheFolder(named: "First")
		let secondFolderIdentifier = cacheItem(withID: 4, named: "Second", type: .folder)
		let fileIdentifier = cacheItem(withID: 3, named: "a.txt", type: .file)
		let heldMove = HeldMove()
		let adapter = createAdapter(provider: heldMove.provider)
		let results = MoveResults()

		_ = try await adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: firstFolderIdentifier)
		adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: secondFolderIdentifier, newName: nil, completionHandler: results.handler)
		await drainMainQueue()
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["/a.txt -> /First/a.txt", "/First/a.txt -> /Second/a.txt"], heldMove.moves)
		XCTAssertEqual(["a.txt"], results.all)
		XCTAssertEqual([[.rootContainer], [firstFolderIdentifier]], fileProviderItemUpdateDelegateMock.signalUpdateForAlsoNotifyingReceivedInvocations.map(\.extraContainers))
	}

	// MARK: - Waiting Moves

	/// Seeds the file 3 in the root and renames it. Returns once the cloud got the move, which it holds.
	private func startMove(of name: String, to newName: String, at heldMove: HeldMove) async throws -> (adapter: FileProviderAdapter, fileIdentifier: NSFileProviderItemIdentifier) {
		_ = try cacheFolder(named: "Folder")
		let fileIdentifier = cacheItem(withID: 3, named: name, type: .file)
		let adapter = createAdapter(provider: heldMove.provider, dependencyFactory: dependencyFactory)
		_ = try await adapter.renameItem(withIdentifier: fileIdentifier, toName: newName)
		await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
		return (adapter, fileIdentifier)
	}

	func testUndoOfARefusedMoveSucceedsWithoutARequest() async throws {
		let heldMove = HeldMove(failingWith: CloudProviderError.invalidPath)
		let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		let results = MoveResults()

		adapter.renameItem(withIdentifier: fileIdentifier, toName: "a.txt", completionHandler: results.handler)
		adapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt", completionHandler: results.handler)
		await drainMainQueue()
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["a.txt", "c.txt"], results.all)
		XCTAssertEqual(["/a.txt -> /b.txt", "/a.txt -> /c.txt"], heldMove.moves)
		XCTAssert(dependencyFactory.holdsNoLocks)
	}

	func testSameRenameRequestedTwiceIsSentOnce() async throws {
		let heldMove = HeldMove()
		let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		let results = MoveResults()

		adapter.renameItem(withIdentifier: fileIdentifier, toName: "b.txt", completionHandler: results.handler)
		await drainMainQueue()
		XCTAssertEqual([], results.all, "The first rename can still fail")
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["b.txt"], results.all)
		XCTAssertEqual(["/a.txt -> /b.txt"], heldMove.moves)
		XCTAssert(dependencyFactory.holdsNoLocks)
	}

	func testWaitingMoveThatIsRefusedLetsTheNextOneRun() async throws {
		let heldMove = HeldMove()
		let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		let results = MoveResults()

		adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), newName: nil, completionHandler: results.handler)
		adapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt", completionHandler: results.handler)
		await drainMainQueue()
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[2]), cloudPath: CloudPath("/Folder"))
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()

		XCTAssertEqual([MoveResults.describe(FileProviderAdapterError.parentFolderNotFound), "c.txt"], results.all)
		XCTAssertEqual(["/a.txt -> /b.txt", "/b.txt -> /c.txt"], heldMove.moves)
		XCTAssert(dependencyFactory.holdsNoLocks)
	}

	func testVisiblyTakenNameIsRefusedWhileAnEarlierMoveRuns() async throws {
		let heldMove = HeldMove()
		let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		_ = cacheItem(withID: 4, named: "taken.txt", type: .file)

		await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: fileIdentifier, toName: "taken.txt")) { error in
			XCTAssertEqual(NSFileProviderError.filenameCollision.rawValue, (error as NSError).code)
		}

		XCTAssertNotNil(reparentTaskManagerMock.reparentTasks[3], "The earlier move must still run")
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()
		XCTAssertEqual(["/a.txt -> /b.txt"], heldMove.moves)
	}

	func testWaitingRenameStaysInTheFolderThatTheItemShowedAtTheRequest() async throws {
		let folderIdentifier = try cacheFolder(named: "Folder")
		let fileIdentifier = cacheItem(withID: 3, named: "a.txt", type: .file)
		let heldMove = HeldMove(failingWith: CloudProviderError.invalidPath)
		let adapter = createAdapter(provider: heldMove.provider)
		let results = MoveResults()

		_ = try await adapter.reparentItem(withIdentifier: fileIdentifier, toParentItemWithIdentifier: folderIdentifier)
		adapter.renameItem(withIdentifier: fileIdentifier, toName: "b.txt", completionHandler: results.handler)
		await drainMainQueue()
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["/a.txt -> /Folder/a.txt", "/a.txt -> /Folder/b.txt"], heldMove.moves)
		XCTAssertEqual(["b.txt"], results.all)
	}

	func testItemThatIsDeletedWhileItsMoveWaitsIsNotMoved() async throws {
		let heldMove = HeldMove()
		let deletedFiles = OSAllocatedUnfairLock(initialState: [String]())
		heldMove.provider.deleteFileResponse = { cloudPath in
			deletedFiles.withLock { $0.append(cloudPath.path) }
		}
		let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		let results = MoveResults()

		adapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt", completionHandler: results.handler)
		try await adapter.deleteItem(withIdentifier: fileIdentifier)
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()

		XCTAssertEqual([MoveResults.describe(NSFileProviderError(.noSuchItem))], results.all)
		XCTAssertEqual(["/a.txt -> /b.txt"], heldMove.moves)
		XCTAssertEqual(["/b.txt"], deletedFiles.withLock { $0 })
		XCTAssert(dependencyFactory.holdsNoLocks)
	}

	/// The cloud holds another file under the name that the first move was refused for.
	func testWaitingMoveSettlesTheRecordThatAFailedWriteLeft() async throws {
		for (recovers, failsLookup) in [(true, false), (true, true), (false, false)] {
			let heldMove = HeldMove(failingWith: CloudProviderError.invalidPath)
			let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
			let reparentTaskManagerMock = try XCTUnwrap(reparentTaskManagerMock)
			reparentTaskManagerMock.restoreItemThrowableError = CloudTaskTestError.correctPassthrough
			heldMove.provider.fetchItemMetadataResponse = { cloudPath in
				if recovers {
					reparentTaskManagerMock.restoreItemThrowableError = nil
				}
				if failsLookup {
					throw CloudProviderError.noInternetConnection
				}
				return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: nil)
			}
			let results = MoveResults()

			adapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt", completionHandler: results.handler)
			await drainMainQueue()
			heldMove.letMoveFinish.finish()
			await adapter.awaitWorkflows()

			if recovers {
				XCTAssertEqual(["/a.txt -> /b.txt", "/a.txt -> /c.txt"], heldMove.moves, "Must not move the other file")
				XCTAssertEqual(["c.txt"], results.all)
				XCTAssertNil(reparentTaskManagerMock.reparentTasks[3])
			} else {
				XCTAssertEqual(["/a.txt -> /b.txt"], heldMove.moves, "Must not move the other file")
				XCTAssertEqual([MoveResults.describe(FileProviderAdapterError.unsettledMove)], results.all)
				XCTAssertEqual("/a.txt", reparentTaskManagerMock.reparentTasks[3]?.sourceCloudPath.path, "Tells where the file is")
			}
			XCTAssert(dependencyFactory.holdsNoLocks)
			reparentTaskManagerMock.restoreItemThrowableError = nil
			reparentTaskManagerMock.reparentTasks.removeAll()
		}
	}

	/// The cloud holds another file under the name that the first move was refused for.
	func testMoveSettlesTheRecordThatAFailedWriteLeftAlthoughNoMoveRuns() async throws {
		let heldMove = HeldMove(failingWith: CloudProviderError.invalidPath)
		heldMove.provider.reportFiles(from: Date(timeIntervalSince1970: 0))
		let (adapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		reparentTaskManagerMock.restoreItemThrowableError = CloudTaskTestError.correctPassthrough
		heldMove.letMoveFinish.finish()
		await adapter.awaitWorkflows()
		XCTAssertNotNil(reparentTaskManagerMock.reparentTasks[3])

		reparentTaskManagerMock.restoreItemThrowableError = nil
		_ = try await adapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt")
		await adapter.awaitWorkflows()

		XCTAssertEqual(["/a.txt -> /b.txt", "/a.txt -> /c.txt"], heldMove.moves, "Must not move the other file")
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[3])
	}

	func testMoveWaitsForTheWaitingMoveOfAnEvictedAdapter() async throws {
		let heldMove = HeldMove()
		let (evictedAdapter, fileIdentifier) = try await startMove(of: "a.txt", to: "b.txt", at: heldMove)
		let adapter = createAdapter(provider: heldMove.provider, dependencyFactory: dependencyFactory)
		let results = MoveResults()

		evictedAdapter.renameItem(withIdentifier: fileIdentifier, toName: "c.txt", completionHandler: results.handler)
		adapter.renameItem(withIdentifier: fileIdentifier, toName: "d.txt", completionHandler: results.handler)
		await drainMainQueue()
		XCTAssertEqual([], results.all)
		heldMove.letMoveFinish.finish()
		await evictedAdapter.awaitWorkflows()
		await adapter.awaitWorkflows()

		XCTAssertEqual(["c.txt", "d.txt"], results.all)
		XCTAssertEqual(["/a.txt -> /b.txt", "/b.txt -> /c.txt", "/c.txt -> /d.txt"], heldMove.moves)
		XCTAssert(dependencyFactory.holdsNoLocks)
	}

	func testWorkBelowAFolderWaitsForTheWaitingMoveOfTheFolder() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		let fileIdentifier = cacheItem(withID: 3, named: "x.txt", type: .file, parentID: 2)
		let heldMove = HeldFolderMove()
		let provider = heldMove.provider
		// The running move has written its entry, so a folder operation would need an admission by now.
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))
		let results = MoveResults()

		_ = try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "b")
		await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
		adapter.renameItem(withIdentifier: folderIdentifier, toName: "c", completionHandler: results.handler)
		try await adapter.deleteItem(withIdentifier: fileIdentifier)
		heldMove.letMoveFinish.fulfill(())
		await adapter.awaitWorkflows()

		XCTAssertEqual(["moveFolder /a /b", "moveFolder /b /c", "deleteFile /c/x.txt"], provider.calls)
		XCTAssertEqual(["c"], results.all)
	}

	func testWaitingFolderRenameNeedsItsAdmissionWhenTheEarlierOneLeavesAnEntry() async throws {
		for isResolved in [true, false] {
			let folderIdentifier = try cacheFolder(named: "a")
			let heldMove = HeldFolderMove(leavingAnEntry: true)
			let provider = heldMove.provider
			provider.responses.cleanupMoveSource = { _ in isResolved ? .resolved : .unresolved }
			moveLeftoverLockManagerMock.clearEntries()
			let adapter = createAdapter(provider: provider, dependencyFactory: dependencyFactory, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))
			let results = MoveResults()

			_ = try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "b")
			await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
			adapter.renameItem(withIdentifier: folderIdentifier, toName: "c", completionHandler: results.handler)
			await drainMainQueue()
			heldMove.letMoveFinish.fulfill(())
			await adapter.awaitWorkflows()

			let moves = provider.calls.filter { $0.hasPrefix("moveFolder") }
			if isResolved {
				XCTAssertEqual(["moveFolder /a /b", "moveFolder /b /c"], moves)
				XCTAssertEqual(["c"], results.all)
			} else {
				XCTAssertEqual(["moveFolder /a /b"], moves)
				XCTAssertEqual([MoveResults.describe(CocoaError(.fileWriteNoPermission))], results.all)
			}
			XCTAssert(dependencyFactory.holdsNoLocks)
		}
	}

	func testFolderRenameThatGotItsAdmissionAfterAnotherStartsFromTheOutcomeOfThatOne() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		moveLeftoverLockManagerMock.seedEntry()
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, targetCloudPath, _ in
			if targetCloudPath == CloudPath("/b") {
				throw CloudProviderError.invalidPath
			}
		}
		let adapter = createAdapter(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))
		let results = MoveResults()

		adapter.renameItem(withIdentifier: folderIdentifier, toName: "b", completionHandler: results.handler)
		adapter.renameItem(withIdentifier: folderIdentifier, toName: "c", completionHandler: results.handler)
		await adapter.awaitWorkflows()

		XCTAssertEqual(["b", "c"], results.all)
		XCTAssertEqual(["moveFolder /a /b", "moveFolder /a /c"], provider.calls.filter { $0.hasPrefix("moveFolder") })
	}

	/// The deletion asks for its admission first and gets it while the move already holds the locks of the folder.
	func testFolderThatIsDeletedWhileItsMoveWaitsForTheAdmissionIsNotMoved() async throws {
		let folderIdentifier = try cacheFolder(named: "a")
		let heldMove = HeldFolderMove(leavingAnEntry: true)
		let provider = heldMove.provider
		let cleanupStarted = XCTestExpectation(description: "Cleanup started")
		let letCleanupFinish = OneShotSignal<Void>()
		provider.responses.cleanupMoveSource = { _ in
			cleanupStarted.fulfill()
			try await letCleanupFinish.value
			return .resolved
		}
		let adapter = createAdapter(provider: provider, dependencyFactory: dependencyFactory, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))
		let results = MoveResults()
		let deletionAccepted = XCTestExpectation(description: "Deletion accepted")

		_ = try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "b")
		await fulfillment(of: [heldMove.moveStarted], timeout: 120.0)
		adapter.renameItem(withIdentifier: folderIdentifier, toName: "c", completionHandler: results.handler)
		adapter.deleteItem(withIdentifier: folderIdentifier) { error in
			XCTAssertNil(error)
			deletionAccepted.fulfill()
		}
		await drainMainQueue()
		heldMove.letMoveFinish.fulfill(())
		await fulfillment(of: [cleanupStarted], timeout: 120.0)
		XCTAssertNil(deletionTaskManagerMock.deletionTasks[2], "The deletion still waits for its admission")
		letCleanupFinish.fulfill(())
		await fulfillment(of: [deletionAccepted], timeout: 120.0)
		await adapter.awaitWorkflows()

		XCTAssertEqual([MoveResults.describe(NSFileProviderError(.noSuchItem))], results.all)
		XCTAssertEqual(["moveFolder /a /b", "deleteFolder /b"], provider.calls.filter { $0 != "cleanupMoveSource" })
		XCTAssert(dependencyFactory.holdsNoLocks)
	}

	/// Holds the move of a folder to /b until `letMoveFinish` is fulfilled.
	private struct HeldFolderMove {
		let provider = VaultProviderMock()
		let moveStarted = XCTestExpectation(description: "Move started")
		let letMoveFinish = OneShotSignal<Void>()

		init(leavingAnEntry leavesEntry: Bool = false) {
			let moveStarted = moveStarted
			let letMoveFinish = letMoveFinish
			provider.responses.moveFolder = { _, targetCloudPath, onCommit in
				try await onCommit(VaultProviderMock.receipt())
				guard targetCloudPath == CloudPath("/b") else {
					return
				}
				moveStarted.fulfill()
				try await letMoveFinish.value
				if leavesEntry {
					throw CloudProviderError.moveCompletedWithSourceRemaining
				}
			}
		}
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
		XCTAssertEqual([[.rootContainer, NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)], [NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)]], fileProviderItemUpdateDelegateMock.requestRelistOfReceivedInvocations)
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
		let adapter = createAdapter(provider: CloudProviderErrorMock(), dependencyFactory: dependencyFactory)

		await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3), toName: "b.txt"))

		XCTAssertEqual("a.txt", fileMetadata.name)
		XCTAssertEqual(.isUploaded, fileMetadata.statusCode)
		XCTAssert(reparentTaskManagerMock.reparentTasks.isEmpty)
		XCTAssertNil(metadataManagerMock.persistedSnapshots[3], "Wrote the row of the refused move")
		XCTAssert(dependencyFactory.holdsNoLocks, "Whatever comes next for the item would wait forever")
	}

	func testMoveWhoseLocksCannotBeReadIsRefused() async throws {
		let folderIdentifier = try cacheFolder(named: "Folder")
		metadataManagerMock.getLockScopeThrowableError = CloudTaskTestError.correctPassthrough

		await XCTAssertThrowsAsyncError(try await adapter.renameItem(withIdentifier: folderIdentifier, toName: "Renamed")) { error in
			XCTAssertEqual(.correctPassthrough, error as? CloudTaskTestError)
		}

		XCTAssertEqual("Folder", metadataManagerMock.cachedMetadata[2]?.name)
		XCTAssert(reparentTaskManagerMock.reparentTasks.isEmpty)
		XCTAssertNil(metadataManagerMock.persistedSnapshots[2], "Wrote the row of the refused move")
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

private extension FileProviderAdapter {
	func moveItemLocally(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier?, newName: String?) throws -> MoveItemLocallyResult {
		let itemMetadata = try getCachedMetadata(for: itemIdentifier)
		return try moveItemLocally(itemMetadata, to: getTargetPlace(of: itemMetadata, movedToParentItemWithIdentifier: parentItemIdentifier, newName: newName))
	}
}
