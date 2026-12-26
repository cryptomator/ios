//
//  CachedFileManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 20.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class CachedFileManagerTests: CacheTestCase {
	var manager: CachedFileDBManager!
	var metadataManager: ItemMetadataDBManager!

	var inMemoryDB: DatabaseQueue!

	override func setUpWithError() throws {
		try super.setUpWithError()
		inMemoryDB = try DatabaseQueue()
		try DatabaseHelper.migrate(inMemoryDB)
		manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: .init(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests"))
		metadataManager = ItemMetadataDBManager(database: inMemoryDB)
	}

	func testCacheLocalFileInfo() throws {
		let date = Date(timeIntervalSince1970: 0)
		let localURLForItem = URL(fileURLWithPath: "/foo")
		try manager.cacheLocalFileInfo(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue, localURL: localURLForItem, lastModifiedDate: date)
		guard let localCachedFileInfo = try manager.getLocalCachedFileInfo(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue) else {
			XCTFail("No localCachedFileInfo found for rootContainerId")
			return
		}
		XCTAssertEqual(date, localCachedFileInfo.lastModifiedDate)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, localCachedFileInfo.correspondingItem)
		XCTAssertEqual(localURLForItem, localCachedFileInfo.localURL)
	}

	func testHasCurrentVersionLocalWithOneSecondAccurcay() throws {
		let calendar = Calendar(identifier: .gregorian)
		let firstDateComp = DateComponents(year: 2020, month: 1, day: 2, hour: 0, minute: 0, second: 0, nanosecond: 0)
		let secondDateComp = DateComponents(year: 2020, month: 1, day: 2, hour: 0, minute: 0, second: 0, nanosecond: 10_000_000)

		let firstDate = try XCTUnwrap(calendar.date(from: firstDateComp))
		let secondDate = try XCTUnwrap(calendar.date(from: secondDateComp))

		let localURLForItem = URL(fileURLWithPath: "/foo")
		try manager.cacheLocalFileInfo(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue, localURL: localURLForItem, lastModifiedDate: firstDate)
		guard let localCachedFileInfo = try manager.getLocalCachedFileInfo(for: NSFileProviderItemIdentifier.rootContainerDatabaseValue) else {
			XCTFail("No localCachedFileInfo found for rootContainerId")
			return
		}
		XCTAssertTrue(localCachedFileInfo.isCurrentVersion(lastModifiedDateInCloud: secondDate))

		let thirdDateComp = DateComponents(year: 2020, month: 1, day: 2, hour: 0, minute: 0, second: 1, nanosecond: 0)
		let thirdDate = try XCTUnwrap(calendar.date(from: thirdDateComp))
		XCTAssertFalse(localCachedFileInfo.isCurrentVersion(lastModifiedDateInCloud: thirdDate))
	}

	func testRemoveCachedFile() throws {
		let url = tmpDirURL.appendingPathComponent("foo")
		let metadata = ItemMetadata(id: 2, name: "Foo", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let data = getRandomData(sizeInBytes: 256)
		try createTestData(localURL: url, data: data, metadata: metadata)

		XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

		try manager.removeCachedFile(for: XCTUnwrap(metadata.id))
		XCTAssertNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata.id)))
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		XCTAssertEqual(1, try inMemoryDB.read { try EvictedVersion.fetchCount($0) })
		XCTAssertNoThrow(try metadataManager.removeItemMetadata(with: XCTUnwrap(metadata.id)), "The remembered version would keep the row of a deleted item")
		XCTAssertEqual(0, try inMemoryDB.read { try EvictedVersion.fetchCount($0) }, "Kept the version of a deleted item")
	}

	func testRemoveCachedFileForPendingUpload() throws {
		let url = tmpDirURL.appendingPathComponent("foo")
		let metadata = ItemMetadata(id: 2, name: "Foo", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let data = getRandomData(sizeInBytes: 256)
		try createTestData(localURL: url, data: data, metadata: metadata)

		XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

		// Simulate Pending Upload of file foo
		try inMemoryDB.insertUploadTaskRecord(for: metadata)

		XCTAssertThrowsError(try manager.removeCachedFile(for: XCTUnwrap(metadata.id))) { error in
			guard case CachedFileManagerError.fileHasUnsyncedEdits = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}

		XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata.id)))
	}

	func testEvictCachedFileRefusesItemThatNeverReachedTheCloud() throws {
		let url = tmpDirURL.appendingPathComponent("foo")
		let metadata = ItemMetadata(id: 2, name: "Foo", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try createTestData(localURL: url, data: getRandomData(sizeInBytes: 256), metadata: metadata)
		let id = try XCTUnwrap(metadata.id)

		assertThrowsUnsyncedEdits(try manager.evictCachedFile(for: id))
		XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))

		metadata.isPlaceholderItem = false
		try inMemoryDB.update(metadata)
		try manager.evictCachedFile(for: id)
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
	}

	func testRemoveCachedFileForMissingFile() throws {
		let url = tmpDirURL.appendingPathComponent("foo")
		let metadata = ItemMetadata(id: 2, name: "Foo", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let data = getRandomData(sizeInBytes: 256)
		try createTestData(localURL: url, data: data, metadata: metadata)
		try FileManager.default.removeItem(at: url)

		try manager.removeCachedFile(for: XCTUnwrap(metadata.id))
		XCTAssertNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata.id)))
	}

	func testRemoveCachedFileForFailingFileRemoval() throws {
		let url = tmpDirURL.appendingPathComponent("foo")
		let metadata = ItemMetadata(id: 2, name: "Foo", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let data = getRandomData(sizeInBytes: 256)

		let cachedFileManagerHelperMock = CachedFileManagerHelperMock()
		var removedFiles = [URL]()
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: cachedFileManagerHelperMock)

		try createTestData(localURL: url, data: data, metadata: metadata, cacheManager: manager)

		cachedFileManagerHelperMock.removeItemClosure = { passedURL in
			XCTAssertEqual(url, passedURL)
			removedFiles.append(passedURL)
			throw CocoaError(.fileWriteNoPermission)
		}

		XCTAssertThrowsError(try manager.removeCachedFile(for: XCTUnwrap(metadata.id))) { error in
			guard case CocoaError.fileWriteNoPermission = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata.id)))
		XCTAssertEqual([url], removedFiles)
	}

	func testGetLocalCacheSizeInBytes() throws {
		let urls = [tmpDirURL.appendingPathComponent("foo"),
		            tmpDirURL.appendingPathComponent("bar")]
		let metadata = urls.enumerated().map { idx, url in ItemMetadata(id: Int64(idx + 2), name: url.lastPathComponent, type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		let data = getRandomData(sizeInBytes: 256)

		for (index, url) in urls.enumerated() {
			try createTestData(localURL: url, data: data, metadata: metadata[index])
		}

		XCTAssertEqual(512, try manager.getLocalCacheSizeInBytes())
	}

	func testGetLocalCacheSizeInBytesFiltersOutPendingUploads() throws {
		let urls = [tmpDirURL.appendingPathComponent("foo"),
		            tmpDirURL.appendingPathComponent("bar")]
		let metadata = urls.enumerated().map { idx, url in ItemMetadata(id: Int64(idx + 2), name: url.lastPathComponent, type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		let data = getRandomData(sizeInBytes: 256)

		for (index, url) in urls.enumerated() {
			try createTestData(localURL: url, data: data, metadata: metadata[index])
		}

		// Simulate Pending Upload of file foo
		try inMemoryDB.insertUploadTaskRecord(for: metadata[0])

		XCTAssertEqual(256, try manager.getLocalCacheSizeInBytes())
	}

	func testGetLocalCacheSizeInBytesFiltersOutPlaceholders() throws {
		let urls = [tmpDirURL.appendingPathComponent("foo"),
		            tmpDirURL.appendingPathComponent("bar")]
		let metadata = [ItemMetadata(id: 2, name: "foo", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true),
		                ItemMetadata(id: 3, name: "bar", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)]
		let data = getRandomData(sizeInBytes: 256)

		for (index, url) in urls.enumerated() {
			try createTestData(localURL: url, data: data, metadata: metadata[index])
		}

		XCTAssertEqual(256, try manager.getLocalCacheSizeInBytes())
	}

	func testClearCache() throws {
		let urls = [tmpDirURL.appendingPathComponent("foo"),
		            tmpDirURL.appendingPathComponent("bar")]
		let metadata = urls.enumerated().map { idx, url in ItemMetadata(id: Int64(idx + 2), name: url.lastPathComponent, type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		let data = getRandomData(sizeInBytes: 256)

		for (index, url) in urls.enumerated() {
			try createTestData(localURL: url, data: data, metadata: metadata[index])
		}

		try manager.clearCache()

		for (index, url) in urls.enumerated() {
			XCTAssertNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata[index].id)))
			XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		}
	}

	/// A package child that has no upload task record yet still holds the only copy of its bytes.
	func testClearCacheKeepsPlaceholders() throws {
		let url = tmpDirURL.appendingPathComponent("foo")
		let metadata = ItemMetadata(id: 2, name: "foo", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try createTestData(localURL: url, data: getRandomData(sizeInBytes: 256), metadata: metadata)

		try manager.clearCache()

		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata.id)))
		XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
	}

	func testClearCacheRollback() throws {
		let urls = [tmpDirURL.appendingPathComponent("foo"),
		            tmpDirURL.appendingPathComponent("bar"),
		            tmpDirURL.appendingPathComponent("baz")]
		let metadata = urls.enumerated().map { idx, url in ItemMetadata(id: Int64(idx + 2), name: url.lastPathComponent, type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		let data = getRandomData(sizeInBytes: 256)

		let cachedFileManagerHelperMock = CachedFileManagerHelperMock()
		var removedFiles = [URL]()
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: cachedFileManagerHelperMock)

		for (index, url) in urls.enumerated() {
			try createTestData(localURL: url, data: data, metadata: metadata[index], cacheManager: manager)
		}

		cachedFileManagerHelperMock.removeItemClosure = { url in
			if url == urls[1] {
				throw CocoaError(.fileWriteNoPermission)
			} else {
				removedFiles.append(url)
			}
		}

		try manager.clearCache()

		XCTAssertNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata[0].id)))
		XCTAssert(removedFiles.contains(urls[0]))
		XCTAssertNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata[2].id)))
		XCTAssert(removedFiles.contains(urls[2]))

		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata[1].id)))
		XCTAssertFalse(removedFiles.contains(urls[1]))
	}

	func testClearCacheKeepsFileThatChangedAfterItWasCached() throws {
		let (editedID, editedURL) = try cacheFile(named: "Edited", sizeInBytes: 256)
		try setCachingDateBackByAnHour(for: editedID)

		try assertClearCacheKeepsOnly(editedID, at: editedURL)
	}

	func testClearCacheKeepsFileWithADateInTheFuture() throws {
		let (futureID, futureURL) = try cacheFile(named: "Future", sizeInBytes: 256)
		try setModificationDate(Date().addingTimeInterval(3600), of: futureURL)

		try assertClearCacheKeepsOnly(futureID, at: futureURL)
	}

	private func assertClearCacheKeepsOnly(_ keptID: Int64, at keptURL: URL, file: StaticString = #filePath, line: UInt = #line) throws {
		let (unchangedID, unchangedURL) = try cacheFile(named: "Unchanged", sizeInBytes: 128)

		XCTAssertEqual(128, try manager.getLocalCacheSizeInBytes(), file: file, line: line)
		try manager.clearCache()

		XCTAssert(FileManager.default.fileExists(atPath: keptURL.path), file: file, line: line)
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: keptID), file: file, line: line)
		XCTAssertFalse(FileManager.default.fileExists(atPath: unchangedURL.path), file: file, line: line)
		XCTAssertNil(try manager.getLocalCachedFileInfo(for: unchangedID), file: file, line: line)
	}

	func testGetLocalCachedFileInfoBatch() throws {
		let urls = [tmpDirURL.appendingPathComponent("foo"),
		            tmpDirURL.appendingPathComponent("bar")]
		let metadata = urls.enumerated().map { idx, url in ItemMetadata(id: Int64(idx + 2), name: url.lastPathComponent, type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false) }
		let data = getRandomData(sizeInBytes: 256)

		for (index, url) in urls.enumerated() {
			try createTestData(localURL: url, data: data, metadata: metadata[index])
		}

		let ids = try [XCTUnwrap(metadata[0].id), 999, XCTUnwrap(metadata[1].id)]
		let results = try manager.getLocalCachedFileInfo(forIds: ids)

		XCTAssertEqual(results.count, 3)
		XCTAssertEqual(results[0]?.correspondingItem, metadata[0].id)
		XCTAssertNil(results[1])
		XCTAssertEqual(results[2]?.correspondingItem, metadata[1].id)
	}

	func testGetLocalCachedFileInfoBatchEmpty() throws {
		let results = try manager.getLocalCachedFileInfo(forIds: [])
		XCTAssertTrue(results.isEmpty)
	}

	// MARK: Unreported Edits

	func testRemoveCachedFileKeepsUnreportedEdit() throws {
		let (id, url) = try cacheFile(named: "Edited", sizeInBytes: 256)
		try setCachingDateBackByAnHour(for: id)

		assertThrowsUnsyncedEdits(try manager.removeCachedFile(for: id))

		XCTAssert(FileManager.default.fileExists(atPath: url.path))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))
	}

	func testRemoveContentsRemovesNothingWhileADescendantHoldsAnUnreportedEdit() throws {
		let tree = try createFolderTree()
		try setCachingDateBackByAnHour(for: XCTUnwrap(tree.fileIDs.last))

		assertThrowsUnsyncedEdits(try manager.removeContents(ofFolderWithID: tree.folderID))

		try assertComplete(tree)
	}

	/// An earlier version turned a file into the folder while an editor had it open, and the editor's save can't be registered anymore.
	func testRemoveContentsRemovesNothingWhileTheFolderHoldsAnUnreportedEditOfItsOwn() throws {
		let tree = try createFolderTree()
		let url = tmpDirURL.appendingPathComponent("Former File")
		try Data("Edit".utf8).write(to: url)
		try manager.cacheLocalFileInfo(for: tree.folderID, localURL: url, lastModifiedDate: nil)
		try setCachingDateBackByAnHour(for: tree.folderID)

		assertThrowsUnsyncedEdits(try manager.removeContents(ofFolderWithID: tree.folderID))

		try assertComplete(tree)
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: tree.folderID))
		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	/// An editor holds the coordination while the file already passed the first check.
	func testFileSavedWhileItsRemovalWaitsIsKept() throws {
		let (id, url) = try cacheFile(named: "File", sizeInBytes: 256)
		let fileManagerHelper = CachedFileManagerHelperMock()
		let helper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests")
		fileManagerHelper.removeItemWithCheckClosure = { url, check in
			try Data("Saved meanwhile".utf8).write(to: url)
			try self.setModificationDate(Date().addingTimeInterval(1), of: url)
			try helper.removeItem(at: url, check: check)
		}
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: fileManagerHelper)

		try manager.clearCache()
		XCTAssertEqual("Saved meanwhile", try String(contentsOf: url, encoding: .utf8))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))

		assertThrowsUnsyncedEdits(try manager.removeCachedFile(for: id))
		XCTAssertEqual("Saved meanwhile", try String(contentsOf: url, encoding: .utf8))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))
	}

	private func assertThrowsUnsyncedEdits<T>(_ expression: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertThrowsError(try expression(), file: file, line: line) { error in
			guard case CachedFileManagerError.fileHasUnsyncedEdits = error else {
				XCTFail("Throws the wrong error: \(error)", file: file, line: line)
				return
			}
		}
	}

	private func cacheFile(named name: String, sizeInBytes: Int) throws -> (Int64, URL) {
		let id = try cacheItem(named: name, type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let url = tmpDirURL.appendingPathComponent(name)
		try getRandomData(sizeInBytes: sizeInBytes).write(to: url)
		try manager.cacheLocalFileInfo(for: id, localURL: url, lastModifiedDate: nil)
		return (id, url)
	}

	/// Makes the file look changed after it was cached.
	private func setCachingDateBackByAnHour(for id: Int64) throws {
		try inMemoryDB.write { db in
			_ = try LocalCachedFileInfo.filter(key: id).updateAll(db, LocalCachedFileInfo.Columns.localLastModifiedDate.set(to: Date().addingTimeInterval(-3600)))
		}
	}

	private func setModificationDate(_ modificationDate: Date, of url: URL) throws {
		try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: url.path)
	}

	// MARK: Remove Contents

	func testRemoveContentsRemovesTheWholeSubtree() throws {
		let tree = try createFolderTree()
		let sibling = try cacheItem(named: "Sibling", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

		try manager.removeContents(ofFolderWithID: tree.folderID)

		for id in [tree.subfolderID] + tree.fileIDs {
			XCTAssertNil(try metadataManager.getCachedMetadata(for: id))
			XCTAssertNil(try manager.getLocalCachedFileInfo(for: id))
		}
		for url in tree.fileURLs {
			XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		}
		XCTAssertNotNil(try metadataManager.getCachedMetadata(for: tree.folderID))
		XCTAssertNotNil(try metadataManager.getCachedMetadata(for: sibling))
	}

	func testRemoveContentsOfTheRootKeepsTheRoot() throws {
		let tree = try createFolderTree()
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue

		try manager.removeContents(ofFolderWithID: rootID)

		for id in [tree.folderID, tree.subfolderID] + tree.fileIDs {
			XCTAssertNil(try metadataManager.getCachedMetadata(for: id))
		}
		XCTAssertNotNil(try metadataManager.getCachedMetadata(for: rootID))
	}

	func testRemoveContentsRemovesNothingWhileADescendantHasAnUploadRecord() throws {
		let tree = try createFolderTree()
		let failedUpload = try XCTUnwrap(metadataManager.getCachedMetadata(for: XCTUnwrap(tree.fileIDs.last)))
		try inMemoryDB.insertUploadTaskRecord(for: failedUpload, error: NSFileProviderError(.serverUnreachable) as NSError)

		XCTAssertThrowsError(try manager.removeContents(ofFolderWithID: tree.folderID)) { error in
			guard case CachedFileManagerError.fileHasUnsyncedEdits = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}

		try assertComplete(tree)
	}

	func testRemoveContentsKeepsAllRowsWhenAFileCannotBeRemovedAndFinishesOnTheNextCall() throws {
		let tree = try createFolderTree()
		let fileManagerHelper = CachedFileManagerHelperMock()
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: fileManagerHelper)
		let helper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests")
		var removalCount = 0
		fileManagerHelper.removeItemClosure = { url in
			removalCount += 1
			if removalCount == 2 {
				throw CocoaError(.fileWriteNoPermission)
			}
			try helper.removeItem(at: url) { _ in }
		}

		XCTAssertThrowsError(try manager.removeContents(ofFolderWithID: tree.folderID))
		for id in [tree.subfolderID] + tree.fileIDs {
			XCTAssertNotNil(try metadataManager.getCachedMetadata(for: id))
		}
		for id in tree.fileIDs {
			XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))
		}

		try manager.removeContents(ofFolderWithID: tree.folderID)
		for id in [tree.subfolderID] + tree.fileIDs {
			XCTAssertNil(try metadataManager.getCachedMetadata(for: id))
		}
		for url in tree.fileURLs {
			XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		}
	}

	/// The rollback of an import that Files was never told of relies on it.
	func testRemoveContentsRemovesImportedFilesThatNeverReachedTheCloud() throws {
		let tree = try createFolderTree()
		let imported = try importFile(named: "Imported", parentID: tree.subfolderID)

		try manager.removeContents(ofFolderWithID: tree.folderID)

		XCTAssertNil(try metadataManager.getCachedMetadata(for: imported.id))
		XCTAssertFalse(FileManager.default.fileExists(atPath: imported.url.path))
	}

	// MARK: Vanished Items

	func testVanishedItemWithoutLocalOnlyContentIsRemovedCompletely() throws {
		let tree = try createFolderTree()
		let files = try (1 ... 600).map { index in
			let id = try cacheItem(named: "File \(index)", type: .file, parentID: tree.subfolderID)
			let url = tmpDirURL.appendingPathComponent("\(id)")
			try Data().write(to: url)
			try manager.cacheLocalFileInfo(for: id, localURL: url, lastModifiedDate: nil)
			return (id: id, url: url)
		}
		let siblingID = try cacheItem(named: "Sibling", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

		let removal = try manager.removeVanishedItem(withID: tree.folderID)

		XCTAssertEqual([tree.folderID, tree.subfolderID] + tree.fileIDs + files.map(\.id), removal.removedIDs.sorted())
		XCTAssertEqual([], removal.changedFolderIDs)
		XCTAssertEqual([siblingID], try metadataManager.getVisibleCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue).map(\.id))
		XCTAssertFalse((tree.fileURLs + files.map(\.url)).contains { FileManager.default.fileExists(atPath: $0.path) })
		XCTAssertEqual([], try manager.removeVanishedItem(withID: tree.folderID).removedIDs, "The row is gone")
	}

	func testVanishedFolderKeepsEachKindOfLocalOnlyFile() throws {
		let kinds: [(String, (Int64) throws -> Int64)] = [
			("failed upload", { parentID in
				let id = try self.downloadFile(named: "Kept", parentID: parentID).id
				try self.inMemoryDB.insertUploadTaskRecord(for: XCTUnwrap(self.metadataManager.getCachedMetadata(for: id)), error: NSFileProviderError(.serverUnreachable) as NSError)
				return id
			}),
			("unreported edit", { parentID in
				let id = try self.downloadFile(named: "Kept", parentID: parentID).id
				try self.setCachingDateBackByAnHour(for: id)
				return id
			}),
			("import", { try self.importFile(named: "Kept", parentID: $0).id })
		]
		for (description, createFile) in kinds {
			let tree = try createFolderTree()
			let deepFolderID = try cacheItem(named: "Deep", type: .folder, parentID: tree.subfolderID)
			let emptyFolderID = try cacheItem(named: "Empty", type: .folder, parentID: tree.folderID)
			let keptID = try createFile(deepFolderID)
			let url = try XCTUnwrap(manager.getLocalCachedFileInfo(for: keptID)).localURL
			let bytes = try Data(contentsOf: url)
			let lostFolderIDs = [tree.folderID, tree.subfolderID, deepFolderID]

			let removal = try manager.removeVanishedItem(withID: tree.folderID)

			XCTAssertEqual((tree.fileIDs + [emptyFolderID]).sorted(), removal.removedIDs.sorted(), description)
			XCTAssertEqual(lostFolderIDs, removal.changedFolderIDs.sorted(), description)
			for id in removal.removedIDs {
				XCTAssertNil(try metadataManager.getCachedMetadata(for: id), description)
			}
			for id in lostFolderIDs {
				let folder = try XCTUnwrap(metadataManager.getCachedMetadata(for: id), description)
				XCTAssert(folder.isGoneFromTheCloud, description)
				XCTAssertEqual(.isUploaded, folder.statusCode, description)
			}
			XCTAssertEqual(bytes, try Data(contentsOf: url), description)
			XCTAssertNotNil(try metadataManager.getCachedMetadata(for: keptID), description)

			let secondRemoval = try manager.removeVanishedItem(withID: tree.folderID)
			XCTAssertEqual([], secondRemoval.removedIDs, description)
			XCTAssertEqual([], secondRemoval.changedFolderIDs, description)
			try removeEverything()
		}
	}

	/// Files keeps showing the file that went, unless it is told to list the folder again.
	func testLostFolderThatLosesOnlyOneOfItsFilesIsReported() throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let fileIDs = try ["First", "Second"].map { try downloadFile(named: $0, parentID: folderID).id }
		for id in fileIDs {
			try inMemoryDB.insertUploadTaskRecord(for: XCTUnwrap(metadataManager.getCachedMetadata(for: id)), error: NSFileProviderError(.serverUnreachable) as NSError)
		}
		XCTAssertEqual([folderID], try manager.removeVanishedItem(withID: folderID).changedFolderIDs)
		_ = try inMemoryDB.write { try UploadTaskRecord.deleteOne($0, key: fileIDs[0]) }

		let removal = try manager.removeVanishedItem(withID: folderID)

		XCTAssertEqual([fileIDs[0]], removal.removedIDs)
		XCTAssertEqual([folderID], removal.changedFolderIDs)
	}

	/// The cloud still holds a folder where its waiting move takes it from, but a renamed one is gone with the folder that it is in.
	func testArrivingFolderIsNotMarkedAsGone() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: rootID)
		let sourceID = try cacheItem(named: "Source", type: .folder, parentID: rootID)
		let renamedID = try cacheItem(named: "Renamed", type: .folder, parentID: folderID)
		let movedID = try cacheItem(named: "Moved", type: .folder, parentID: folderID)
		let belowMovedID = try cacheItem(named: "Below", type: .folder, parentID: movedID)
		let nestedID = try cacheItem(named: "Nested", type: .folder, parentID: folderID)
		_ = try cacheItem(named: "File", type: .file, parentID: movedID)
		for parentID in [renamedID, belowMovedID, nestedID] {
			_ = try importFile(named: "Imported", parentID: parentID)
		}
		try inMemoryDB.write { db in
			try ReparentTaskRecord(correspondingItem: renamedID, sourceCloudPath: CloudPath("/Folder/Old Name"), targetCloudPath: CloudPath("/Folder/Renamed"), oldParentID: folderID, newParentID: folderID).insert(db)
			try ReparentTaskRecord(correspondingItem: movedID, sourceCloudPath: CloudPath("/Source/Moved"), targetCloudPath: CloudPath("/Folder/Moved"), oldParentID: sourceID, newParentID: folderID).insert(db)
			try ReparentTaskRecord(correspondingItem: nestedID, sourceCloudPath: CloudPath("/Folder/Moved/Nested"), targetCloudPath: CloudPath("/Folder/Nested"), oldParentID: movedID, newParentID: folderID).insert(db)
		}

		let removal = try manager.removeVanishedItem(withID: folderID)

		XCTAssertEqual([folderID, renamedID], try inMemoryDB.read { try ItemMetadata.filter(ItemMetadata.Columns.isGoneFromTheCloud).fetchAll($0) }.map(\.id))
		XCTAssertEqual([folderID, renamedID, movedID], removal.changedFolderIDs.sorted(), "Files has to list the folder again that lost its file")
	}

	func testVanishedFolderKeepsAFileWhoseDateCannotBeRead() throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let fileID = try cacheItem(named: "File", type: .file, parentID: folderID)
		let unreadableURL = tmpDirURL.appendingPathComponent("Unreadable", isDirectory: true)
		try FileManager.default.createDirectory(at: unreadableURL, withIntermediateDirectories: false)
		try Data("Content".utf8).write(to: unreadableURL.appendingPathComponent("File"))
		try manager.cacheLocalFileInfo(for: fileID, localURL: unreadableURL.appendingPathComponent("File"), lastModifiedDate: nil)
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadableURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadableURL.path)
		}

		XCTAssertEqual([folderID], try manager.removeVanishedItem(withID: folderID).changedFolderIDs)
		XCTAssertNotNil(try metadataManager.getCachedMetadata(for: fileID))
	}

	func testVanishedFolderLeavesAnImportAsItIs() throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let package = ItemMetadata(name: "Package", type: .folder, size: nil, parentID: folderID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManager.cacheMetadata(package)
		let imported = try importFile(named: "Imported", parentID: XCTUnwrap(package.id))
		let importedMetadata = try metadataManager.getCachedMetadata(for: imported.id)

		XCTAssertEqual([folderID], try manager.removeVanishedItem(withID: folderID).changedFolderIDs)

		XCTAssertEqual(package, try metadataManager.getCachedMetadata(for: XCTUnwrap(package.id)))
		XCTAssertEqual(importedMetadata, try metadataManager.getCachedMetadata(for: imported.id))
		XCTAssertEqual(0, try inMemoryDB.read { try UploadTaskRecord.fetchCount($0) }, "The import registers its uploads itself")
	}

	func testUnreportedEditInAVanishedFolderBecomesAFailedUploadWithItsBase() throws {
		let tree = try createFolderTree()
		let editedID = tree.fileIDs[1]
		let baseCloudDate = Date(timeIntervalSince1970: 10)
		try inMemoryDB.write { db in
			_ = try LocalCachedFileInfo.filter(key: editedID).updateAll(db, LocalCachedFileInfo.Columns.lastModifiedDate.set(to: baseCloudDate), LocalCachedFileInfo.Columns.contentHash.set(to: "BASE"))
		}
		try setCachingDateBackByAnHour(for: editedID)

		_ = try manager.removeVanishedItem(withID: tree.folderID)

		let taskRecord = try XCTUnwrap(inMemoryDB.read { try UploadTaskRecord.fetchOne($0, key: editedID) })
		XCTAssert(taskRecord.failed(with: .noSuchItem))
		XCTAssertEqual(baseCloudDate, taskRecord.baseCloudDate)
		XCTAssertEqual("BASE", taskRecord.baseContentHash)
		XCTAssertEqual(.uploadError, try metadataManager.getCachedMetadata(for: editedID)?.statusCode)
	}

	func testKeptFileGetsTheStatusOfItsRecord() throws {
		let tree = try createFolderTree()
		let file = try XCTUnwrap(metadataManager.getCachedMetadata(for: tree.fileIDs[0]))
		try inMemoryDB.insertUploadTaskRecord(for: file, error: NSFileProviderError(.serverUnreachable) as NSError)
		XCTAssertEqual(.isUploaded, file.statusCode)

		_ = try manager.removeVanishedItem(withID: tree.folderID)

		XCTAssertEqual(.uploadError, try metadataManager.getCachedMetadata(for: tree.fileIDs[0])?.statusCode)
	}

	func testVanishedFileWithAnEditStaysUnchanged() throws {
		let (id, _) = try cacheFile(named: "Edited", sizeInBytes: 16)
		try setCachingDateBackByAnHour(for: id)
		let itemMetadata = try metadataManager.getCachedMetadata(for: id)

		let removal = try manager.removeVanishedItem(withID: id)

		XCTAssertEqual([], removal.removedIDs)
		XCTAssertEqual([], removal.changedFolderIDs)
		XCTAssertEqual(itemMetadata, try metadataManager.getCachedMetadata(for: id))
		XCTAssertEqual(0, try inMemoryDB.read { try UploadTaskRecord.fetchCount($0) })
	}

	/// An earlier version turned a file into the folder.
	func testVanishedFolderWithOnlyAnEditOfItsOwnIsNoLostFolder() throws {
		let folderID = try cacheItem(named: "Former File", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let emptyFolderID = try cacheItem(named: "Empty", type: .folder, parentID: folderID)
		let url = tmpDirURL.appendingPathComponent("Former File")
		try Data("Edit".utf8).write(to: url)
		try manager.cacheLocalFileInfo(for: folderID, localURL: url, lastModifiedDate: nil)
		try setCachingDateBackByAnHour(for: folderID)

		var removal = try manager.removeVanishedItem(withID: folderID)
		XCTAssertEqual([], removal.removedIDs + removal.changedFolderIDs)
		XCTAssertNotNil(try metadataManager.getCachedMetadata(for: emptyFolderID))
		XCTAssertEqual(false, try metadataManager.getCachedMetadata(for: folderID)?.isGoneFromTheCloud)

		let imported = try importFile(named: "Imported", parentID: folderID)
		removal = try manager.removeVanishedItem(withID: folderID)
		XCTAssertEqual([folderID], removal.changedFolderIDs)
		XCTAssertEqual(true, try metadataManager.getCachedMetadata(for: folderID)?.isGoneFromTheCloud)
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: folderID))

		_ = try inMemoryDB.write { try LocalCachedFileInfo.deleteOne($0, key: imported.id) }
		try metadataManager.removeItemMetadata(with: imported.id)
		XCTAssertEqual([folderID], try manager.removeVanishedItem(withID: folderID).changedFolderIDs)
		XCTAssertEqual(false, try metadataManager.getCachedMetadata(for: folderID)?.isGoneFromTheCloud)
		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	func testFileSavedWhileItsVanishedFolderIsRemovedIsKept() throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let file = try downloadFile(named: "File", parentID: folderID)
		let fileManagerHelper = CachedFileManagerHelperMock()
		let helper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests")
		fileManagerHelper.removeItemWithCheckClosure = { url, check in
			try Data("Saved meanwhile".utf8).write(to: url)
			try self.setModificationDate(Date().addingTimeInterval(1), of: url)
			try helper.removeItem(at: url, check: check)
		}

		assertThrowsUnsyncedEdits(try CachedFileDBManager(database: inMemoryDB, fileManagerHelper: fileManagerHelper).removeVanishedItem(withID: folderID))

		XCTAssertEqual("Saved meanwhile", try String(contentsOf: file.url, encoding: .utf8))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: file.id))
		XCTAssertEqual(false, try metadataManager.getCachedMetadata(for: folderID)?.isGoneFromTheCloud)

		XCTAssertEqual([folderID], try manager.removeVanishedItem(withID: folderID).changedFolderIDs)
		XCTAssertEqual("Saved meanwhile", try String(contentsOf: file.url, encoding: .utf8))
	}

	/// With a caching date after the file's own, so that the file doesn't look edited.
	private func downloadFile(named name: String, parentID: Int64) throws -> (id: Int64, url: URL) {
		let id = try cacheItem(named: name, type: .file, parentID: parentID)
		let url = tmpDirURL.appendingPathComponent("\(id)")
		try Data("Content".utf8).write(to: url)
		try manager.cacheLocalFileInfo(for: id, localURL: url, lastModifiedDate: nil)
		return (id, url)
	}

	/// As a package import leaves it until the package's folder exists in the cloud.
	private func importFile(named name: String, parentID: Int64) throws -> (id: Int64, url: URL) {
		let itemMetadata = ItemMetadata(name: name, type: .file, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)
		let url = tmpDirURL.appendingPathComponent("\(id)")
		try Data("Imported".utf8).write(to: url)
		try manager.cacheLocalFileInfo(for: id, localURL: url, lastModifiedDate: nil)
		return (id, url)
	}

	private func removeEverything() throws {
		try inMemoryDB.write { db in
			try LocalCachedFileInfo.deleteAll(db)
			try ItemMetadata.filter(ItemMetadata.Columns.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue).deleteAll(db)
		}
	}

	private struct FolderTree {
		let folderID: Int64
		let subfolderID: Int64
		let fileIDs: [Int64]
		let fileURLs: [URL]
	}

	/// Folder with a cached file and a subfolder, which holds another cached file.
	private func createFolderTree() throws -> FolderTree {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let subfolderID = try cacheItem(named: "Subfolder", type: .folder, parentID: folderID)
		let fileIDs = try [cacheItem(named: "File", type: .file, parentID: folderID), cacheItem(named: "File", type: .file, parentID: subfolderID)]
		let fileURLs = try fileIDs.map { id in
			let url = tmpDirURL.appendingPathComponent("\(id)")
			try Data("Content".utf8).write(to: url)
			try manager.cacheLocalFileInfo(for: id, localURL: url, lastModifiedDate: nil)
			return url
		}
		return FolderTree(folderID: folderID, subfolderID: subfolderID, fileIDs: fileIDs, fileURLs: fileURLs)
	}

	private func assertComplete(_ tree: FolderTree, file: StaticString = #filePath, line: UInt = #line) throws {
		for id in [tree.folderID, tree.subfolderID] + tree.fileIDs {
			XCTAssertNotNil(try metadataManager.getCachedMetadata(for: id), file: file, line: line)
		}
		for id in tree.fileIDs {
			XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id), file: file, line: line)
		}
		for url in tree.fileURLs {
			XCTAssert(FileManager.default.fileExists(atPath: url.path), file: file, line: line)
		}
	}

	private func cacheItem(named name: String, type: CloudItemType, parentID: Int64) throws -> Int64 {
		let metadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManager.cacheMetadata(metadata)
		return try XCTUnwrap(metadata.id)
	}

	private func createTestData(localURL: URL, data: Data, metadata: ItemMetadata) throws {
		try createTestData(localURL: localURL, data: data, metadata: metadata, cacheManager: manager)
	}

	private func createTestData(localURL: URL, data: Data, metadata: ItemMetadata, cacheManager: CachedFileManager) throws {
		try createTestData(localURL: localURL, data: data, metadata: metadata, cacheManager: cacheManager, metadataManager: metadataManager)
	}
}

class CacheTestCase: XCTestCase {
	var tmpDirURL: URL!

	override func setUpWithError() throws {
		tmpDirURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: tmpDirURL, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try FileManager.default.removeItem(at: tmpDirURL)
	}

	func createTestData(localURL: URL, data: Data, metadata: ItemMetadata, cacheManager: CachedFileManager, metadataManager: ItemMetadataManager) throws {
		let date = Date(timeIntervalSince1970: 0)
		try data.write(to: localURL)
		try metadataManager.cacheMetadata(metadata)
		try cacheManager.cacheLocalFileInfo(for: metadata.id!, localURL: localURL, lastModifiedDate: date)
	}

	func getRandomData(sizeInBytes: Int) -> Data {
		let bytes = [UInt32](repeating: 0, count: sizeInBytes).map { _ in UInt32.random(in: UInt32.min ... UInt32.max) }
		return Data(bytes: bytes, count: sizeInBytes)
	}
}

/// @unchecked Sendable: test double, never touched concurrently
private class CachedFileManagerHelperMock: CachedFileManagerHelper, @unchecked Sendable {
	var removeItemClosure: ((URL) throws -> Void)?

	init() {
		super.init(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests")
	}

	var removeItemWithCheckClosure: ((URL, (URL) throws -> Void) throws -> Void)?

	override func removeItem(at url: URL, check: (URL) throws -> Void) throws {
		try removeItemClosure?(url)
		try removeItemWithCheckClosure?(url, check)
	}
}
