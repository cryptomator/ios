//
//  MetadataManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 26.06.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class MetadataManagerTests: XCTestCase {
	var manager: ItemMetadataDBManager!
	var deletionTaskManager: DeletionTaskDBManager!
	var reparentTaskManager: ReparentTaskDBManager!
	var inMemoryDB: DatabaseQueue!

	override func setUpWithError() throws {
		inMemoryDB = try DatabaseQueue()
		try DatabaseHelper.migrate(inMemoryDB)
		manager = ItemMetadataDBManager(database: inMemoryDB)
		deletionTaskManager = DeletionTaskDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "MetadataManagerTests"), storageFolder: StorageFolder(url: FileManager.default.temporaryDirectory))
		reparentTaskManager = ReparentTaskDBManager(database: inMemoryDB)
	}

	func testCacheMetadataForFile() throws {
		let cloudPath = CloudPath("/TestFile")

		let itemMetadata = ItemMetadata(name: "TestFile", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		XCTAssertNil(itemMetadata.id)
		try manager.cacheMetadata(itemMetadata)
		XCTAssertNotNil(itemMetadata.id)
		guard let fetchedMetadata = try manager.getCachedMetadata(for: cloudPath) else {
			XCTFail("ItemMetadata not cached properly")
			return
		}
		XCTAssertEqual(itemMetadata, fetchedMetadata)
		XCTAssertNotNil(fetchedMetadata.id)
	}

	func testCacheMetadataForFolder() throws {
		let cloudPath = CloudPath("/Test Folder/")

		let itemMetadata = ItemMetadata(name: "Test Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		XCTAssertNil(itemMetadata.id)
		try manager.cacheMetadata(itemMetadata)
		guard let fetchedMetadata = try manager.getCachedMetadata(for: cloudPath) else {
			XCTFail("ItemMetadata not cached properly")
			return
		}
		XCTAssertEqual(itemMetadata, fetchedMetadata)
		XCTAssertNotNil(fetchedMetadata.id)
	}

	func testCacheMultipleEntries() throws {
		let fileCloudPath = CloudPath("/TestFile")
		let folderCloudPath = CloudPath("/TestFolder/")
		let itemMetadataForFile = ItemMetadata(name: "TestFile", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemMetadataForFolder = ItemMetadata(name: "TestFolder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		XCTAssertNil(itemMetadataForFile.id)
		XCTAssertNil(itemMetadataForFolder.id)
		let itemMetadataList = [itemMetadataForFile, itemMetadataForFolder]
		try manager.cacheMetadata(itemMetadataList)
		guard let fetchedMetadataForFile = try manager.getCachedMetadata(for: fileCloudPath) else {
			XCTFail("ItemMetadata not cached properly")
			return
		}
		XCTAssertEqual(itemMetadataForFile, fetchedMetadataForFile)
		XCTAssertNotNil(fetchedMetadataForFile.id)
		guard let fetchedMetadataForFolder = try manager.getCachedMetadata(for: folderCloudPath) else {
			XCTFail("ItemMetadata not cached properly")
			return
		}
		XCTAssertEqual(itemMetadataForFolder, fetchedMetadataForFolder)
		XCTAssertNotNil(fetchedMetadataForFolder.id)
	}

	func testGetPlaceholderItems() throws {
		let fileCloudPath = CloudPath("/Test File.txt")
		let folderCloudPath = CloudPath("/Test Folder/")
		let secondFolderCloudPath = CloudPath("/SecondFolder/")
		let placeholderItemMetadataForFile = ItemMetadata(name: "Test File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		let placeholderItemMetadataForFolder = ItemMetadata(name: "Test Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		let itemMetadataForFolder = ItemMetadata(name: "SecondFolder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		XCTAssertNil(placeholderItemMetadataForFile.id)
		XCTAssertNil(placeholderItemMetadataForFolder.id)
		XCTAssertNil(itemMetadataForFolder.id)
		try manager.cacheMetadata([placeholderItemMetadataForFile, placeholderItemMetadataForFolder, itemMetadataForFolder])
		let fetchedPlaceholderItems = try manager.getPlaceholderMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssertEqual(2, fetchedPlaceholderItems.count)
		XCTAssertEqual([placeholderItemMetadataForFile, placeholderItemMetadataForFolder], fetchedPlaceholderItems)
		XCTAssertNotNil(fetchedPlaceholderItems[0].id)
		XCTAssertNotNil(fetchedPlaceholderItems[1].id)
		XCTAssertNotEqual(fetchedPlaceholderItems[0].id, fetchedPlaceholderItems[1].id)
	}

	func testGetPlaceholderItemsIsEmptyForNoPlaceholderItemsUnderParent() throws {
		let fileCloudPath = CloudPath("/Test File.txt")
		let folderCloudPath = CloudPath("/Test Folder/")
		let secondFolderCloudPath = CloudPath("/Test Folder/SecondFolder/")
		let placeholderItemMetadataForFile = ItemMetadata(name: "Test File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let placeholderItemMetadataForFolder = ItemMetadata(name: "Test Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		XCTAssertNil(placeholderItemMetadataForFile.id)
		XCTAssertNil(placeholderItemMetadataForFolder.id)
		try manager.cacheMetadata([placeholderItemMetadataForFile, placeholderItemMetadataForFolder])
		XCTAssertNotNil(placeholderItemMetadataForFile.id)
		guard let testFolderId = placeholderItemMetadataForFolder.id else {
			XCTFail("Test Folder ID is nil")
			return
		}
		let itemMetadataForFolder = ItemMetadata(name: "SecondFolder", type: .folder, size: nil, parentID: testFolderId, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		XCTAssertNil(itemMetadataForFolder.id)
		try manager.cacheMetadata(itemMetadataForFolder)
		XCTAssertNotNil(itemMetadataForFolder.id)
		let fetchedPlaceholderItems = try manager.getPlaceholderMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssert(fetchedPlaceholderItems.isEmpty)
	}

	func testOverwriteMetadata() throws {
		let cloudPath = CloudPath("/TestFolder/")

		let itemMetadata = ItemMetadata(name: "TestFolder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)
		XCTAssertEqual(2, id)
		guard let fetchedItemMetadata = try manager.getCachedMetadata(for: id) else {
			XCTFail("Metadata not stored correctly")
			return
		}
		XCTAssertEqual(itemMetadata, fetchedItemMetadata)

		let fileCloudPath = CloudPath("/Existing File.txt")
		let itemMetadataForFile = ItemMetadata(name: "Existing File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadataForFile)
		let secondItemID = try XCTUnwrap(itemMetadataForFile.id)
		XCTAssertEqual(3, secondItemID)

		let changedItemMetadataAtSameRemoteURL = ItemMetadata(name: "TestFolder", type: .folder, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(changedItemMetadataAtSameRemoteURL)
		let changedItemID = try XCTUnwrap(changedItemMetadataAtSameRemoteURL.id)
		XCTAssertEqual(2, changedItemID)

		XCTAssertEqual(id, changedItemMetadataAtSameRemoteURL.id)
		guard let fetchedChangedItemMetadata = try manager.getCachedMetadata(for: id) else {
			XCTFail("Metadata not stored correctly")
			return
		}
		XCTAssertEqual(changedItemMetadataAtSameRemoteURL, fetchedChangedItemMetadata)
	}

	func testGetCachedMetadataInsideParentId() throws {
		let fileCloudPath = CloudPath("/Existing File.txt")
		let folderCloudPath = CloudPath("/Existing Folder/")
		let itemMetadataForFile = ItemMetadata(name: "Existing File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemMetadataForFolder = ItemMetadata(name: "Existing Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		XCTAssertNil(itemMetadataForFile.id)
		XCTAssertNil(itemMetadataForFolder.id)
		try manager.cacheMetadata([itemMetadataForFile, itemMetadataForFolder])
		XCTAssertNotNil(itemMetadataForFile.id)
		XCTAssertNotNil(itemMetadataForFolder.id)
		let cachedMetadata = try manager.getVisibleCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssertEqual(2, cachedMetadata.count)
		XCTAssertFalse(cachedMetadata.contains { $0.id == NSFileProviderItemIdentifier.rootContainerDatabaseValue })
		XCTAssert(cachedMetadata.contains { $0 == itemMetadataForFile })
		XCTAssert(cachedMetadata.contains { $0 == itemMetadataForFolder })
	}

	func testFlagAllNonPlaceholderItemsAsCacheCleanupCandidates() throws {
		let placeholderFileCloudPath = CloudPath("/Placeholder File.txt")
		let placeholderFolderCloudPath = CloudPath("/Placeholder Folder/")
		let placeholderItemMetadataForFile = ItemMetadata(name: "Placeholder File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		let placeholderItemMetadataForFolder = ItemMetadata(name: "Placeholder Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		let fileCloudPath = CloudPath("/Existing File.txt")
		let folderCloudPath = CloudPath("/Existing Folder/")
		let itemMetadataForFile = ItemMetadata(name: "Existing File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemMetadataForFolder = ItemMetadata(name: "Existing Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([placeholderItemMetadataForFile, placeholderItemMetadataForFolder, itemMetadataForFile, itemMetadataForFolder])
		try manager.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let cachedMetadata = try manager.getVisibleCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		XCTAssertEqual(4, cachedMetadata.count)
		XCTAssert(cachedMetadata.contains { $0.name == "Placeholder File.txt" && !$0.isMaybeOutdated })
		XCTAssert(cachedMetadata.contains { $0.name == "Placeholder Folder" && !$0.isMaybeOutdated })
		XCTAssert(cachedMetadata.contains { $0.name == "Existing File.txt" && $0.isMaybeOutdated })
		XCTAssert(cachedMetadata.contains { $0.name == "Existing Folder" && $0.isMaybeOutdated })
	}

	func testGetIDsOfDescendants() throws {
		let fileInFolderCloudPath = CloudPath("/Test Folder/Test File.txt")
		let fileInSubFolderCloudPath = CloudPath("/Test Folder/SecondFolder/Test File.txt")
		let folderCloudPath = CloudPath("/Test Folder/")
		let secondFolderCloudPath = CloudPath("/Test Folder 1/")
		let subFolderCloudPath = CloudPath("/Test Folder/SecondFolder/")

		let itemMetadataForFolder = ItemMetadata(name: "Test Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let secondItemMetadataForFolder = ItemMetadata(name: "Test Folder 1", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([itemMetadataForFolder, secondItemMetadataForFolder])
		guard let folderId = itemMetadataForFolder.id else {
			XCTFail("Folder has no ID")
			return
		}
		let itemMetadataForFileInFolder = ItemMetadata(name: "Test File.txt", type: .file, size: 100, parentID: folderId, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemMetadataForSubFolder = ItemMetadata(name: "SecondFolder", type: .folder, size: nil, parentID: folderId, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadataForSubFolder)
		guard let subFolderId = itemMetadataForSubFolder.id else {
			XCTFail("Folder has no ID")
			return
		}
		let itemMetadataForFileInSubFolder = ItemMetadata(name: "Test File.txt", type: .file, size: 100, parentID: subFolderId, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([itemMetadataForFileInFolder, itemMetadataForFileInSubFolder])
		let descendantIDs = try manager.getIDsOfDescendants(ofFolderWithID: folderId)

		XCTAssertEqual(try [XCTUnwrap(itemMetadataForFileInFolder.id), subFolderId, XCTUnwrap(itemMetadataForFileInSubFolder.id)].sorted(), descendantIDs.sorted())
	}

	func testGetMetadataWithCaseMismatchPath() throws {
		let cloudPath = CloudPath("/File.txt")
		let itemMetadataForFile = ItemMetadata(name: "File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadataForFile)

		guard let fetchedMetadataForSensitivePath = try manager.getCachedMetadata(for: cloudPath) else {
			XCTFail("Metadata not found for path: \(cloudPath)")
			return
		}
		let lowerCasedCloudPath = CloudPath("/file.txt")
		guard let fetchedMetadataForInSensitivePath = try manager.getCachedMetadata(for: lowerCasedCloudPath) else {
			XCTFail("Metadata not found for path: \(lowerCasedCloudPath)")
			return
		}
		XCTAssertEqual(fetchedMetadataForSensitivePath, fetchedMetadataForInSensitivePath)
		XCTAssertEqual("File.txt", fetchedMetadataForInSensitivePath.name)
	}

	func testGetCloudPathResolvesParentChain() throws {
		let itemMetadataForFolder = ItemMetadata(name: "Test Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadataForFolder)
		let folderId = try XCTUnwrap(itemMetadataForFolder.id)
		let itemMetadataForSubFolder = ItemMetadata(name: "SecondFolder", type: .folder, size: nil, parentID: folderId, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadataForSubFolder)
		let subFolderId = try XCTUnwrap(itemMetadataForSubFolder.id)
		let itemMetadataForFile = ItemMetadata(name: "Test File.txt", type: .file, size: 100, parentID: subFolderId, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadataForFile)
		let fileId = try XCTUnwrap(itemMetadataForFile.id)

		XCTAssertEqual(CloudPath("/Test Folder/SecondFolder/Test File.txt"), try manager.getCloudPath(for: fileId))
		XCTAssertEqual(CloudPath("/"), try manager.getCloudPath(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue))
	}

	func testGetCloudPathForMissingItemThrowsItemNotFound() throws {
		XCTAssertThrowsError(try manager.getCloudPath(for: 999)) { error in
			guard case FileProviderAdapterError.itemNotFound = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testGetCloudPathForUnresolvableParentChainThrows() throws {
		let orphan = ItemMetadata(name: "Orphan", type: .folder, size: nil, parentID: 999, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let manager = try makeManager(insertingWithoutForeignKeys: [orphan])
		let orphanID = try XCTUnwrap(orphan.id)
		XCTAssertThrowsError(try manager.getCloudPath(for: orphanID)) { error in
			guard case FileProviderAdapterError.unresolvableParentChain = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testGetCloudPathForParentCycleThrows() throws {
		let manager = try makeManager(insertingWithoutForeignKeys: parentCycle)
		XCTAssertThrowsError(try manager.getCloudPath(for: 100)) { error in
			guard case FileProviderAdapterError.unresolvableParentChain = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testGetIDsOfDescendantsInsideParentCycleTerminates() throws {
		let manager = try makeManager(insertingWithoutForeignKeys: parentCycle)
		XCTAssertEqual([100, 101], try manager.getIDsOfDescendants(ofFolderWithID: 100).sorted())
	}

	private var parentCycle: [ItemMetadata] {
		return [
			ItemMetadata(id: 100, name: "First", type: .folder, size: nil, parentID: 101, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false),
			ItemMetadata(id: 101, name: "Second", type: .folder, size: nil, parentID: 100, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		]
	}

	private func makeManager(insertingWithoutForeignKeys rows: [ItemMetadata]) throws -> ItemMetadataDBManager {
		let db = try DatabaseQueue()
		try DatabaseHelper.migrate(db)
		// Foreign keys are off so a row can go in before its parent exists. The PRAGMA is a no-op inside a transaction, hence writeWithoutTransaction.
		try db.writeWithoutTransaction { db in
			try db.execute(sql: "PRAGMA foreign_keys = OFF")
			for row in rows {
				try row.insert(db)
			}
		}
		return ItemMetadataDBManager(database: db)
	}

	func testGetCachedMetadataForCaseOnlyDuplicateSiblingsResolvesDeterministically() throws {
		let db = try DatabaseQueue()
		try DatabaseHelper.migrate(db)
		// Reverse the order of unordered SELECTs so this test fails unless the sibling fetch explicitly orders by id.
		try db.writeWithoutTransaction { db in
			try db.execute(sql: "PRAGMA reverse_unordered_selects = ON")
		}
		let manager = ItemMetadataDBManager(database: db)
		let firstSibling = ItemMetadata(name: "Foo", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let secondSibling = ItemMetadata(name: "foo", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(firstSibling)
		try manager.cacheMetadata(secondSibling)
		let lowerID = try XCTUnwrap(firstSibling.id)
		let higherID = try XCTUnwrap(secondSibling.id)
		XCTAssertLessThan(lowerID, higherID)

		let exactlyMatchingLowercase = try XCTUnwrap(manager.getCachedMetadata(for: CloudPath("/foo")))
		XCTAssertEqual(higherID, exactlyMatchingLowercase.id)
		XCTAssertEqual("foo", exactlyMatchingLowercase.name)

		let exactlyMatchingUppercase = try XCTUnwrap(manager.getCachedMetadata(for: CloudPath("/Foo")))
		XCTAssertEqual(lowerID, exactlyMatchingUppercase.id)
		XCTAssertEqual("Foo", exactlyMatchingUppercase.name)

		let caseMismatch = try XCTUnwrap(manager.getCachedMetadata(for: CloudPath("/FOO")))
		XCTAssertEqual(lowerID, caseMismatch.id)
	}

	func testCacheMetadataKeepsCaseOnlySiblingsSeparate() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let uppercase = ItemMetadata(name: "CaseTest.txt", type: .file, size: 15, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let lowercase = ItemMetadata(name: "casetest.txt", type: .file, size: 15, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(uppercase)
		try manager.cacheMetadata(lowercase)

		XCTAssertNotEqual(uppercase.id, lowercase.id)
		let children = try manager.getVisibleCachedMetadata(withParentID: rootID)
		XCTAssertEqual(["CaseTest.txt", "casetest.txt"], children.map { $0.name }.sorted())
		XCTAssertEqual(CloudPath("/CaseTest.txt"), try manager.getCloudPath(for: XCTUnwrap(uppercase.id)))
		XCTAssertEqual(CloudPath("/casetest.txt"), try manager.getCloudPath(for: XCTUnwrap(lowercase.id)))
	}

	func testCacheMetadataMergesCanonicallyEquivalentNames() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let precomposed = ItemMetadata(name: "Cafe\u{0301}.txt".precomposedStringWithCanonicalMapping, type: .file, size: 10, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let decomposed = ItemMetadata(name: "Cafe\u{0301}.txt".decomposedStringWithCanonicalMapping, type: .file, size: 20, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(precomposed)
		try manager.cacheMetadata(decomposed)

		// Both spellings encrypt to the same ciphertext name, so they are one item.
		XCTAssertEqual(precomposed.id, decomposed.id)
		let children = try manager.getVisibleCachedMetadata(withParentID: rootID)
		XCTAssertEqual(1, children.count)
		XCTAssertEqual(decomposed.name, children.first?.name)
	}

	func testCacheMetadataUpdatesCaseOnlyRenameInPlace() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let original = ItemMetadata(name: "foo.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(original)
		let originalID = try XCTUnwrap(original.id)
		let tagData = Data("Tag".utf8)
		try manager.setTagData(to: tagData, forItemWithID: originalID)
		try manager.setFavoriteRank(to: 42, forItemWithID: originalID)

		// Simulates an enumeration that reports only the renamed spelling.
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let renamed = ItemMetadata(name: "Foo.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([renamed])

		XCTAssertEqual(originalID, renamed.id)
		let children = try manager.getVisibleCachedMetadata(withParentID: rootID)
		XCTAssertEqual(["Foo.txt"], children.map { $0.name })
		let reloaded = try XCTUnwrap(manager.getCachedMetadata(for: originalID))
		XCTAssertEqual(tagData, reloaded.tagData)
		XCTAssertEqual(42, reloaded.favoriteRank)
	}

	func testCacheMetadataKeepsIdentityWhenCaseVariantIsAddedBeforeTheKnownSpelling() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let known = ItemMetadata(name: "report.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(known)
		let knownID = try XCTUnwrap(known.id)
		let tagData = Data("Tag".utf8)
		try manager.setTagData(to: tagData, forItemWithID: knownID)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

		// Listed before the known spelling: the order a single-pass reconciler would get wrong.
		let addedVariant = ItemMetadata(name: "Report.txt", type: .file, size: 5, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let knownAgain = ItemMetadata(name: "report.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([addedVariant, knownAgain])

		XCTAssertEqual(knownID, knownAgain.id)
		XCTAssertNotEqual(knownID, addedVariant.id)
		let reloaded = try XCTUnwrap(manager.getCachedMetadata(for: knownID))
		XCTAssertEqual("report.txt", reloaded.name)
		XCTAssertEqual(tagData, reloaded.tagData)
	}

	func testCacheMetadataReconcilesCaseVariantsIndependentlyOfListingOrder() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		func idsAfterCaching(_ names: [String]) throws -> (ids: [String: Int64], knownID: Int64) {
			let db = try DatabaseQueue()
			try DatabaseHelper.migrate(db)
			let manager = ItemMetadataDBManager(database: db)
			let known = ItemMetadata(name: "report.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			try manager.cacheMetadata(known)
			try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
			let batch = names.map { ItemMetadata(name: $0, type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
			try manager.cacheMetadata(batch)
			let ids: [String: Int64] = try manager.getVisibleCachedMetadata(withParentID: rootID).reduce(into: [:]) { $0[$1.name] = $1.id }
			return try (ids, XCTUnwrap(known.id))
		}
		let variantFirst = try idsAfterCaching(["Report.txt", "report.txt"])
		let knownFirst = try idsAfterCaching(["report.txt", "Report.txt"])
		XCTAssertEqual(variantFirst.ids, knownFirst.ids)
		// Agreement alone would also hold if both orders were wrong in the same way.
		XCTAssertEqual(variantFirst.knownID, variantFirst.ids["report.txt"])
	}

	func testCompetingListedSpellingsGetRowsOfTheirOwn() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let known = ItemMetadata(name: "REPORT.TXT", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(known)
		let knownID = try XCTUnwrap(known.id)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

		// Neither reported spelling matches exactly, so nothing tells which of them the outdated row belongs to.
		let first = ItemMetadata(name: "Report.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let second = ItemMetadata(name: "report.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([first, second])

		XCTAssertEqual(3, Set([knownID, first.id, second.id]).count)
		let knownRow = try XCTUnwrap(manager.getCachedMetadata(for: knownID))
		XCTAssertEqual("REPORT.TXT", knownRow.name)
		XCTAssert(knownRow.isMaybeOutdated, "The clean-up has to remove it")
	}

	func testListedItemClaimsNoneOfSeveralRowsThatShareItsNameByCase() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		for listedNames in [["REPORT"], ["REPORT", "report"]] {
			let uppercase = try cacheItem(named: "Report", type: .file)
			let lowercase = try cacheItem(named: "report", type: .file)
			try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
			let listed = listedNames.map { ItemMetadata(name: $0, type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }

			try manager.cacheMetadata(listed)

			XCTAssertEqual("Report", try manager.getCachedMetadata(for: XCTUnwrap(uppercase.id))?.name, "\(listedNames)")
			XCTAssertEqual("report", try manager.getCachedMetadata(for: XCTUnwrap(lowercase.id))?.name, "\(listedNames)")
			for child in try manager.getVisibleCachedMetadata(withParentID: rootID) {
				try manager.removeItemMetadata(with: XCTUnwrap(child.id))
			}
		}
	}

	func testOneNameListedInTwoCanonicalFormsClaimsTheOutdatedRow() throws {
		let known = try cacheItem(named: "caf\u{e9}", type: .file)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let listed = ["Caf\u{e9}", "Cafe\u{301}"].map { ItemMetadata(name: $0, type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }

		try manager.cacheMetadata(listed)

		XCTAssertEqual([known.id, known.id], listed.map(\.id))
	}

	func testOnlyClaimTakesOverAnOutdatedRowByCase() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let claim = CaseMatching.claim(hasItemLookupFailures: false)
		for caseMatching in [.wait, claim, .insert] {
			let known = try cacheItem(named: "report", type: .file)
			let knownID = try XCTUnwrap(known.id)
			try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
			let renamed = ItemMetadata(name: "Report", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let unrelated = ItemMetadata(name: "Other", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

			let result = try manager.cacheListedMetadata([renamed, unrelated], caseMatching: caseMatching, mayReturnLostFolders: true)

			XCTAssertNotNil(unrelated.id, "\(caseMatching)")
			let knownRow = try XCTUnwrap(manager.getCachedMetadata(for: knownID))
			switch caseMatching {
			case .wait:
				XCTAssertEqual(["Report"], result.waitingMetadata.map(\.name))
				XCTAssertNil(renamed.id)
			case .claim:
				XCTAssert(result.waitingMetadata.isEmpty)
				XCTAssertEqual(knownID, renamed.id)
			case .insert:
				XCTAssert(result.waitingMetadata.isEmpty)
				XCTAssertNotNil(renamed.id)
				XCTAssertNotEqual(knownID, renamed.id)
			}
			XCTAssertEqual(caseMatching == claim ? "Report" : "report", knownRow.name)
			XCTAssertEqual(caseMatching != claim, knownRow.isMaybeOutdated)
			for child in try manager.getVisibleCachedMetadata(withParentID: rootID) {
				try manager.removeItemMetadata(with: XCTUnwrap(child.id))
			}
		}
	}

	func testCacheMetadataMergesCanonicallyEquivalentNamesWithinOneBatch() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let precomposed = ItemMetadata(name: "Cafe\u{0301}.txt".precomposedStringWithCanonicalMapping, type: .file, size: 10, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let decomposed = ItemMetadata(name: "Cafe\u{0301}.txt".decomposedStringWithCanonicalMapping, type: .file, size: 20, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([precomposed, decomposed])

		XCTAssertEqual(precomposed.id, decomposed.id)
		XCTAssertEqual(1, try manager.getVisibleCachedMetadata(withParentID: rootID).count)
	}

	func testCacheMetadataForPlaceholderDoesNotAdoptCaseOnlySibling() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let existing = ItemMetadata(name: "foo.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(existing)
		let existingID = try XCTUnwrap(existing.id)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

		let placeholder = ItemMetadata(name: "Foo.txt", type: .file, size: 5, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try manager.cacheMetadata(placeholder)

		XCTAssertNotEqual(existingID, placeholder.id)
		XCTAssertEqual(2, try manager.getVisibleCachedMetadata(withParentID: rootID).count)
	}

	func testCacheMetadataDoesNotClaimAcrossDottedAndDotlessI() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		// Lowercasing turns "İ" into "i" plus a combining dot and keeps "ı" dotless, so the lowercased comparison matches neither to "I.txt" or "i.txt".
		for (cachedName, listedName) in [("I.txt", "ı.txt"), ("I.txt", "İ.txt"), ("i.txt", "ı.txt"), ("i.txt", "İ.txt")] {
			let database = try DatabaseQueue()
			try DatabaseHelper.migrate(database)
			let manager = ItemMetadataDBManager(database: database)
			let cached = ItemMetadata(name: cachedName, type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			try manager.cacheMetadata([cached])
			try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

			let listed = ItemMetadata(name: listedName, type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			try manager.cacheMetadata([listed])

			XCTAssertEqual([cachedName, listedName].sorted(), try manager.getVisibleCachedMetadata(withParentID: rootID).map { $0.name }.sorted())
			XCTAssertEqual(cached.id, try manager.getCachedMetadata(for: CloudPath("/\(cachedName)"))?.id)
			XCTAssertEqual(listed.id, try manager.getCachedMetadata(for: CloudPath("/\(listedName)"))?.id)
		}
	}

	func testCacheMetadataDoesNotClaimAcrossSharpSAndDoubleS() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let sharpS = ItemMetadata(name: "Straße.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(sharpS)
		let sharpSID = try XCTUnwrap(sharpS.id)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

		// Lowercasing keeps "ß" while "SS" becomes "ss", so the lowercased comparison never matches the two spellings.
		let doubleS = ItemMetadata(name: "STRASSE.txt", type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([doubleS])

		XCTAssertNotEqual(sharpSID, doubleS.id)
		XCTAssertEqual("Straße.txt", try manager.getCachedMetadata(for: sharpSID)?.name)
		XCTAssertEqual(doubleS.id, try manager.getCachedMetadata(for: CloudPath("/strasse.txt"))?.id)
		XCTAssertEqual(sharpSID, try manager.getCachedMetadata(for: CloudPath("/STRAßE.txt"))?.id)
	}

	func testCacheMetadataKeepsEmojiSequencesExact() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let names = [
			"\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}.txt",
			"\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F466}.txt",
			"\u{1F468}\u{1F469}\u{1F467}.txt"
		]
		let items = names.map { ItemMetadata(name: $0, type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		try manager.cacheMetadata(items)

		XCTAssertEqual(3, Set(items.map { $0.id }).count)
		for (name, item) in zip(names, items) {
			let id = try XCTUnwrap(item.id)
			let reloadedName = try XCTUnwrap(manager.getCachedMetadata(for: id)?.name)
			XCTAssertEqual(Array(name.unicodeScalars), Array(reloadedName.unicodeScalars))
			XCTAssertEqual(CloudPath("/" + name), try manager.getCloudPath(for: id))
			XCTAssertEqual(id, try manager.getCachedMetadata(for: CloudPath("/" + name))?.id)
		}
	}

	func testCacheMetadataRoundTripsPrintableASCIIName() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let printableASCII = (UInt8(0x20) ... UInt8(0x7E)).map { Character(Unicode.Scalar($0)) }.filter { $0 != "/" }
		let name = String(printableASCII)
		let item = ItemMetadata(name: name, type: .file, size: 100, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(item)
		let id = try XCTUnwrap(item.id)

		XCTAssertEqual(name, try manager.getCachedMetadata(for: id)?.name)
		XCTAssertEqual("/" + name, try manager.getCloudPath(for: id).path)
		XCTAssertEqual(id, try manager.getCachedMetadata(for: CloudPath("/" + name))?.id)
	}

	func testChildrenOfFolderMatchesNamesInSwiftAmongManyOtherRows() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try manager.cacheMetadata((1 ... 600).map { ItemMetadata(name: "Other \($0)", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) })
		let names = ["Caf\u{e9}", "Report", "report", "Stra\u{df}e", "STRA\u{1e9e}E", "\u{130}stanbul", "Placeholder"]
		var ids = [String: Int64]()
		for name in names {
			let itemMetadata = ItemMetadata(name: name, type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: name == "Placeholder" ? .uploadError : .isUploaded, isPlaceholderItem: name == "Placeholder")
			try manager.cacheMetadata(itemMetadata)
			ids[name] = itemMetadata.id
		}
		let deleted = try cacheItem(named: "Deleted", type: .file)
		_ = try deletionTaskManager.createTask(for: deleted, cloudPath: CloudPath("/Deleted"))
		func matches(_ searchedNames: [String], includingPendingDeletions: Bool = false) throws -> [String] {
			return try inMemoryDB.read { try ItemMetadataDBManager.childrenOfFolder(parentID: rootID, matching: searchedNames, includingPendingDeletions: includingPendingDeletions, database: $0) }.map(\.name)
		}

		XCTAssertEqual(["Caf\u{e9}"], try matches(["Cafe\u{301}"]))
		XCTAssertEqual(["Report", "report"], try matches(["REPORT"]))
		XCTAssertEqual(["Stra\u{df}e", "STRA\u{1e9e}E"], try matches(["stra\u{df}e"]))
		XCTAssertEqual([], try matches(["istanbul", "STRASSE"]))
		XCTAssertEqual(["\u{130}stanbul", "Placeholder"], try matches(["placeholder", "\u{130}STANBUL"]))
		XCTAssertEqual([], try matches(["Deleted"]))
		XCTAssertEqual(["Deleted"], try matches(["deleted"], includingPendingDeletions: true))
	}

	// MARK: Paged Reads

	func testPagedReadsGoOnAfterTheLastIDAndLeaveOutPendingDeletions() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let files = try (1 ... 7).map { try cacheItem(named: "File \($0)", type: .file) }
		let ids = files.map { $0.id! }
		try inMemoryDB.insertUploadTaskRecord(for: files[1])
		try inMemoryDB.write { db in
			for file in [files[0], files[3], files[6]] {
				try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: file.id!, localLastModifiedDate: Date(), localURL: URL(fileURLWithPath: "/\(file.name)")).insert(db)
			}
		}
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		// At the border of the first page of three.
		for file in [files[2], files[3]] {
			_ = try deletionTaskManager.createTask(for: file, cloudPath: CloudPath("/\(file.name)"))
		}

		XCTAssertEqual([ids[0], ids[1], ids[4]], try manager.getVisibleCachedMetadata(withParentID: rootID, afterID: nil, limit: 3).map { $0.id! })
		XCTAssertEqual([ids[5], ids[6]], try manager.getVisibleCachedMetadata(withParentID: rootID, afterID: ids[4], limit: 3).map { $0.id! })
		XCTAssertEqual([ids[0], ids[1]], try manager.getFilesWithLocalContent(withParentID: rootID, afterID: nil, limit: 2).map { $0.id! })
		XCTAssertEqual([ids[6]], try manager.getFilesWithLocalContent(withParentID: rootID, afterID: ids[1], limit: 2).map { $0.id! })
		XCTAssertEqual([ids[3], ids[4]], try manager.getMaybeOutdatedItems(withParentID: rootID, afterID: ids[2], limit: 2).map { $0.id! }, "The clean-up decides about pending deletions itself")
	}

	// MARK: Set Tag Data

	func testSetTagData() throws {
		let cloudPath = CloudPath("/File.txt")
		let itemMetadata = ItemMetadata(name: "File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadata)
		let tagData = Data("Foo".utf8)
		let id = try XCTUnwrap(itemMetadata.id)
		try manager.setTagData(to: tagData, forItemWithID: id)

		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertEqual(tagData, cachedMetadata.tagData)
	}

	func testSetTagDataToNil() throws {
		let cloudPath = CloudPath("/File.txt")
		let tagData = Data("Foo".utf8)
		let itemMetadata = ItemMetadata(name: "File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, tagData: tagData)
		try manager.cacheMetadata(itemMetadata)

		let id = try XCTUnwrap(itemMetadata.id)
		try manager.setTagData(to: nil, forItemWithID: id)

		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertNil(cachedMetadata.tagData)
	}

	func testCacheMetadataDoesNotOverwriteExistingTagData() throws {
		let cloudPath = CloudPath("/File.txt")
		let tagData = Data("Foo".utf8)
		let itemMetadata = ItemMetadata(name: "File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, tagData: tagData)
		try manager.cacheMetadata(itemMetadata)

		itemMetadata.tagData = nil
		try manager.cacheMetadata(itemMetadata)

		let id = try XCTUnwrap(itemMetadata.id)
		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertEqual(tagData, cachedMetadata.tagData)
	}

	// MARK: Set Favorite Rank

	func testSetFavoriteRank() throws {
		let cloudPath = CloudPath("/Folder")
		let itemMetadata = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadata)
		let favoriteRank: Int64 = 100
		let id = try XCTUnwrap(itemMetadata.id)
		try manager.setFavoriteRank(to: favoriteRank, forItemWithID: id)

		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertEqual(favoriteRank, cachedMetadata.favoriteRank)
	}

	func testSetFavoriteRankToNil() throws {
		let cloudPath = CloudPath("/Folder")
		let itemMetadata = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, favoriteRank: 100)
		try manager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)
		try manager.setFavoriteRank(to: nil, forItemWithID: id)

		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertNil(cachedMetadata.favoriteRank)
	}

	func testCacheMetadataDoesNotOverwriteExistingFavoriteRank() throws {
		let cloudPath = CloudPath("/Folder")
		let favoriteRank: Int64 = 100
		let itemMetadata = ItemMetadata(name: "File.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, favoriteRank: favoriteRank)
		try manager.cacheMetadata(itemMetadata)

		itemMetadata.favoriteRank = nil
		try manager.cacheMetadata(itemMetadata)

		let id = try XCTUnwrap(itemMetadata.id)
		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertEqual(favoriteRank, cachedMetadata.favoriteRank)
	}

	// MARK: Set Status Code

	func testSetStatusCodeLeavesOtherColumnsUnchanged() throws {
		let itemMetadata = ItemMetadata(name: "File.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try manager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)
		let uploadedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		uploadedMetadata.isPlaceholderItem = false
		uploadedMetadata.statusCode = .isUploaded
		try inMemoryDB.update(uploadedMetadata)

		try manager.setStatusCode(to: .isUploading, forItemWithID: id)

		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertEqual(.isUploading, cachedMetadata.statusCode)
		XCTAssertFalse(cachedMetadata.isPlaceholderItem)
	}

	func testSetStatusCodeClearsThePlaceholderFlagWhenAsked() throws {
		let itemMetadata = ItemMetadata(name: "File.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try manager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)

		try manager.setStatusCode(to: .uploadError, forItemWithID: id, clearingPlaceholderFlag: true)

		let cachedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertEqual(.uploadError, cachedMetadata.statusCode)
		XCTAssertFalse(cachedMetadata.isPlaceholderItem)
	}

	func testSettersOfNameAndMaybeOutdatedFlagLeaveOtherColumnsUnchanged() throws {
		let itemMetadata = try cacheItem(named: "File.txt", type: .file)
		let id = try XCTUnwrap(itemMetadata.id)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		try manager.setTagData(to: Data("Tag".utf8), forItemWithID: id)

		try manager.setCloudName(to: "Renamed.txt", forItemWithID: id)
		let renamedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertEqual("Renamed.txt", renamedMetadata.name)
		XCTAssert(renamedMetadata.isMaybeOutdated)

		try manager.clearMaybeOutdatedFlag(forItemWithID: id)
		let clearedMetadata = try XCTUnwrap(manager.getCachedMetadata(for: id))
		XCTAssertFalse(clearedMetadata.isMaybeOutdated)
		XCTAssertEqual("Renamed.txt", clearedMetadata.name)
		XCTAssertEqual(Data("Tag".utf8), clearedMetadata.tagData)
	}

	func testSetCloudNameOfAMovingItemChangesOnlyWhereTheMoveStarts() throws {
		let folder = try cacheItem(named: "Folder", type: .folder)
		let file = try cacheItem(named: "File", type: .file, parentID: XCTUnwrap(folder.id))
		let id = try XCTUnwrap(file.id)
		let moveRecord = try startMove(of: file, to: "Moved", in: rootID)

		try manager.setCloudName(to: "Renamed", forItemWithID: id)

		let expectedRecord = ReparentTaskRecord(correspondingItem: id, sourceCloudPath: CloudPath("/Folder/Renamed"), targetCloudPath: CloudPath("/Moved"), oldParentID: moveRecord.oldParentID, newParentID: rootID, admissionOrder: moveRecord.admissionOrder)
		XCTAssertEqual(expectedRecord, try inMemoryDB.read { try ReparentTaskRecord.fetchOne($0, key: id) })
		XCTAssertEqual("Moved", try manager.getCachedMetadata(for: id)?.name)
	}

	// MARK: Position in the Cloud

	func testCloudPositionWithoutAPendingMoveIsThatOfTheRow() throws {
		let folder = try cacheItem(named: "Folder", type: .folder)
		let folderID = try XCTUnwrap(folder.id)
		let file = try cacheItem(named: "File", type: .file, parentID: folderID)
		let fileID = try XCTUnwrap(file.id)
		// The root's row carries the placeholder flag from the initial migration.
		for itemIDs in [[rootID], [folderID, rootID], [fileID, folderID, rootID]] {
			let position = try manager.getCloudPosition(ofItemWithID: itemIDs[0])
			XCTAssertEqual(itemIDs, position.itemIDs)
			XCTAssertEqual(try manager.getCloudPath(for: itemIDs[0]), position.cloudPath)
			XCTAssertEqual(try manager.getCachedMetadata(for: itemIDs[0]), position.itemMetadata)
			XCTAssertFalse(position.isBelowPlaceholder, position.cloudPath.path)
		}
	}

	func testCloudPositionOfAMovingItemIsWhereItsMoveStarts() throws {
		let folderID = try XCTUnwrap(cacheItem(named: "Folder", type: .folder).id)
		let file = try cacheItem(named: "File", type: .file, parentID: folderID)
		let id = try XCTUnwrap(file.id)
		try startMove(of: file, to: "Moved", in: rootID)

		let position = try manager.getCloudPosition(ofItemWithID: id)

		XCTAssertEqual(CloudPath("/Folder/File"), position.cloudPath)
		XCTAssertEqual([id, folderID, rootID], position.itemIDs)
		XCTAssertEqual(ItemPlace(parentID: folderID, name: "File"), position.itemMetadata.place)
		XCTAssertEqual(.isUploading, position.itemMetadata.statusCode)
		XCTAssertEqual(ItemPlace(parentID: rootID, name: "Moved"), try manager.getCachedMetadata(for: id)?.place)
	}

	func testCloudPositionFollowsThePendingMovesAtEveryLevel() throws {
		let outerID = try XCTUnwrap(cacheItem(named: "Outer", type: .folder).id)
		let folder = try cacheItem(named: "Folder", type: .folder, parentID: outerID)
		let folderID = try XCTUnwrap(folder.id)
		let movedFile = try cacheItem(named: "File", type: .file, parentID: folderID)
		let movedFileID = try XCTUnwrap(movedFile.id)
		let otherFileID = try XCTUnwrap(cacheItem(named: "Other", type: .file, parentID: folderID).id)
		try startMove(of: movedFile, to: "Moved File", in: rootID)
		try startMove(of: folder, to: "Moved Folder", in: rootID)

		let position = try manager.getCloudPosition(ofItemWithID: movedFileID)
		XCTAssertEqual(CloudPath("/Outer/Folder/File"), position.cloudPath)
		XCTAssertEqual([movedFileID, folderID, outerID, rootID], position.itemIDs)
		XCTAssertEqual(CloudPath("/Outer/Folder/Other"), try manager.getCloudPosition(ofItemWithID: otherFileID).cloudPath)
	}

	/// By rows and moves together, the two folders lie in each other.
	func testCloudPositionOfAFolderWhoseOldParentIsMovingIntoIt() throws {
		let parent = try cacheItem(named: "Parent", type: .folder)
		let parentID = try XCTUnwrap(parent.id)
		let folder = try cacheItem(named: "Folder", type: .folder, parentID: parentID)
		let folderID = try XCTUnwrap(folder.id)
		try startMove(of: folder, to: "Folder", in: rootID)
		try startMove(of: parent, to: "Parent", in: folderID)

		XCTAssertEqual(CloudPath("/Parent/Folder"), try manager.getCloudPosition(ofItemWithID: folderID).cloudPath)
		XCTAssertEqual(LockScope(itemID: folderID, itemPlaces: [ItemPlace(parentID: rootID, name: "Folder"), ItemPlace(parentID: parentID, name: "Folder")], folderIDs: [parentID, rootID]), try manager.getLockScope(ofItemWithID: folderID))
	}

	func testCloudPositionBelowAnOldParentWithoutARowUsesTheSourceOfTheMove() throws {
		let goneID = try XCTUnwrap(cacheItem(named: "Gone", type: .folder).id)
		let folder = try cacheItem(named: "Folder", type: .folder, parentID: goneID)
		let folderID = try XCTUnwrap(folder.id)
		let fileID = try XCTUnwrap(cacheItem(named: "File", type: .file, parentID: folderID).id)
		try startMove(of: folder, to: "Moved", in: rootID)
		try manager.removeItemMetadata(with: goneID)

		let folderPosition = try manager.getCloudPosition(ofItemWithID: folderID)
		XCTAssertEqual(CloudPath("/Gone/Folder"), folderPosition.cloudPath)
		XCTAssertEqual(ItemPlace(parentID: goneID, name: "Folder"), folderPosition.itemMetadata.place)
		let filePosition = try manager.getCloudPosition(ofItemWithID: fileID)
		XCTAssertEqual(CloudPath("/Gone/Folder/File"), filePosition.cloudPath)
		XCTAssertEqual([fileID, folderID, goneID], filePosition.itemIDs)
		XCTAssert(try manager.isAnyGoneFromTheCloud(itemIDs: filePosition.itemIDs))
	}

	func testCloudPositionTellsWhetherAFolderAboveWasNeverCreated() throws {
		let placeholder = try cacheFailedItem(named: "Placeholder", type: .folder, isPlaceholderItem: true)
		let placeholderID = try XCTUnwrap(placeholder.id)
		let subfolderID = try XCTUnwrap(cacheItem(named: "Subfolder", type: .folder, parentID: placeholderID).id)
		let deepFile = try cacheItem(named: "File", type: .file, parentID: subfolderID)
		let movedIn = try cacheItem(named: "Moved In", type: .file)
		let movedOut = try cacheItem(named: "Moved Out", type: .file, parentID: placeholderID)
		try startMove(of: movedIn, to: "Moved In", in: placeholderID)
		try startMove(of: movedOut, to: "Moved Out", in: rootID)

		for (item, isBelowPlaceholder) in [(placeholder, false), (deepFile, true), (movedIn, false), (movedOut, true)] {
			XCTAssertEqual(isBelowPlaceholder, try manager.getCloudPosition(ofItemWithID: XCTUnwrap(item.id)).isBelowPlaceholder, item.name)
		}
	}

	func testCloudPositionThrowsLikeTheCloudPath() throws {
		let orphan = ItemMetadata(id: 200, name: "Orphan", type: .folder, size: nil, parentID: 999, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let manager = try makeManager(insertingWithoutForeignKeys: parentCycle + [orphan])
		for (id, expectedError) in [(300, .itemNotFound), (200, .unresolvableParentChain), (100, .unresolvableParentChain)] as [(Int64, FileProviderAdapterError)] {
			XCTAssertThrowsError(try manager.getCloudPosition(ofItemWithID: id)) { error in
				XCTAssertEqual(expectedError, error as? FileProviderAdapterError, "\(id)")
			}
		}
	}

	func testLockScopeOfAnItemInTheRootAndOfTheRoot() throws {
		let id = try XCTUnwrap(cacheItem(named: "File", type: .file).id)

		XCTAssertEqual(LockScope(itemID: id, itemPlaces: [ItemPlace(parentID: rootID, name: "File")], folderIDs: [rootID]), try manager.getLockScope(ofItemWithID: id))
		XCTAssertEqual(LockScope(itemID: rootID, itemPlaces: [], folderIDs: []), try manager.getLockScope(ofItemWithID: rootID))
	}

	func testLockScopeHoldsTheFoldersAboveTheOldAndTheNewParents() throws {
		let outerID = try XCTUnwrap(cacheItem(named: "Outer", type: .folder).id)
		let newOuterID = try XCTUnwrap(cacheItem(named: "New Outer", type: .folder).id)
		let newParentID = try XCTUnwrap(cacheItem(named: "New Parent", type: .folder).id)
		let folder = try cacheItem(named: "Folder", type: .folder, parentID: outerID)
		let folderID = try XCTUnwrap(folder.id)
		let file = try cacheItem(named: "File", type: .file, parentID: folderID)
		let id = try XCTUnwrap(file.id)
		_ = try cacheItem(named: "Unrelated", type: .folder)
		try startMove(of: file, to: "Moved", in: newParentID)
		try startMove(of: folder, to: "Folder", in: newOuterID)

		let expectedScope = LockScope(itemID: id, itemPlaces: [ItemPlace(parentID: newParentID, name: "Moved"), ItemPlace(parentID: folderID, name: "File")], folderIDs: [newParentID, folderID, outerID, newOuterID, rootID])
		XCTAssertEqual(expectedScope, try manager.getLockScope(ofItemWithID: id))
	}

	func testLockScopeOfAMoveHoldsTheTargetFolderAndTheFoldersAboveIt() throws {
		let oldOuterID = try XCTUnwrap(cacheItem(named: "Old Outer", type: .folder).id)
		let outerID = try XCTUnwrap(cacheItem(named: "Outer", type: .folder).id)
		let target = try cacheItem(named: "Target", type: .folder, parentID: oldOuterID)
		let targetID = try XCTUnwrap(target.id)
		let id = try XCTUnwrap(cacheItem(named: "File", type: .file).id)
		try startMove(of: target, to: "Target", in: outerID)

		let expectedScope = LockScope(itemID: id, itemPlaces: [ItemPlace(parentID: rootID, name: "File"), ItemPlace(parentID: targetID, name: "Moved")], folderIDs: [targetID, outerID, oldOuterID, rootID])
		XCTAssertEqual(expectedScope, try manager.getLockScope(ofItemWithID: id, movingTo: ItemPlace(parentID: targetID, name: "Moved")))
	}

	func testLockScopeInsideAParentCycleEnds() throws {
		let manager = try makeManager(insertingWithoutForeignKeys: parentCycle)
		XCTAssertEqual(LockScope(itemID: 100, itemPlaces: [ItemPlace(parentID: 101, name: "First")], folderIDs: [101]), try manager.getLockScope(ofItemWithID: 100))
	}

	func testMovingItemHoldsItsNameWhereTheMoveStartsAndNotWhereItGoes() throws {
		let composedName = "Erh\u{F6}hung"
		let folderID = try XCTUnwrap(cacheItem(named: "Folder", type: .folder).id)
		let file = try cacheItem(named: composedName, type: .file)
		let id = try XCTUnwrap(file.id)
		try startMove(of: file, to: composedName, in: folderID)

		for name in [composedName, composedName.decomposedStringWithCanonicalMapping] {
			XCTAssert(try manager.isNameHeld(name, inFolder: rootID, byItemOtherThan: folderID))
			XCTAssertFalse(try manager.isNameHeld(name, inFolder: rootID, byItemOtherThan: id))
			XCTAssertFalse(try manager.isNameHeld(name, inFolder: folderID, byItemOtherThan: folderID))
		}
	}

	func testMovingPlaceholderHoldsNoName() throws {
		let placeholder = try cacheFailedItem(named: "Source", type: .file, isPlaceholderItem: true)
		try startMove(of: placeholder, to: "Target", in: rootID)

		for name in ["Source", "Target"] {
			XCTAssertFalse(try manager.isNameHeld(name, inFolder: rootID, byItemOtherThan: 999), name)
		}
	}

	private let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue

	/// Leaves the move pending.
	@discardableResult
	private func startMove(of itemMetadata: ItemMetadata, to newName: String, in newParentID: Int64) throws -> ReparentTaskRecord {
		let sourceCloudPath = try manager.getCloudPosition(ofItemWithID: XCTUnwrap(itemMetadata.id)).cloudPath
		let targetCloudPath = try manager.getCloudPath(for: newParentID).appendingPathComponent(newName)
		return try reparentTaskManager.admitMove(itemMetadata, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, newParentID: newParentID, newName: newName).taskRecord
	}

	// MARK: Pending Deletion

	func testPlaceholderWithPendingDeletionNameGetsItsOwnRow() throws {
		let deletedMetadata = try cacheItem(named: "Notes", type: .folder)
		_ = try deletionTaskManager.createTask(for: deletedMetadata, cloudPath: CloudPath("/Notes"))
		let placeholderMetadata = ItemMetadata(name: "Notes", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)

		try manager.cacheMetadata(placeholderMetadata)

		XCTAssertNotEqual(deletedMetadata.id, placeholderMetadata.id)
		XCTAssertEqual(deletedMetadata, try manager.getCachedMetadata(for: XCTUnwrap(deletedMetadata.id)))
	}

	func testListingDoesNotClaimPendingRowByCase() throws {
		let deletedMetadata = try cacheItem(named: "notes.txt", type: .file)
		_ = try deletionTaskManager.createTask(for: deletedMetadata, cloudPath: CloudPath("/notes.txt"))
		try manager.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let listedMetadata = ItemMetadata(name: "Notes.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		try manager.cacheMetadata([listedMetadata])

		XCTAssertNotEqual(deletedMetadata.id, listedMetadata.id)
		XCTAssertEqual("notes.txt", try manager.getCachedMetadata(for: XCTUnwrap(deletedMetadata.id))?.name)
	}

	func testPathLookupSkipsPendingRow() throws {
		let deletedMetadata = try cacheItem(named: "Notes", type: .folder)
		_ = try deletionTaskManager.createTask(for: deletedMetadata, cloudPath: CloudPath("/Notes"))

		XCTAssertNil(try manager.getCachedMetadata(for: CloudPath("/Notes")))
		XCTAssertNil(try manager.getCachedMetadata(for: CloudPath("/notes")))
	}

	func testSetTagDataRefusesHiddenRow() throws {
		let grandparent = try cacheItem(named: "Grandparent", type: .folder)
		let parent = try cacheItem(named: "Parent", type: .folder, parentID: XCTUnwrap(grandparent.id))
		let grandchild = try cacheItem(named: "Grandchild", type: .file, parentID: XCTUnwrap(parent.id))
		_ = try deletionTaskManager.createTask(for: grandparent, cloudPath: CloudPath("/Grandparent"))

		XCTAssertThrowsError(try manager.setTagData(to: Data("Tag".utf8), forItemWithID: XCTUnwrap(grandchild.id)))
		XCTAssertThrowsError(try manager.setFavoriteRank(to: 1, forItemWithID: XCTUnwrap(grandchild.id)))

		let storedGrandchild = try XCTUnwrap(manager.getCachedMetadata(for: XCTUnwrap(grandchild.id)))
		XCTAssertNil(storedGrandchild.tagData)
		XCTAssertNil(storedGrandchild.favoriteRank)
	}

	func testGetVisibleCachedMetadataHidesItemsBelowAPendingDeletion() throws {
		let folder = try cacheItem(named: "Folder", type: .folder)
		let child = try cacheItem(named: "Child", type: .file, parentID: XCTUnwrap(folder.id))
		let sibling = try cacheItem(named: "Sibling", type: .file)
		_ = try deletionTaskManager.createTask(for: folder, cloudPath: CloudPath("/Folder"))

		XCTAssertNil(try manager.getVisibleCachedMetadata(for: XCTUnwrap(folder.id)))
		XCTAssertNil(try manager.getVisibleCachedMetadata(for: XCTUnwrap(child.id)))
		XCTAssertEqual(sibling, try manager.getVisibleCachedMetadata(for: XCTUnwrap(sibling.id)))
		XCTAssertNil(try manager.getVisibleCachedMetadata(for: XCTUnwrap(sibling.id) + 1))
	}

	func testWorkingSetExcludesSubtreeOfPendingDeletion() throws {
		let folder = try cacheItem(named: "Folder", type: .folder)
		let subfolder = try cacheItem(named: "Subfolder", type: .folder, parentID: XCTUnwrap(folder.id))
		let taggedGrandchild = try cacheItem(named: "Tagged", type: .file, parentID: XCTUnwrap(subfolder.id))
		try manager.setTagData(to: Data("Tag".utf8), forItemWithID: XCTUnwrap(taggedGrandchild.id))
		let taskRecord = try deletionTaskManager.createTask(for: folder, cloudPath: CloudPath("/Folder")).taskRecord

		XCTAssert(try manager.getAllCachedMetadataInsideWorkingSet().isEmpty)

		try deletionTaskManager.removeTaskRecord(taskRecord)
		XCTAssertEqual([taggedGrandchild.id], try manager.getAllCachedMetadataInsideWorkingSet().map(\.id))
	}

	// MARK: Vanished Items

	func testRemoveFilesWithoutLocalContentKeepsFilesWithARecordOrACachedFile() throws {
		let uploading = try cacheItem(named: "Uploading", type: .file)
		let downloaded = try cacheItem(named: "Downloaded", type: .file)
		let vanished = try [cacheItem(named: "First", type: .file), cacheItem(named: "Second", type: .file)].map { try XCTUnwrap($0.id) }
		let other = try cacheItem(named: "Other", type: .file)
		try inMemoryDB.insertUploadTaskRecord(for: uploading)
		try inMemoryDB.write { db in
			try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: XCTUnwrap(downloaded.id), localLastModifiedDate: Date(), localURL: URL(fileURLWithPath: "/Downloaded")).insert(db)
		}

		let removedIDs = try manager.removeFilesWithoutLocalContent(withIDs: [XCTUnwrap(uploading.id), XCTUnwrap(downloaded.id), 999] + vanished)

		XCTAssertEqual(vanished, removedIDs.sorted())
		XCTAssertEqual([uploading.id, downloaded.id, other.id], try manager.getVisibleCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue).map(\.id))
	}

	func testEverythingAtOrBelowAMarkedFolderIsLost() throws {
		let lostFolder = try cacheItem(named: "Lost", type: .folder)
		let subfolder = try cacheItem(named: "Subfolder", type: .folder, parentID: XCTUnwrap(lostFolder.id))
		let deepFolder = try cacheItem(named: "Deep", type: .folder, parentID: XCTUnwrap(subfolder.id))
		let deepFile = try cacheItem(named: "File", type: .file, parentID: XCTUnwrap(deepFolder.id))
		let package = try cacheFailedItem(named: "Package", type: .folder, parentID: XCTUnwrap(lostFolder.id), isPlaceholderItem: true)
		let packageFile = try cacheFailedItem(named: "File", type: .file, parentID: XCTUnwrap(package.id), isPlaceholderItem: true)
		let failedFolder = try cacheFailedItem(named: "Failed", type: .folder)
		let failedFile = try cacheFailedItem(named: "File", type: .file, parentID: XCTUnwrap(failedFolder.id))
		try markAsGone(lostFolder)

		for lost in [lostFolder, subfolder, deepFolder, deepFile, package, packageFile] {
			XCTAssert(try manager.isLost(itemWithID: XCTUnwrap(lost.id)), lost.name)
		}
		for other in [failedFolder, failedFile] {
			XCTAssertFalse(try manager.isLost(itemWithID: XCTUnwrap(other.id)), other.name)
		}
		XCTAssertFalse(try manager.isLost(itemWithID: NSFileProviderItemIdentifier.rootContainerDatabaseValue))
		XCTAssertFalse(try manager.isLost(itemWithID: 999))
	}

	func testChangesOfAMarkedFolderKeepTheMark() throws {
		let folder = try cacheItem(named: "Folder", type: .folder)
		let id = try XCTUnwrap(folder.id)
		try markAsGone(folder)
		let changes: [(String, () throws -> Void)] = [
			("status", { try self.manager.setStatusCode(to: .isUploaded, forItemWithID: id) }),
			("tag", { try self.manager.setTagData(to: Data("Tag".utf8), forItemWithID: id) }),
			("name", { try self.manager.setCloudName(to: "Renamed", forItemWithID: id) }),
			("move", {
				let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
				let task = try self.reparentTaskManager.admitMove(folder, sourceCloudPath: CloudPath("/Renamed"), targetCloudPath: CloudPath("/Moved"), newParentID: rootID, newName: "Moved")
				_ = try self.reparentTaskManager.finishMove(task.taskRecord)
			})
		]
		for (description, change) in changes {
			try change()
			XCTAssertEqual(true, try manager.getCachedMetadata(for: id)?.isGoneFromTheCloud, description)
		}
	}

	func testOnlyAListingThatMayReturnLostFoldersClearsTheMark() throws {
		for (listedName, isOutdated) in [("Folder", false), ("FOLDER", true)] {
			let folder = try cacheItem(named: "Folder", type: .folder)
			let id = try XCTUnwrap(folder.id)
			try markAsGone(folder)
			if isOutdated {
				try manager.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			}
			let caseMatching = CaseMatching.claim(hasItemLookupFailures: false)
			func list(_ name: String, mayReturnLostFolders: Bool) throws -> ListingCacheResult {
				let listed = ItemMetadata(name: name, type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
				return try manager.cacheListedMetadata([listed], caseMatching: caseMatching, mayReturnLostFolders: mayReturnLostFolders)
			}

			XCTAssertEqual([], try list(listedName, mayReturnLostFolders: false).returnedFolderIDs, listedName)
			XCTAssertEqual(true, try manager.getCachedMetadata(for: id)?.isGoneFromTheCloud, listedName)

			XCTAssertEqual([id], try list(listedName, mayReturnLostFolders: true).returnedFolderIDs, listedName)
			XCTAssertEqual(false, try manager.getCachedMetadata(for: id)?.isGoneFromTheCloud, listedName)
			XCTAssertEqual([], try list(listedName, mayReturnLostFolders: true).returnedFolderIDs, listedName)
			try manager.removeItemMetadata(with: id)
		}
	}

	private func markAsGone(_ folder: ItemMetadata) throws {
		folder.isGoneFromTheCloud = true
		try inMemoryDB.update(folder)
	}

	private func cacheFailedItem(named name: String, type: CloudItemType, parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue, isPlaceholderItem: Bool = false) throws -> ItemMetadata {
		let itemMetadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: isPlaceholderItem)
		try manager.cacheMetadata(itemMetadata)
		return itemMetadata
	}

	// MARK: Placeholder Being Created

	func testListingNeverClaimsPlaceholderRow() throws {
		try assertListingNeverClaimsPlaceholderRow(listedType: .file)
	}

	func testListingNeverClaimsPlaceholderRowOfOtherType() throws {
		try assertListingNeverClaimsPlaceholderRow(listedType: .folder)
	}

	private func assertListingNeverClaimsPlaceholderRow(listedType: CloudItemType, file: StaticString = #filePath, line: UInt = #line) throws {
		let placeholderMetadata = ItemMetadata(name: "Report.pdf", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		try manager.cacheMetadata(placeholderMetadata)
		let listedMetadata = ItemMetadata(name: "Report.pdf", type: listedType, size: 42, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		try manager.cacheMetadata(listedMetadata)

		XCTAssertNotEqual(placeholderMetadata.id, listedMetadata.id, "The listed item took the placeholder's row", file: file, line: line)
		let storedPlaceholder = try XCTUnwrap(manager.getCachedMetadata(for: XCTUnwrap(placeholderMetadata.id)), file: file, line: line)
		XCTAssert(storedPlaceholder.isPlaceholderItem, file: file, line: line)
		XCTAssertEqual(.uploadError, storedPlaceholder.statusCode, file: file, line: line)
		XCTAssertEqual(.file, storedPlaceholder.type, file: file, line: line)
		XCTAssertEqual(listedMetadata.id, try manager.getCachedMetadata(for: CloudPath("/Report.pdf"))?.id, "A path lookup prefers the item that reached the cloud", file: file, line: line)
	}

	func testListedItemClaimsNoRowOfAnotherType() throws {
		for listedName in ["Report", "REPORT"] {
			for (cachedType, listedType) in [(.file, .folder), (.folder, .file)] as [(CloudItemType, CloudItemType)] {
				let cached = try cacheItem(named: "Report", type: cachedType)
				try manager.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

				let listed = ItemMetadata(name: listedName, type: listedType, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
				try manager.cacheMetadata([listed])

				XCTAssertNotEqual(cached.id, listed.id)
				let cachedRow = try XCTUnwrap(manager.getCachedMetadata(for: XCTUnwrap(cached.id)))
				XCTAssertEqual(cachedType, cachedRow.type)
				XCTAssert(cachedRow.isMaybeOutdated)
				try manager.removeItemMetadata(with: XCTUnwrap(cached.id))
				try manager.removeItemMetadata(with: XCTUnwrap(listed.id))
			}
		}
	}

	/// Vault format 6 allows a file and a folder of one name.
	func testPathLookupLeadsThroughTheFolderBesideAFileOfItsName() throws {
		let file = try cacheItem(named: "Report", type: .file)
		let folder = try cacheItem(named: "Report", type: .folder)
		let child = try cacheItem(named: "Child", type: .file, parentID: XCTUnwrap(folder.id))
		XCTAssertLessThan(try XCTUnwrap(file.id), try XCTUnwrap(folder.id))

		XCTAssertEqual(child.id, try manager.getCachedMetadata(for: CloudPath("/Report/Child"))?.id, "An import into the folder would miss the existing child")
	}

	func testFolderLookupPassesOverAFileOfTheSameName() throws {
		let file = try cacheItem(named: "Report", type: .file)
		XCTAssertNil(try manager.getCachedFolderMetadata(for: CloudPath("/Report")))

		let folder = try cacheItem(named: "Report", type: .folder)
		XCTAssertLessThan(try XCTUnwrap(file.id), try XCTUnwrap(folder.id))
		XCTAssertEqual(folder.id, try manager.getCachedFolderMetadata(for: CloudPath("/Report"))?.id)
	}

	func testMatchingChildrenLeaveOutAPendingDeletion() throws {
		let folder = try cacheItem(named: "PHOTOS", type: .folder)
		let deleted = try cacheItem(named: "Photos", type: .file)
		_ = try cacheItem(named: "Photos", type: .file, parentID: XCTUnwrap(folder.id))
		_ = try deletionTaskManager.createTask(for: deleted, cloudPath: CloudPath("/Photos"))

		XCTAssertEqual([folder.id], try manager.getCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, matching: ["photos"]).map(\.id))
	}

	func testListingWaitsForFolderBeingCreated() throws {
		try assertListingWaitsForPlaceholderBeingCreated(type: .folder, listedName: "Photos")
	}

	func testListingWaitsForFileBeingUploaded() throws {
		try assertListingWaitsForPlaceholderBeingCreated(type: .file, listedName: "Photos")
	}

	func testListingWaitsForPlaceholderBeingCreatedWhoseNameMatchesByCaseOnly() throws {
		try assertListingWaitsForPlaceholderBeingCreated(type: .folder, listedName: "PHOTOS")
	}

	/// The listed item is the placeholder's own creation, visible in the cloud before the creation committed locally.
	private func assertListingWaitsForPlaceholderBeingCreated(type: CloudItemType, listedName: String, file: StaticString = #filePath, line: UInt = #line) throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let placeholder = ItemMetadata(name: "Photos", type: type, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try manager.cacheMetadata(placeholder)
		let placeholderID = try XCTUnwrap(placeholder.id, file: file, line: line)
		if type == .file {
			try inMemoryDB.insertUploadTaskRecord(for: placeholder)
		}
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let listed = ItemMetadata(name: listedName, type: type, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		let deferringPlaceholderIDs = try manager.cacheMetadata([listed])

		XCTAssertEqual([placeholderID], deferringPlaceholderIDs, file: file, line: line)
		XCTAssertNil(listed.id, "Cached the listed item next to the placeholder", file: file, line: line)
		XCTAssertEqual([placeholderID], try manager.getVisibleCachedMetadata(withParentID: rootID).map(\.id), file: file, line: line)

		// The creation succeeds.
		placeholder.isPlaceholderItem = false
		placeholder.statusCode = .isUploaded
		try inMemoryDB.update(placeholder)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let relisted = ItemMetadata(name: listedName, type: type, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		XCTAssert(try manager.cacheMetadata([relisted]).isEmpty, file: file, line: line)
		XCTAssertEqual(placeholderID, relisted.id, file: file, line: line)
		XCTAssertEqual([placeholderID], try manager.getVisibleCachedMetadata(withParentID: rootID).map(\.id), file: file, line: line)
	}

	func testListingDoesNotWaitForPlaceholderWithRecordedUploadError() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		// The status still says uploading, while the task record already holds the error.
		let placeholder = ItemMetadata(name: "Report.pdf", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try manager.cacheMetadata(placeholder)
		try inMemoryDB.insertUploadTaskRecord(for: placeholder, error: NSFileProviderError(.filenameCollision) as NSError)
		let listed = ItemMetadata(name: "Report.pdf", type: .file, size: 42, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		XCTAssert(try manager.cacheMetadata([listed]).isEmpty)

		XCTAssertNotNil(listed.id)
		XCTAssertNotEqual(placeholder.id, listed.id)
		XCTAssertEqual(2, try manager.getVisibleCachedMetadata(withParentID: rootID).count)
	}

	func testListingWaitingForPlaceholderKeepsCaseOnlySiblingFromCleanup() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let sibling = try cacheItem(named: "PHOTOS", type: .folder)
		let placeholder = ItemMetadata(name: "Photos", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try manager.cacheMetadata(placeholder)
		try manager.flagAllItemsAsMaybeOutdated(withParentID: rootID)
		let listed = ItemMetadata(name: "photos", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		XCTAssertEqual([placeholder.id], try manager.cacheMetadata([listed]).map { $0 })

		XCTAssertNil(listed.id)
		XCTAssert(try manager.getMaybeOutdatedItems(withParentID: rootID).isEmpty)
		XCTAssertEqual("PHOTOS", try manager.getCachedMetadata(for: XCTUnwrap(sibling.id))?.name)
	}

	func testGetUnfinishedPlaceholdersWithoutUploadTask() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		let unregisteredFile = ItemMetadata(name: "Unregistered", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		let uploadingFile = ItemMetadata(name: "Uploading", type: .file, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		let failedFolder = ItemMetadata(name: "Failed", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		let uploaded = ItemMetadata(name: "Uploaded", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata([folder, unregisteredFile, uploadingFile, failedFolder, uploaded])
		try inMemoryDB.insertUploadTaskRecord(for: uploadingFile)

		// The root row carries the placeholder flag from the initial migration, and is left out too.
		XCTAssertEqual([folder.id, unregisteredFile.id], try manager.getUnfinishedPlaceholdersWithoutUploadTask().map(\.id).sorted { $0! < $1! })
	}

	private func cacheItem(named name: String, type: CloudItemType, parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue) throws -> ItemMetadata {
		let itemMetadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try manager.cacheMetadata(itemMetadata)
		return itemMetadata
	}
}

extension ItemMetadata: Comparable {
	public static func < (lhs: ItemMetadata, rhs: ItemMetadata) -> Bool {
		return lhs.name < rhs.name
	}
}

extension ItemMetadataManager {
	/// Caches the items like the last page of a listing.
	@discardableResult
	func cacheMetadata(_ metadataList: [ItemMetadata]) throws -> Set<Int64> {
		return try cacheListedMetadata(metadataList, caseMatching: .claim(hasItemLookupFailures: false), mayReturnLostFolders: true).deferringPlaceholderIDs
	}

	func getVisibleCachedMetadata(withParentID parentID: Int64) throws -> [ItemMetadata] {
		return try getVisibleCachedMetadata(withParentID: parentID, afterID: nil, limit: .max)
	}

	func getMaybeOutdatedItems(withParentID parentID: Int64) throws -> [ItemMetadata] {
		return try getMaybeOutdatedItems(withParentID: parentID, afterID: nil, limit: .max)
	}
}
