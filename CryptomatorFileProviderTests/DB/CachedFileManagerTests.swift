//
//  CachedFileManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 20.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import FileProvider
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class CachedFileManagerTests: CacheTestCase {
	var manager: CachedFileDBManager!
	var metadataManager: ItemMetadataDBManager!

	private let saveDelayLimit: TimeInterval = 600
	private let protections: [ReplacedVersionProtection] = [.full, .weak(saveDeadline: Date(timeIntervalSince1970: 1)), .ended(saveDeadline: Date(timeIntervalSince1970: 1)), .none]

	override func setUpWithError() throws {
		try super.setUpWithError()
		manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: .init(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests"), storageFolder: StorageFolder(url: tmpDirURL))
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

		for removal in [manager.removeCachedFile, manager.evictCachedFile] as [(Int64) throws -> Void] {
			assertThrowsUnsyncedEdits(try removal(XCTUnwrap(metadata.id)))

			XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
			XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: XCTUnwrap(metadata.id)))
		}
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
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: cachedFileManagerHelperMock, storageFolder: StorageFolder(url: tmpDirURL))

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
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: cachedFileManagerHelperMock, storageFolder: StorageFolder(url: tmpDirURL))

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
		try editedURL.saveEdit()

		try assertClearCacheKeepsOnly(editedID, at: editedURL)
	}

	func testClearCacheKeepsFileWithADateInTheFuture() throws {
		let (futureID, futureURL) = try cacheFile(named: "Future", sizeInBytes: 256)
		_ = try setGenerationIdentifier(nil, for: futureID)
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
		try url.saveEdit()

		assertThrowsUnsyncedEdits(try manager.removeCachedFile(for: id))
		assertThrowsUnsyncedEdits(try manager.evictCachedFile(for: id))

		XCTAssert(FileManager.default.fileExists(atPath: url.path))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))
	}

	func testRemoveContentsRemovesNothingWhileADescendantHoldsAnUnreportedEdit() throws {
		let tree = try createFolderTree()
		try XCTUnwrap(tree.fileURLs.last).saveEdit()

		assertThrowsUnsyncedEdits(try manager.removeContents(ofFolderWithID: tree.folderID))

		try assertComplete(tree)
	}

	/// An earlier version turned a file into the folder while an editor had it open, and the editor's save can't be registered anymore.
	func testRemoveContentsRemovesNothingWhileTheFolderHoldsAnUnreportedEditOfItsOwn() throws {
		let tree = try createFolderTree()
		let url = tmpDirURL.appendingPathComponent("Former File")
		try Data("Original".utf8).write(to: url)
		try manager.cacheLocalFileInfo(for: tree.folderID, localURL: url, lastModifiedDate: nil)
		try url.saveEdit()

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
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirURL))

		try manager.clearCache()
		XCTAssertEqual("Saved meanwhile", try String(contentsOf: url, encoding: .utf8))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))

		assertThrowsUnsyncedEdits(try manager.removeCachedFile(for: id))
		XCTAssertEqual("Saved meanwhile", try String(contentsOf: url, encoding: .utf8))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id))
	}

	func testSaveThatRestoredTheModificationDateIsAnEdit() throws {
		let (id, url) = try cacheFile(named: "File", sizeInBytes: 256)
		let modificationDate = Date(timeIntervalSince1970: 1)
		try setModificationDate(modificationDate, of: url)
		let entry = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id))
		XCTAssertNil(try entry.unreportedEditDate(ofFileAt: url))

		try url.saveEdit()

		XCTAssertEqual(modificationDate, try entry.unreportedEditDate(ofFileAt: url))
		XCTAssert(entry.mayHoldUnreportedEdit)
	}

	func testModificationDateDecidesOnlyWithoutAGenerationIdentifier() throws {
		let (id, url) = try cacheFile(named: "File", sizeInBytes: 256)
		let recordedGeneration = try XCTUnwrap(url.generationIdentifier())
		try setCachingDateBackByAnHour(for: id)
		for modificationDate in [Date(), Date().addingTimeInterval(3600)] {
			try setModificationDate(modificationDate, of: url)
			let isInTheFuture = modificationDate > Date()

			XCTAssertFalse(try setGenerationIdentifier(recordedGeneration, for: id).mayHoldUnreportedEdit, "The contents are the recorded ones")
			XCTAssertNotNil(try setGenerationIdentifier(Data([1]), for: id).unreportedEditDate(ofFileAt: url), "The date doesn't matter for other contents")

			let entry = try setGenerationIdentifier(nil, for: id)
			XCTAssert(entry.mayHoldUnreportedEdit)
			XCTAssertEqual(isInTheFuture, try entry.unreportedEditDate(ofFileAt: url) == nil)
		}
	}

	func testMissingFileIsNoEditWhateverItsEntrySays() throws {
		let (id, url) = try cacheFile(named: "File", sizeInBytes: 256)
		let uneditedEntry = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id))
		XCTAssertNotNil(uneditedEntry.generationIdentifier)
		let entryWithUnknownContents = try setGenerationIdentifier(LocalCachedFileInfo.unknownGeneration, for: id)
		XCTAssertNotNil(try entryWithUnknownContents.unreportedEditDate(ofFileAt: url))
		let entryWithoutIdentifier = try setGenerationIdentifier(nil, for: id)

		try FileManager.default.removeItem(at: url)

		XCTAssertNil(try url.generationIdentifier())
		for entry in [uneditedEntry, entryWithUnknownContents, entryWithoutIdentifier] {
			XCTAssertEqual(.missing, try entry.state(ofFileAt: url))
			XCTAssertFalse(entry.mayHoldUnreportedEdit)
		}
		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])
		XCTAssertNil(try manager.getLocalCachedFileInfo(for: id)?.generationIdentifier)
	}

	/// Between two looks at the file, it can go at any moment.
	func testFileThatIsRemovedDuringTheCheckIsNoEdit() throws {
		let editCount = OSAllocatedUnfairLock(initialState: 0)
		for _ in 1 ... 200 {
			let (id, url) = try cacheFile(named: "File", sizeInBytes: 16)
			let entry = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id))
			DispatchQueue.concurrentPerform(iterations: 2) { iteration in
				guard iteration == 0 else {
					try? FileManager.default.removeItem(at: url)
					return
				}
				for _ in 1 ... 20 where entry.mayHoldUnreportedEdit {
					editCount.withLock { $0 += 1 }
				}
			}
			XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
		}
		XCTAssertEqual(0, editCount.withLock { $0 })
	}

	/// The file has no identifier as long as the mapping exists, and the app gives it its earlier date back.
	func testFileThatAnAppWritesToThroughAMappingIsAnEdit() throws {
		let (id, url) = try cacheFile(named: "Mapped", sizeInBytes: 256)
		try cacheMainFile(at: url, ofItemWithID: id, contentHash: url.computeContentHash())
		let modificationDate = Date(timeIntervalSince1970: 1)
		let mapping = try WritableMapping(of: url)

		for isMapped in [true, false] {
			if isMapped {
				mapping.write("Edit")
			} else {
				mapping.unmap()
			}
			try setModificationDate(modificationDate, of: url)
			XCTAssertEqual(isMapped, try url.generationIdentifier() == nil, "The mapping has to hide the identifier")
			try manager.trackFilesOnDisk(ofItemsWithIDs: [id])

			let entry = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id))
			XCTAssertNotNil(entry.generationIdentifier)
			XCTAssertEqual(modificationDate, try entry.unreportedEditDate(ofFileAt: url), "Mapped: \(isMapped)")
			XCTAssert(try entry.mayHoldUnreportedEdit(at: url), "Mapped: \(isMapped)")
			try assertClearCacheKeepsOnly(id, at: url)
		}
	}

	/// An app that maps a file for writing changes the identifier even if it writes nothing.
	func testKnownContentsAreAnEditOnlyIfTheirDateIsLater() throws {
		let (id, url) = try cacheFile(named: "File", sizeInBytes: 256)
		let contents = try Data(contentsOf: url)
		let modificationDate = Date(timeIntervalSince1970: 1)
		try cacheMainFile(at: url, ofItemWithID: id, contentHash: url.computeContentHash())
		let entry = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id))

		try contents.write(to: url)
		try setModificationDate(Date().addingTimeInterval(60), of: url)
		XCTAssertNotEqual(entry.generationIdentifier, try url.generationIdentifier())
		XCTAssertNotNil(try entry.unreportedEditDate(ofFileAt: url))

		try setModificationDate(modificationDate, of: url)
		XCTAssertNil(try entry.unreportedEditDate(ofFileAt: url))
		XCTAssertFalse(entry.mayHoldUnreportedEdit)

		let mapping = try WritableMapping(of: url)
		XCTAssertNil(try url.generationIdentifier(), "The mapping has to hide the identifier")
		XCTAssertNil(try entry.unreportedEditDate(ofFileAt: url))
		XCTAssert(entry.mayHoldUnreportedEdit, "The app can still write to the file")
		mapping.unmap()
		XCTAssertFalse(entry.mayHoldUnreportedEdit)

		try url.saveEdit()
		XCTAssertEqual(modificationDate, try entry.unreportedEditDate(ofFileAt: url))
	}

	func testListingBringsTheIdentifierUpToDateOnlyIfTheFileHoldsTheKnownContents() throws {
		let (id, url) = try cacheFile(named: "File", sizeInBytes: 256)
		let contents = try Data(contentsOf: url)
		let modificationDate = Date(timeIntervalSince1970: 1)
		try setModificationDate(modificationDate, of: url)
		try cacheMainFile(at: url, ofItemWithID: id, contentHash: url.computeContentHash())
		let recordedGeneration = try url.generationIdentifier()
		try url.saveEdit()
		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])
		XCTAssertEqual(recordedGeneration, try manager.getLocalCachedFileInfo(for: id)?.generationIdentifier, "The edit would no longer be recognized")

		try contents.write(to: url)
		try setModificationDate(Date().addingTimeInterval(60), of: url)
		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])
		XCTAssertEqual(recordedGeneration, try manager.getLocalCachedFileInfo(for: id)?.generationIdentifier, "The later date shows an edit")

		try setModificationDate(modificationDate, of: url)
		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])
		XCTAssertEqual(try url.generationIdentifier(), try manager.getLocalCachedFileInfo(for: id)?.generationIdentifier)

		// A save that waits for another file's upload and brings back the contents that its own entry describes.
		_ = try setGenerationIdentifier(LocalCachedFileInfo.unknownGeneration, for: id)
		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])
		XCTAssertEqual(modificationDate, try manager.getLocalCachedFileInfo(for: id)?.unreportedEditDate(ofFileAt: url))
		try assertClearCacheKeepsOnly(id, at: url)
	}

	/// The button for Clear Cache is only enabled if the size isn't zero.
	func testCacheSizeCountsAMappedFileOnlyOnceTheAppReleasedIt() throws {
		let (releasedID, releasedURL) = try cacheFile(named: "Released", sizeInBytes: 256)
		let (mappedID, mappedURL) = try cacheFile(named: "Mapped", sizeInBytes: 128)
		for (id, url) in [(releasedID, releasedURL), (mappedID, mappedURL)] {
			try cacheMainFile(at: url, ofItemWithID: id, contentHash: url.computeContentHash())
		}
		try WritableMapping(of: releasedURL).unmap()
		let mapping = try WritableMapping(of: mappedURL)

		XCTAssertEqual(256, try manager.getLocalCacheSizeInBytes())
		try manager.clearCache()

		XCTAssertFalse(FileManager.default.fileExists(atPath: releasedURL.path))
		XCTAssert(FileManager.default.fileExists(atPath: mappedURL.path))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: mappedID))
		XCTAssertEqual(0, try manager.getLocalCacheSizeInBytes())
		mapping.unmap()
		XCTAssertEqual(128, try manager.getLocalCacheSizeInBytes())
	}

	func testUntrackedFileHoldsAnEditIfItIsLaterThanTheCachedFile() throws {
		let (id, _) = try cacheFile(named: "New", sizeInBytes: 256)
		let oldURL = tmpDirURL.appendingPathComponent("Old")
		try assertUntrackedFile(at: oldURL, ofItemWithID: id, holdsEdit: false, "There is no file")
		try Data("Old".utf8).write(to: oldURL)

		try setModificationDate(Date().addingTimeInterval(-60), of: oldURL)
		try assertUntrackedFile(at: oldURL, ofItemWithID: id, holdsEdit: false)
		try setModificationDate(Date().addingTimeInterval(60), of: oldURL)
		try assertUntrackedFile(at: oldURL, ofItemWithID: id, holdsEdit: true)
	}

	func testUntrackedFileHoldsAnEditIfItsNameOrTheWholeItemWasEvicted() throws {
		let (id, url) = try cacheFile(named: "Erho\u{308}hung", sizeInBytes: 256)
		let otherURL = tmpDirURL.appendingPathComponent("Other")
		let neverCachedID = try cacheItem(named: "Never Cached", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		try manager.evictCachedFile(for: id)
		try assertUntrackedFile(at: url, ofItemWithID: id, holdsEdit: false, "There is no file")
		for url in [url, otherURL] {
			try Data("Saved".utf8).write(to: url)
			try setModificationDate(Date(timeIntervalSince1970: 1), of: url)
			try assertUntrackedFile(at: url, ofItemWithID: id, holdsEdit: true)
			try assertUntrackedFile(at: url, ofItemWithID: neverCachedID, holdsEdit: false)
		}

		try manager.cacheLocalFileInfo(for: id, localURL: tmpDirURL.appendingPathComponent("New"), lastModifiedDate: nil)
		try assertUntrackedFile(at: tmpDirURL.appendingPathComponent("Erh\u{F6}hung"), ofItemWithID: id, holdsEdit: true)
		try assertUntrackedFile(at: otherURL, ofItemWithID: id, holdsEdit: false)
	}

	/// Version 3.3.0 could be ended between the record of a save and the entry of its file.
	func testUntrackedFileHoldsAnEditIfTheItemHasARecordAndNoCachedFile() throws {
		let id = try cacheItem(named: "New", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let url = tmpDirURL.appendingPathComponent("New")
		try Data("Saved".utf8).write(to: url)
		try assertUntrackedFile(at: url, ofItemWithID: id, holdsEdit: false)

		try inMemoryDB.insertUploadTaskRecord(for: XCTUnwrap(metadataManager.getCachedMetadata(for: id)))

		try assertUntrackedFile(at: url, ofItemWithID: id, holdsEdit: true)
	}

	/// An app that was ended while it saved left the file, so its contents can be incomplete.
	func testTemporaryFileOfASaveHoldsNoEdit() throws {
		let (id, _) = try cacheFile(named: "Report.pdf", sizeInBytes: 256)
		let cases = [
			("Report.pdf.sb-b7468d91-8pPXen", false), (".dat.nosync75BF.6zeifl", false),
			("Report.pdf.sb-b7468d91", true), ("Report.pdf.sb-b7468d9-8pPXen", true), ("Report.pdf.sb-b7468d91-8pPXen.pdf", true), (".sb-b7468d91-8pPXen", true),
			("Report.sb-budget22-review", true), (".dat.nosync75BF", true), ("Report.dat.nosync75BF.6zeifl", true), (".dat.nosync75BF.6zeifl.pdf", true)
		]
		for (name, holdsEdit) in cases {
			let url = tmpDirURL.appendingPathComponent(name)
			try Data("Saved".utf8).write(to: url)
			try setModificationDate(Date().addingTimeInterval(60), of: url)
			try assertUntrackedFile(at: url, ofItemWithID: id, holdsEdit: holdsEdit, name)
		}
	}

	func testTemporaryFileOfASaveNeverBecomesAnEdit() throws {
		let uploadTaskManager = UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: metadataManager)
		let states: [(String, (Int64) throws -> Void)] = [
			("cached", { _ = try self.cacheItemFile("Latest", named: "Report.pdf", ofItemWithID: $0) }),
			("evicted", { _ = try self.cacheItemFile("Latest", named: "Report.pdf", ofItemWithID: $0); try self.manager.evictCachedFile(for: $0) }),
			("with only a record", { try self.inMemoryDB.insertUploadTaskRecord(for: XCTUnwrap(self.metadataManager.getCachedMetadata(for: $0))) })
		]
		for (description, seed) in states {
			let id = try cacheItem(named: "Report \(description).pdf", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			try seed(id)
			// Another save can break off at the same name after a clean-up.
			for _ in 1 ... 2 {
				let url = try writeItemFile("Half", named: "Report.pdf.sb-0123abcd-ABCDEF", ofItemWithID: id, modificationDate: Date().addingTimeInterval(60))
				try manager.trackFilesOnDisk()
				XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: id, at: url), description)

				try url.saveEdit("Half written")

				XCTAssertEqual([], try uploadTaskManager.getIDsOfItemsWithUnreportedEdits(), description)
				XCTAssertNil(try uploadTaskManager.restartUpload(forItemWithID: id), description)
				try manager.clearCache()
				XCTAssertEqual([], try fetchNamesOnDisk(ofItemWithID: id), description)
				XCTAssertNil(try inMemoryDB.read { try EvictedVersion.fetchOne($0, key: url.localFileKey(forItemWithID: id)) }, description)
			}
		}
	}

	func testTemporaryFileOfASaveStaysOneWhenTheEntryOfAnotherFileIsBroughtUpToDate() throws {
		let id = try cacheItem(named: "Report.pdf", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let mainURL = try cacheItemFile("Latest", named: "Report.pdf", ofItemWithID: id)
		let url = try writeItemFile("Half", named: "Report.pdf.sb-0123abcd-ABCDEF", ofItemWithID: id)
		try manager.trackFilesOnDisk()
		_ = try setGenerationIdentifier(nil, for: id)

		try manager.trackFilesOnDisk()

		XCTAssertEqual(try mainURL.generationIdentifier(), try manager.getLocalCachedFileInfo(for: id)?.generationIdentifier)
		try url.saveEdit("Half written")
		XCTAssertEqual(false, try manager.getLocalCachedFileInfo(for: id, at: url)?.mayHoldUnreportedEdit)
	}

	func testDocumentNamedLikeATemporaryFileOfASaveKeepsItsEdit() throws {
		let name = "Report.pdf.sb-0123abcd-ABCDEF"
		// A server can leave out the date, and the hash of a file can be unknown.
		let edits: [(String, (Int64, URL) throws -> Void)] = [
			("downloaded with a date", { try self.cacheMainFile(at: $1, ofItemWithID: $0); try $1.saveEdit() }),
			("downloaded with a hash", { id, url in
				try self.cacheMainFile(at: url, ofItemWithID: id, contentHash: "HASH")
				try self.inMemoryDB.write { db in
					_ = try LocalCachedFileInfo.filter(key: id).updateAll(db, LocalCachedFileInfo.Columns.lastModifiedDate.set(to: nil))
				}
				try url.saveEdit()
			}),
			("evicted", { id, _ in
				try self.manager.evictCachedFile(for: id)
				_ = try self.writeItemFile("Edit", named: name, ofItemWithID: id)
			}),
			("downloaded without a date by an earlier version", { id, url in
				try self.inMemoryDB.write { db in
					try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: id, localLastModifiedDate: Date(), localURL: url).save(db)
				}
				try self.manager.trackFilesOnDisk()
				try url.saveEdit()
			})
		]
		for (description, edit) in edits {
			let id = try cacheItem(named: description, type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			let url = try cacheItemFile("Latest", named: name, ofItemWithID: id)
			try edit(id, url)

			assertThrowsUnsyncedEdits(try manager.evictCachedFile(for: id))
			try manager.clearCache()

			XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), description)
			XCTAssertNotNil(try UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: metadataManager).restartUpload(forItemWithID: id), description)
		}
	}

	func testOtherLocalFileIsStoredUnderItsComposedNameWithAllColumns() throws {
		let (id, _) = try cacheFile(named: "New", sizeInBytes: 256)
		let composedURL = tmpDirURL.appendingPathComponent("Erh\u{F6}hung")
		let decomposedURL = tmpDirURL.appendingPathComponent("Erho\u{308}hung")
		let date = Date(timeIntervalSince1970: 1)
		let cachedFile = LocalCachedFileInfo(lastModifiedDate: date, correspondingItem: id, localLastModifiedDate: date, localURL: decomposedURL, contentHash: "HASH", downloadedContentHash: "DOWNLOADED", replacedAnotherVersion: true, protectSavesBefore: date, generationIdentifier: Data([1]))
		try inMemoryDB.write { try OtherLocalFile(cachedFile: cachedFile, copiedGeneration: Data([2])).save($0) }

		let otherLocalFile = try XCTUnwrap(inMemoryDB.read { try OtherLocalFile.fetchOne($0, key: composedURL.localFileKey(forItemWithID: id)) })
		XCTAssertEqual(date, otherLocalFile.cachedFile.lastModifiedDate)
		XCTAssertEqual(id, otherLocalFile.cachedFile.correspondingItem)
		XCTAssertEqual(date, otherLocalFile.cachedFile.localLastModifiedDate)
		XCTAssertEqual(decomposedURL, otherLocalFile.cachedFile.localURL)
		XCTAssertEqual("HASH", otherLocalFile.cachedFile.contentHash)
		XCTAssertEqual("DOWNLOADED", otherLocalFile.cachedFile.downloadedContentHash)
		XCTAssert(otherLocalFile.cachedFile.replacedAnotherVersion)
		XCTAssertEqual(date, otherLocalFile.cachedFile.protectSavesBefore)
		XCTAssertEqual(Data([1]), otherLocalFile.cachedFile.generationIdentifier)
		XCTAssertEqual(Data([2]), otherLocalFile.copiedGeneration)
	}

	func testProtectionIsStoredForMainAndOtherFiles() throws {
		let (id, url) = try cacheMainFile("Latest")
		let otherURL = tmpDirURL.appendingPathComponent("Old")
		let saveDeadline = Date(timeIntervalSince1970: 1)
		let cases: [(ReplacedVersionProtection, replacedAnotherVersion: Bool)] = [
			(.full, true),
			(.weak(saveDeadline: saveDeadline), true),
			(.ended(saveDeadline: saveDeadline), false),
			(.none, false)
		]
		for (protection, replacedAnotherVersion) in cases {
			try inMemoryDB.write { db in
				var cachedFile = try XCTUnwrap(LocalCachedFileInfo.fetchOne(db, key: id))
				cachedFile.protection = protection
				try cachedFile.update(db)
				cachedFile.localURL = otherURL
				try OtherLocalFile(cachedFile: cachedFile).save(db)
			}

			for url in [url, otherURL] {
				let cachedFile = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id, at: url))
				XCTAssertEqual(url, cachedFile.localURL)
				XCTAssertEqual(protection, cachedFile.protection)
				XCTAssertEqual(replacedAnotherVersion, cachedFile.replacedAnotherVersion, "\(protection)")
			}
		}
	}

	private struct JudgmentTestCase {
		let protection: ReplacedVersionProtection
		var savedAt = Date()
		let expectedProtection: ReplacedVersionProtection
	}

	func testReportedSaveIsJudgedByTheTimeOfTheSave() throws {
		let saveDeadline = Date(timeIntervalSince1970: 100)
		let (earlier, later) = (saveDeadline.addingTimeInterval(-1), saveDeadline.addingTimeInterval(1))
		let cases = [
			JudgmentTestCase(protection: .full, savedAt: later, expectedProtection: .full),
			JudgmentTestCase(protection: .weak(saveDeadline: saveDeadline), savedAt: earlier, expectedProtection: .full),
			JudgmentTestCase(protection: .weak(saveDeadline: saveDeadline), savedAt: later, expectedProtection: .none),
			JudgmentTestCase(protection: .ended(saveDeadline: saveDeadline), savedAt: earlier, expectedProtection: .full),
			JudgmentTestCase(protection: .ended(saveDeadline: saveDeadline), savedAt: later, expectedProtection: .none),
			JudgmentTestCase(protection: .none, savedAt: earlier, expectedProtection: .none)
		]
		let (id, mainURL) = try cacheMainFile("Latest")
		let otherURL = tmpDirURL.appendingPathComponent("Old")
		try Data("Older".utf8).write(to: otherURL)
		try cacheOtherFile(at: otherURL, ofItemWithID: id)
		for testCase in cases {
			for (url, unsavedURL) in [(mainURL, otherURL), (otherURL, mainURL)] {
				let message = "\(testCase), \(url.lastPathComponent)"
				for url in [url, unsavedURL] {
					try inMemoryDB.setProtection(testCase.protection, ofFileAt: url, ofItemWithID: id)
				}

				try manager.recordReportedSave(of: id, at: url, savedAt: testCase.savedAt)

				XCTAssertEqual(testCase.expectedProtection, try manager.getLocalCachedFileInfo(for: id, at: url)?.protection, message)
				XCTAssertEqual(testCase.protection, try manager.getLocalCachedFileInfo(for: id, at: unsavedURL)?.protection, message)
			}
		}
	}

	/// The database keeps only the milliseconds of a deadline.
	func testSaveRightBeforeTheDeadlineIsProtected() throws {
		let (id, url) = try cacheMainFile("Latest")
		let saveDeadline = Date(timeIntervalSince1970: 100.0004)
		try inMemoryDB.setProtection(.ended(saveDeadline: saveDeadline), ofFileAt: url, ofItemWithID: id)

		try manager.recordReportedSave(of: id, at: url, savedAt: saveDeadline.addingTimeInterval(-0.0001))

		XCTAssertEqual(.full, try manager.getLocalCachedFileInfo(for: id, at: url)?.protection)
	}

	func testUnreportedEditsAreJudgedByTheTimesOfTheirFiles() throws {
		let expiredDeadline = Date(timeIntervalSince1970: 1)
		let pendingDeadline = Date.distantFuture
		let cases = [
			JudgmentTestCase(protection: .weak(saveDeadline: pendingDeadline), expectedProtection: .full),
			JudgmentTestCase(protection: .weak(saveDeadline: expiredDeadline), expectedProtection: .none),
			JudgmentTestCase(protection: .ended(saveDeadline: pendingDeadline), expectedProtection: .full),
			JudgmentTestCase(protection: .ended(saveDeadline: expiredDeadline), expectedProtection: .none)
		]
		for (index, testCase) in cases.enumerated() {
			let (editedID, editedURL) = try cacheFile(named: "Edited \(index)", sizeInBytes: 16)
			let (uneditedID, uneditedURL) = try cacheFile(named: "Unedited \(index)", sizeInBytes: 16)
			for (id, url) in [(editedID, editedURL), (uneditedID, uneditedURL)] {
				try inMemoryDB.setProtection(testCase.protection, ofFileAt: url, ofItemWithID: id)
			}
			try editedURL.saveEdit()

			try judgeUnreportedEdits(ofItemsWithIDs: [editedID, uneditedID])

			XCTAssertEqual(testCase.expectedProtection, try manager.getLocalCachedFileInfo(for: editedID)?.protection, "\(testCase)")
			XCTAssertEqual(testCase.protection, try manager.getLocalCachedFileInfo(for: uneditedID)?.protection, "A save that is still to come has to be judged by its own time")
		}
	}

	/// Until the app unmaps the file, its status change date stays the same.
	func testUnreportedEditThroughAMappingIsProtectedWhateverTheDeadline() throws {
		let (id, url) = try cacheMainFile("Latest")
		try inMemoryDB.setProtection(.ended(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: id)
		let mapping = try WritableMapping(of: url)
		defer { mapping.unmap() }
		mapping.write("Edit")

		try judgeUnreportedEdits(ofItemsWithIDs: [id])

		XCTAssertEqual(.full, try manager.getLocalCachedFileInfo(for: id)?.protection)
	}

	private func judgeUnreportedEdits(ofItemsWithIDs ids: [Int64]) throws {
		try inMemoryDB.write { try CachedFileDBManager.judgeUnreportedEdits(ofItemsWithIDs: ids, in: $0) }
	}

	private func setGenerationIdentifier(_ generationIdentifier: Data?, for id: Int64) throws -> LocalCachedFileInfo {
		return try inMemoryDB.write { db in
			var entry = try XCTUnwrap(LocalCachedFileInfo.fetchOne(db, key: id))
			entry.generationIdentifier = generationIdentifier
			try entry.update(db)
			return try XCTUnwrap(LocalCachedFileInfo.fetchOne(db, key: id))
		}
	}

	private func assertUntrackedFile(at url: URL, ofItemWithID id: Int64, holdsEdit: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
		XCTAssertEqual(holdsEdit, try inMemoryDB.read { try CachedFileDBManager.untrackedFileHoldsEdit(at: url, ofItemWithID: id, in: $0) }, message, file: file, line: line)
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

	/// Makes the file look changed after it was cached if only the dates can tell.
	private func setCachingDateBackByAnHour(for id: Int64) throws {
		try inMemoryDB.write { db in
			_ = try LocalCachedFileInfo.filter(key: id).updateAll(db, LocalCachedFileInfo.Columns.localLastModifiedDate.set(to: Date().addingTimeInterval(-3600)))
		}
	}

	// MARK: Files under Several Names

	func testPreparedFileIsAnUneditedCloneOfTheMainFile() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")

		let preparation = try manager.prepareFile(for: id, at: url)

		XCTAssert(preparation.wasCloned)
		XCTAssertNil(preparation.registeredUpload)
		XCTAssertEqual("Latest", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual("Latest", try String(contentsOf: mainURL, encoding: .utf8))
		XCTAssertEqual(mainURL, try manager.getLocalCachedFileInfo(for: id)?.localURL)
		let cachedFile = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id, at: url))
		XCTAssertEqual(cloudDate, cachedFile.lastModifiedDate)
		XCTAssertEqual("HASH", cachedFile.contentHash)
		XCTAssertFalse(cachedFile.replacedAnotherVersion)
		XCTAssertFalse(try cachedFile.mayHoldUnreportedEdit(at: url))
		XCTAssertNotEqual(try mainURL.generationIdentifier(), try url.generationIdentifier(), "An open would take the clone for the main file")
	}

	func testCloneOfAFileWithoutAHashGetsTheHashOfItsContents() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		try cacheMainFile(at: mainURL, ofItemWithID: id)
		let url = tmpDirURL.appendingPathComponent("Old")

		XCTAssert(try manager.prepareFile(for: id, at: url).wasCloned)

		let clone = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id, at: url))
		XCTAssertEqual(cloudDate, clone.lastModifiedDate)
		XCTAssertNil(clone.contentHash)
		XCTAssertEqual(try mainURL.computeContentHash(), clone.downloadedContentHash)
	}

	/// An edit whose only trace is a date in the future isn't registered. The entry of its file still describes the version before it.
	func testCloneOfAnUnregisteredEditNamesNoCloudVersion() throws {
		let (id, mainURL) = try cacheMainFile("Edit")
		_ = try setGenerationIdentifier(nil, for: id)
		try setModificationDate(Date().addingTimeInterval(3600), of: mainURL)
		let url = tmpDirURL.appendingPathComponent("Old")

		let preparation = try manager.prepareFile(for: id, at: url)

		XCTAssert(preparation.wasCloned)
		XCTAssertNil(preparation.registeredUpload)
		let clone = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id, at: url))
		XCTAssertNil(clone.lastModifiedDate)
		XCTAssertNil(clone.contentHash)
		XCTAssertEqual(try mainURL.computeContentHash(), clone.downloadedContentHash)
	}

	func testFileIsClonedAgainOnlyIfItIsGoneOrTheMainFileChanged() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		XCTAssert(try manager.prepareFile(for: id, at: url).wasCloned)
		let generationIdentifier = try url.generationIdentifier()

		XCTAssertFalse(try manager.prepareFile(for: id, at: url).wasCloned)
		XCTAssertFalse(try manager.prepareFile(for: id, at: mainURL).wasCloned)
		XCTAssertEqual(generationIdentifier, try url.generationIdentifier())

		try FileManager.default.removeItem(at: url)
		XCTAssert(try manager.prepareFile(for: id, at: url).wasCloned)

		try Data("Newer".utf8).write(to: mainURL)
		try cacheMainFile(at: mainURL, ofItemWithID: id, contentHash: "HASH")
		XCTAssert(try manager.prepareFile(for: id, at: url).wasCloned)
		XCTAssertEqual("Newer", try String(contentsOf: url, encoding: .utf8))

		try FileManager.default.removeItem(at: mainURL)
		XCTAssertFalse(try manager.prepareFile(for: id, at: url).wasCloned)
	}

	func testPreparationKeepsAnEditOfAClone() throws {
		let (id, _) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		_ = try manager.prepareFile(for: id, at: url)
		try url.saveEdit()

		let preparation = try manager.prepareFile(for: id, at: url)

		XCTAssertFalse(preparation.wasCloned)
		XCTAssertNil(preparation.registeredUpload, "The edit's own report registers it")
		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	/// An entry of an earlier version has no identifier, and nothing uploads such an edit before the clone would replace it.
	func testPreparationKeepsAFileWithADateInTheFuture() throws {
		let (id, _) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		try cacheOtherFile("Edit", at: url, ofItemWithID: id)
		try inMemoryDB.write { try $0.execute(sql: "UPDATE otherLocalFiles SET generationIdentifier = NULL") }
		try setModificationDate(Date().addingTimeInterval(3600), of: url)

		XCTAssertFalse(try manager.prepareFile(for: id, at: url).wasCloned)

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	func testPreparationKeepsAnEditWithoutARow() throws {
		let (id, _) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		try Data("Edit".utf8).write(to: url)
		try setModificationDate(Date().addingTimeInterval(60), of: url)

		XCTAssertFalse(try manager.prepareFile(for: id, at: url).wasCloned)

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual(LocalCachedFileInfo.unknownGeneration, try manager.getLocalCachedFileInfo(for: id, at: url)?.generationIdentifier)
	}

	/// Without the full version, every provided file is immutable.
	func testPreparationReplacesAnImmutableFileByACloneOfAnImmutableOne() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent(UUID().uuidString)
		try cacheOtherFile("Older", at: url, ofItemWithID: id)
		for url in [mainURL, url] {
			try setImmutable(true, of: url)
		}
		defer {
			try? setImmutable(false, of: mainURL)
		}

		XCTAssert(try manager.prepareFile(for: id, at: url).wasCloned)

		XCTAssertEqual("Latest", try String(contentsOf: url, encoding: .utf8))
		XCTAssertFalse(try manager.prepareFile(for: id, at: url).wasCloned)
		try assertNoScratchFolderHolds(url.lastPathComponent)
	}

	func testFailedPublicationRollsTheRowsBack() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let folderURL = tmpDirURL.appendingPathComponent("Folder")
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
		let url = folderURL.appendingPathComponent(UUID().uuidString)
		try cacheOtherFile("Older", at: url, ofItemWithID: id)
		try setImmutable(true, of: url)
		try inMemoryDB.write { try EvictedVersion(correspondingItem: id, name: url.nfcFileName, lastModifiedDate: nil).insert($0) }
		// An edit under a third name, which would be registered.
		let editedURL = tmpDirURL.appendingPathComponent("Edited")
		try cacheOtherFile("Older", at: editedURL, ofItemWithID: id)
		try editedURL.saveEdit()
		try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folderURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folderURL.path)
			try? setImmutable(false, of: url)
		}

		XCTAssertThrowsError(try manager.prepareFile(for: id, at: url))

		XCTAssertEqual("Older", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual(true, try FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool)
		XCTAssertEqual("OLDER", try manager.getLocalCachedFileInfo(for: id, at: url)?.contentHash)
		XCTAssertEqual(mainURL, try manager.getLocalCachedFileInfo(for: id)?.localURL)
		XCTAssertEqual(0, try inMemoryDB.read { try UploadTaskRecord.fetchCount($0) })
		XCTAssertEqual(1, try inMemoryDB.read { try EvictedVersion.fetchCount($0) })
		try assertNoScratchFolderHolds(url.lastPathComponent)
	}

	private struct DisplacementTestCase {
		let description: String
		var mainDate: Date? = Date(timeIntervalSince1970: 10)
		var mainHash: String?
		var mainProtection = ReplacedVersionProtection.none
		let displace: (Int64, URL) throws -> Void
		let replacedAnotherVersion: Bool
		/// Only for a clone that replaced no other version.
		var expectedProtection = ReplacedVersionProtection.none
		var isHashKept = true
	}

	/// An app can still hold the version that the clone takes the place of.
	func testCloneTellsWhetherItReplacedAnotherVersion() throws {
		func evict(_ date: Date?) -> (Int64, URL) throws -> Void {
			return { id, _ in try self.inMemoryDB.write { try EvictedVersion(correspondingItem: id, name: "Old", lastModifiedDate: date).insert($0) } }
		}
		func displaceSameVersion(protectedBy protection: ReplacedVersionProtection) -> (Int64, URL) throws -> Void {
			return { id, url in
				try self.cacheOtherFile("Older", at: url, ofItemWithID: id)
				try self.inMemoryDB.setProtection(protection, ofFileAt: url, ofItemWithID: id)
			}
		}
		let mainDeadline = Date(timeIntervalSince1970: 100)
		let cases = [
			DisplacementTestCase(description: "nothing", mainHash: "HASH", displace: { _, _ in }, replacedAnotherVersion: false),
			DisplacementTestCase(description: "mark of the main file", mainHash: "HASH", mainProtection: .full, displace: { _, _ in }, replacedAnotherVersion: false, expectedProtection: .full),
			DisplacementTestCase(description: "deadline of the protected main file", mainHash: "HASH", mainProtection: .weak(saveDeadline: mainDeadline), displace: { _, _ in }, replacedAnotherVersion: false, expectedProtection: .full),
			DisplacementTestCase(description: "deadline of the main file after an access by path", mainHash: "HASH", mainProtection: .ended(saveDeadline: mainDeadline), displace: { _, _ in }, replacedAnotherVersion: false),
			DisplacementTestCase(description: "older file", mainHash: "HASH", displace: { try self.cacheOtherFile("Older", at: $1, ofItemWithID: $0) }, replacedAnotherVersion: true),
			DisplacementTestCase(description: "older file that is gone", mainHash: "HASH", displace: { try self.cacheOtherFile("Older", at: $1, ofItemWithID: $0); try FileManager.default.removeItem(at: $1) }, replacedAnotherVersion: true),
			DisplacementTestCase(description: "file of the same date", displace: { try self.cacheOtherFile("Older", at: $1, ofItemWithID: $0, lastModifiedDate: self.cloudDate, contentHash: nil) }, replacedAnotherVersion: false),
			DisplacementTestCase(description: "file without a date", mainDate: nil, displace: { try self.cacheOtherFile("Older", at: $1, ofItemWithID: $0, contentHash: nil) }, replacedAnotherVersion: true),
			DisplacementTestCase(description: "file without a row", mainHash: "HASH", displace: { try Data("Older".utf8).write(to: $1); try self.setModificationDate(Date(timeIntervalSince1970: 1), of: $1) }, replacedAnotherVersion: true),
			DisplacementTestCase(description: "evicted version", mainHash: "HASH", displace: evict(Date(timeIntervalSince1970: 5)), replacedAnotherVersion: true),
			DisplacementTestCase(description: "evicted version of the same date", mainHash: "HASH", displace: evict(cloudDate), replacedAnotherVersion: false, isHashKept: false),
			DisplacementTestCase(description: "evicted version of the same date, protected main file", mainHash: "HASH", mainProtection: .weak(saveDeadline: mainDeadline), displace: evict(cloudDate), replacedAnotherVersion: false, expectedProtection: .full, isHashKept: false),
			DisplacementTestCase(description: "evicted version without a date", mainDate: nil, mainHash: "HASH", displace: evict(nil), replacedAnotherVersion: true)
		] + protections.map { protection in
			DisplacementTestCase(description: "file of the same version, \(protection)", mainHash: "OLDER", mainProtection: .weak(saveDeadline: mainDeadline), displace: displaceSameVersion(protectedBy: protection), replacedAnotherVersion: false, expectedProtection: protection)
		}
		for testCase in cases {
			let (id, mainURL) = try cacheMainFile("Latest")
			let url = tmpDirURL.appendingPathComponent("Old")
			try inMemoryDB.write { db in
				var mainFile = try XCTUnwrap(LocalCachedFileInfo.fetchOne(db, key: id))
				mainFile.lastModifiedDate = testCase.mainDate
				mainFile.contentHash = testCase.mainHash
				mainFile.protection = testCase.mainProtection
				try mainFile.update(db)
			}
			try testCase.displace(id, url)

			let preparation = try manager.prepareFile(for: id, at: url)

			XCTAssert(preparation.wasCloned, testCase.description)
			XCTAssertEqual(testCase.replacedAnotherVersion, preparation.replacedAnotherVersion, testCase.description)
			let cachedFile = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id, at: url), testCase.description)
			XCTAssertEqual(testCase.replacedAnotherVersion ? .full : testCase.expectedProtection, cachedFile.protection, testCase.description)
			XCTAssertEqual(testCase.isHashKept ? testCase.mainHash : nil, cachedFile.contentHash, testCase.description)
			XCTAssertEqual(0, try inMemoryDB.read { try EvictedVersion.fetchCount($0) }, testCase.description)
			try removeEverything()
			for url in [mainURL, url] {
				try FileManager.default.removeItem(at: url)
			}
		}
	}

	/// A hard link stands in for the other spelling on a volume that ignores case, because the test process doesn't find a file under another spelling even there.
	func testMainFileUnderAnotherSpellingKeepsItsFile() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Other Spelling")
		try FileManager.default.linkItem(at: mainURL, to: url)
		let generationIdentifier = try mainURL.generationIdentifier()
		try inMemoryDB.write { try CachedFileDBManager.trackWaitingEdit(at: url, ofItemWithID: id, $0) }
		try inMemoryDB.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: mainURL, ofItemWithID: id)

		try manager.recordStartOfAccess(toFileOf: id, at: url)
		let preparation = try manager.prepareFile(for: id, at: url)

		XCTAssertFalse(preparation.wasCloned)
		XCTAssertEqual(url, try manager.getLocalCachedFileInfo(for: id)?.localURL)
		XCTAssertEqual(.full, try manager.getLocalCachedFileInfo(for: id)?.protection, "The extension can end during the access")
		XCTAssertEqual(0, try inMemoryDB.read { try OtherLocalFile.fetchCount($0) }, "Described the file twice")
		XCTAssertEqual(generationIdentifier, try url.generationIdentifier(), "Replaced the file by a clone of itself")
	}

	func testPreparationRegistersAndClonesAnEditUnderAnotherName() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let otherURL = tmpDirURL.appendingPathComponent("Old")
		_ = try manager.prepareFile(for: id, at: otherURL)
		try otherURL.saveEdit()

		let preparation = try manager.prepareFile(for: id, at: mainURL)

		let registeredUpload = try XCTUnwrap(preparation.registeredUpload)
		XCTAssertEqual(cloudDate, registeredUpload.baseCloudDate)
		XCTAssertEqual(otherURL, try manager.getLocalCachedFileInfo(for: id)?.localURL)
		XCTAssert(preparation.wasCloned)
		XCTAssertEqual("Edit", try String(contentsOf: mainURL, encoding: .utf8))
	}

	func testPreparationRegistersNoEditOfTheOpenedFileItself() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		_ = try manager.prepareFile(for: id, at: url)
		try mainURL.saveEdit("Saved first")
		Thread.sleep(forTimeInterval: 0.01)
		try url.saveEdit("Saved second")

		let preparation = try manager.prepareFile(for: id, at: url)

		XCTAssertNotNil(preparation.registeredUpload)
		XCTAssertEqual(mainURL, try manager.getLocalCachedFileInfo(for: id)?.localURL)
		XCTAssertFalse(preparation.wasCloned)
		XCTAssertEqual("Saved second", try String(contentsOf: url, encoding: .utf8))
	}

	func testPreparationRegistersNoEditThatIsLaterThanThatOfTheOpenedFile() throws {
		try assertPreparationKeepsTheOrderOfTheEdits(isTracked: true)
	}

	func testPreparationRegistersNoEditThatIsLaterThanThatOfAnOpenedFileWithoutAnEntry() throws {
		try assertPreparationKeepsTheOrderOfTheEdits(isTracked: false)
	}

	/// If the later edit were uploaded first, the opened file's edit would then replace it in the cloud.
	private func assertPreparationKeepsTheOrderOfTheEdits(isTracked: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		if isTracked {
			_ = try manager.prepareFile(for: id, at: url)
		}
		Thread.sleep(forTimeInterval: 0.01)
		try Data("Saved first".utf8).write(to: url)
		Thread.sleep(forTimeInterval: 0.01)
		try mainURL.saveEdit("Saved second")

		let preparation = try manager.prepareFile(for: id, at: url)

		XCTAssertNil(preparation.registeredUpload, file: file, line: line)
		XCTAssertFalse(preparation.wasCloned, file: file, line: line)
		XCTAssertEqual("Saved first", try String(contentsOf: url, encoding: .utf8), file: file, line: line)
		_ = try manager.prepareFile(for: id, at: tmpDirURL.appendingPathComponent("Third"))
		XCTAssertEqual(url, try manager.getLocalCachedFileInfo(for: id)?.localURL, file: file, line: line)
	}

	func testPreparationKeepsAnOpenedFileWithoutAnEntryThatWasSavedAfterTheRegisteredEdit() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		Thread.sleep(forTimeInterval: 0.01)
		try mainURL.saveEdit("Saved first")
		Thread.sleep(forTimeInterval: 0.01)
		try Data("Saved second".utf8).write(to: url)

		let preparation = try manager.prepareFile(for: id, at: url)

		XCTAssertNotNil(preparation.registeredUpload)
		XCTAssertFalse(preparation.wasCloned)
		XCTAssertEqual("Saved second", try String(contentsOf: url, encoding: .utf8))
	}

	/// The entry of the next edit is later than the opened file. Without an entry of its own, the opened file would then look like an older version.
	func testEditInAnOpenedFileWithoutAnEntryOutlastsTheNextEditIfTheMainFileIsGone() throws {
		let (id, mainURL) = try cacheMainFile("Latest")
		let url = tmpDirURL.appendingPathComponent("Old")
		let otherURL = tmpDirURL.appendingPathComponent("Other")
		_ = try manager.prepareFile(for: id, at: otherURL)
		try FileManager.default.removeItem(at: mainURL)
		Thread.sleep(forTimeInterval: 0.01)
		try Data("Saved first".utf8).write(to: url)
		Thread.sleep(forTimeInterval: 0.01)
		try otherURL.saveEdit("Saved second")

		_ = try manager.prepareFile(for: id, at: url)
		_ = try UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: metadataManager).registerUpload(forItemWithID: id, localURL: otherURL, lastModifiedDate: nil)
		_ = try manager.prepareFile(for: id, at: url)

		XCTAssertEqual("Saved first", try String(contentsOf: url, encoding: .utf8))
		XCTAssertEqual(url, try manager.getLocalCachedFileInfo(for: id)?.localURL, "The earlier edit goes first")
	}

	/// Reading a big file would delay the open.
	func testPreparationOfTheMainFileDoesNotReadItsContents() throws {
		let (id, urls) = try cacheFilesThatAnAppOnlyMapped()
		let mainURL = urls[0]
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: mainURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mainURL.path)
		}

		let logger = try CapturingLogger.capture {
			XCTAssertFalse(try manager.prepareFile(for: id, at: mainURL).wasCloned)
		}

		XCTAssertEqual([], logger.messages.filter { $0.contains("unreported edit of item \(id)") }, "Tried to read the file")
	}

	func testAccessCountsForTheOpenedFileOnly() throws {
		let (id, urls) = try cacheFilesThatAnAppOnlyMapped()
		for isMapped in [false, true] {
			let mappings = try isMapped ? urls.map { try WritableMapping(of: $0) } : []
			defer { mappings.forEach { $0.unmap() } }
			for protection in protections {
				for kind in [FileAccessKind.byIdentifier, .byPath] {
					for (url, unopenedURL) in [(urls[0], urls[1]), (urls[1], urls[0])] {
						let message = "\(protection), \(kind), \(url.lastPathComponent), mapped: \(isMapped)"
						for url in urls {
							try inMemoryDB.setProtection(protection, ofFileAt: url, ofItemWithID: id)
						}

						try manager.recordAccess(kind, toFileOf: id, at: url, hasReplacedAnotherVersion: false, saveDelayLimit: saveDelayLimit)

						try assertProtection(protection.after(kind, saveDeadline: Date().addingTimeInterval(saveDelayLimit)), ofFileAt: url, ofItemWithID: id, message)
						try assertProtection(protection, ofFileAt: unopenedURL, ofItemWithID: id, message)
					}
				}
			}
		}
	}

	/// The app behind such an access by identifier can still hold the replaced version.
	func testAccessThatReplacedAnotherVersionCountsOnlyByPathOrAfterAnotherOne() throws {
		let (id, url) = try cacheMainFile("Latest")
		for protection in protections {
			for kind in [FileAccessKind.byIdentifier, .byPath] {
				try inMemoryDB.setProtection(protection, ofFileAt: url, ofItemWithID: id)

				try manager.recordAccess(kind, toFileOf: id, at: url, hasReplacedAnotherVersion: true, saveDelayLimit: saveDelayLimit)

				let isLeftOut = protection == .full && kind == .byIdentifier
				try assertProtection(isLeftOut ? .full : protection.after(kind, saveDeadline: Date().addingTimeInterval(saveDelayLimit)), ofFileAt: url, ofItemWithID: id, "\(protection), \(kind)")
			}
		}
	}

	/// The edit was saved before this access, so it has to be judged by the earlier ones.
	func testAccessToAnEditedOrMissingFileDoesNotCount() throws {
		for isMissing in [false, true] {
			let (id, url) = try cacheMainFile("Latest")
			if isMissing {
				try FileManager.default.removeItem(at: url)
			} else {
				try url.saveEdit()
			}
			for protection in protections {
				for kind in [FileAccessKind.byIdentifier, .byPath] {
					try inMemoryDB.setProtection(protection, ofFileAt: url, ofItemWithID: id)

					try manager.recordAccess(kind, toFileOf: id, at: url, hasReplacedAnotherVersion: false, saveDelayLimit: saveDelayLimit)

					try assertProtection(protection, ofFileAt: url, ofItemWithID: id, "\(protection), \(kind), missing: \(isMissing)")
				}
			}
			try removeEverything()
		}
	}

	func testAccessToAFileThatCannotBeReadCountsOnlyAsAFailedOne() throws {
		let (id, urls) = try cacheFilesThatAnAppOnlyMapped()
		let url = urls[0]
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
		}
		for protection in protections {
			let message = "\(protection)"
			try inMemoryDB.setProtection(protection, ofFileAt: url, ofItemWithID: id)

			if protection == .none {
				XCTAssertNoThrow(try manager.recordAccess(.byPath, toFileOf: id, at: url, hasReplacedAnotherVersion: false, saveDelayLimit: saveDelayLimit), "Reading a big file would delay the open")
			} else {
				XCTAssertThrowsError(try manager.recordAccess(.byPath, toFileOf: id, at: url, hasReplacedAnotherVersion: false, saveDelayLimit: saveDelayLimit), message)
			}
			try assertProtection(protection, ofFileAt: url, ofItemWithID: id, message)

			try manager.recordFailedAccess(toFileOf: id, at: url)
			try assertProtection(protection.assumingUnrecordedAccess(), ofFileAt: url, ofItemWithID: id, message)
		}
	}

	func testSaveRightAfterAnAccessIsProtectedAlthoughTheEarlierDeadlineExpired() throws {
		let accesses: [(String, (Int64, URL) throws -> Void)] = [
			("by path", { try self.manager.recordAccess(.byPath, toFileOf: $0, at: $1, hasReplacedAnotherVersion: false, saveDelayLimit: self.saveDelayLimit) }),
			("failed", { try self.manager.recordFailedAccess(toFileOf: $0, at: $1) })
		]
		for (description, access) in accesses {
			let (id, url) = try cacheMainFile("Latest")
			try inMemoryDB.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: id)

			try access(id, url)
			try url.saveEdit()
			try judgeUnreportedEdits(ofItemsWithIDs: [id])

			XCTAssertEqual(.full, try manager.getLocalCachedFileInfo(for: id)?.protection, description)
			try removeEverything()
		}
	}

	/// Otherwise the wait would use up the time that the app has for its save.
	func testDeadlineOfAnAccessStartsAfterTheWaitForTheDatabase() throws {
		let (id, url) = try cacheMainFile("Latest")
		try inMemoryDB.setProtection(.full, ofFileAt: url, ofItemWithID: id)
		let releaseDate = OSAllocatedUnfairLock(initialState: Date.distantFuture)
		inMemoryDB.asyncWriteWithoutTransaction { _ in
			Thread.sleep(forTimeInterval: 0.1)
			releaseDate.withLock { $0 = Date() }
		}

		try manager.recordAccess(.byIdentifier, toFileOf: id, at: url, hasReplacedAnotherVersion: false, saveDelayLimit: saveDelayLimit)

		let saveDeadline = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id)?.protectSavesBefore)
		// The database rounds the deadline to a millisecond.
		XCTAssertGreaterThan(saveDeadline, releaseDate.withLock { $0 }.addingTimeInterval(saveDelayLimit - 0.001))
	}

	/// The extension can end during an access, and nothing records it then.
	func testFileIsProtectedFromTheStartOfAnAccess() throws {
		let (id, url) = try cacheMainFile("Latest")
		let otherURL = tmpDirURL.appendingPathComponent("Old")
		try cacheOtherFile("Older", at: otherURL, ofItemWithID: id)
		for protection in protections {
			for url in [url, otherURL] {
				try inMemoryDB.setProtection(protection, ofFileAt: url, ofItemWithID: id)
			}

			try manager.recordStartOfAccess(toFileOf: id, at: url)

			try assertProtection(protection.assumingUnrecordedAccess(), ofFileAt: url, ofItemWithID: id, "\(protection)")
			try assertProtection(protection, ofFileAt: otherURL, ofItemWithID: id, "\(protection), not opened")
		}
	}

	func testEditFromBeforeAnAccessIsJudgedByTheEarlierOnes() throws {
		let (id, url) = try cacheMainFile("Latest")
		try inMemoryDB.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: url, ofItemWithID: id)
		try url.saveEdit()

		try manager.recordStartOfAccess(toFileOf: id, at: url)

		XCTAssertEqual(ReplacedVersionProtection.none, try manager.getLocalCachedFileInfo(for: id)?.protection)
	}

	func testUnrecordedAccessesConcernEveryFileOfTheVault() throws {
		let files = try protections.enumerated().map { index, protection in
			let (id, mainURL) = try cacheFile(named: "New \(index)", sizeInBytes: 16)
			let otherURL = tmpDirURL.appendingPathComponent("Old \(index)")
			try cacheOtherFile("Older", at: otherURL, ofItemWithID: id)
			for url in [mainURL, otherURL] {
				try inMemoryDB.setProtection(protection, ofFileAt: url, ofItemWithID: id)
			}
			return (id, [mainURL, otherURL], protection)
		}

		try inMemoryDB.write { try LocalCachedFileInfo.assumeUnrecordedAccesses(in: $0) }

		for (id, urls, protection) in files {
			for url in urls {
				try assertProtection(protection.assumingUnrecordedAccess(), ofFileAt: url, ofItemWithID: id, "\(protection), \(url.lastPathComponent)")
			}
		}
	}

	/// Tolerates that a stalled test runner sets the deadline up to 300 seconds earlier.
	private func assertProtection(_ expectedProtection: ReplacedVersionProtection, ofFileAt url: URL, ofItemWithID id: Int64, _ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
		let cachedFile = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id, at: url), message, file: file, line: line)
		var expectedFile = cachedFile
		expectedFile.protection = expectedProtection
		XCTAssertEqual(expectedFile.replacedAnotherVersion, cachedFile.replacedAnotherVersion, message, file: file, line: line)
		XCTAssertEqual(expectedFile.protectSavesBefore == nil, cachedFile.protectSavesBefore == nil, message, file: file, line: line)
		if let expectedDeadline = expectedFile.protectSavesBefore, let saveDeadline = cachedFile.protectSavesBefore {
			XCTAssertEqual(expectedDeadline.timeIntervalSince(saveDeadline), 0, accuracy: 300, message, file: file, line: line)
		}
	}

	private func cacheMainFile(_ content: String) throws -> (Int64, URL) {
		let id = try cacheItem(named: "New", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let url = tmpDirURL.appendingPathComponent("New")
		try Data(content.utf8).write(to: url)
		try cacheMainFile(at: url, ofItemWithID: id, contentHash: "HASH")
		return (id, url)
	}

	private func cacheOtherFile(_ content: String, at url: URL, ofItemWithID id: Int64, lastModifiedDate: Date? = nil, contentHash: String? = "OLDER") throws {
		try Data(content.utf8).write(to: url)
		try cacheOtherFile(at: url, ofItemWithID: id, lastModifiedDate: lastModifiedDate, contentHash: contentHash)
	}

	private func assertNoScratchFolderHolds(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
		let scratchURL = AppTemporaryDirectory.url()
		for folder in try FileManager.default.contentsOfDirectory(atPath: scratchURL.path) {
			XCTAssertFalse(FileManager.default.fileExists(atPath: scratchURL.appendingPathComponent(folder).appendingPathComponent(name).path), "Left a decrypted copy behind", file: file, line: line)
		}
	}

	// MARK: Files on Disk

	private struct UntrackedFileTestCase {
		let description: String
		let seed: (Int64) throws -> Void
		let modificationDate: Date
		let holdsEdit: Bool
	}

	func testUntrackedFileGetsAnEntryThatTellsWhetherItHoldsAnEdit() throws {
		let (earlier, later) = (Date().addingTimeInterval(-60), Date().addingTimeInterval(60))
		func evict(_ name: String) -> (Int64) throws -> Void {
			return { id in try self.inMemoryDB.write { try EvictedVersion(correspondingItem: id, name: name, lastModifiedDate: nil).insert($0) } }
		}
		func cacheMain(_ id: Int64) throws {
			_ = try cacheItemFile("Latest", named: "New", ofItemWithID: id)
		}
		let cases = [
			UntrackedFileTestCase(description: "later than the main file", seed: cacheMain, modificationDate: later, holdsEdit: true),
			UntrackedFileTestCase(description: "earlier than the main file", seed: cacheMain, modificationDate: earlier, holdsEdit: false),
			UntrackedFileTestCase(description: "evicted name", seed: { try cacheMain($0); try evict("Old")($0) }, modificationDate: earlier, holdsEdit: true),
			UntrackedFileTestCase(description: "another evicted name", seed: { try cacheMain($0); try evict("Older")($0) }, modificationDate: earlier, holdsEdit: false),
			UntrackedFileTestCase(description: "evicted item", seed: evict("Older"), modificationDate: earlier, holdsEdit: true)
		]
		for testCase in cases {
			let id = try cacheItem(named: testCase.description, type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			try testCase.seed(id)
			let url = try writeItemFile("Old", named: "Old", ofItemWithID: id, modificationDate: testCase.modificationDate)

			try manager.trackFilesOnDisk()

			let entry = try XCTUnwrap(manager.getLocalCachedFileInfo(for: id, at: url), testCase.description)
			XCTAssertEqual(testCase.holdsEdit, try entry.mayHoldUnreportedEdit(at: url), testCase.description)
			XCTAssertEqual(testCase.holdsEdit ? LocalCachedFileInfo.unknownGeneration : try url.generationIdentifier(), entry.generationIdentifier, testCase.description)
			XCTAssertNil(entry.lastModifiedDate, testCase.description)
			XCTAssertEqual("Old", try String(contentsOf: url, encoding: .utf8), testCase.description)
		}
	}

	/// A first download that was interrupted before its commit leaves such a file.
	func testFileOfAnItemWithoutAnyEntryIsFoundOnlyAmongAllItems() throws {
		let id = try cacheItem(named: "File", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let url = try writeItemFile("Downloaded", named: "File", ofItemWithID: id)

		try manager.trackFilesOnDisk()
		XCTAssertNil(try manager.getLocalCachedFileInfo(for: id, at: url))

		try manager.trackFilesOnDiskOfAllItems()
		XCTAssertEqual(false, try manager.getLocalCachedFileInfo(for: id, at: url)?.mayHoldUnreportedEdit(at: url))
	}

	func testOnlyFilesOfTheirOwnGetAnEntry() throws {
		let id = try cacheItem(named: "New", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let mainURL = try cacheItemFile("Latest", named: "Erho\u{308}hung", ofItemWithID: id)
		let folderURL = mainURL.deletingLastPathComponent()
		// Stands in for the other spelling, see `testMainFileUnderAnotherSpellingKeepsItsFile()`.
		try FileManager.default.linkItem(at: mainURL, to: folderURL.appendingPathComponent("Other Spelling"))
		try FileManager.default.createDirectory(at: folderURL.appendingPathComponent("Folder"), withIntermediateDirectories: false)
		try FileManager.default.createSymbolicLink(at: folderURL.appendingPathComponent("Link"), withDestinationURL: mainURL)
		for name in ["New", "Old Name.txt", ".hidden", "Erho\u{308}hung"] {
			try Data("Placeholder".utf8).write(to: NSFileProviderManager.placeholderURL(for: folderURL.appendingPathComponent(name)))
		}

		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])
		XCTAssertEqual([], try fetchOtherNames())

		for name in ["File.icloud", ".File", ".icloud"] {
			_ = try writeItemFile("Old", named: name, ofItemWithID: id)
		}
		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])
		XCTAssertEqual([".File", ".icloud", "File.icloud"], try fetchOtherNames())
	}

	/// Its item never reached the cloud, so the file must not count as an older version, which a clean-up may remove.
	func testFileOfAnInterruptedImportGetsNoEntry() throws {
		let itemMetadata = ItemMetadata(name: "Import", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManager.cacheMetadata(itemMetadata)
		let url = try writeItemFile("Imported", named: "Import", ofItemWithID: XCTUnwrap(itemMetadata.id))

		try manager.trackFilesOnDiskOfAllItems()

		XCTAssertEqual([], try fetchOtherNames())
		XCTAssertEqual("Imported", try String(contentsOf: url, encoding: .utf8))
	}

	func testEntryOfAnEarlierVersionGetsTheIdentifierOfItsUneditedFile() throws {
		let importedMetadata = ItemMetadata(name: "Import", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try metadataManager.cacheMetadata(importedMetadata)
		let ids = try [cacheItem(named: "Unedited", type: .file, parentID: 1), cacheItem(named: "Edited", type: .file, parentID: 1), XCTUnwrap(importedMetadata.id)]
		let mainURLs = try ids.map { try cacheItemFile("Content", named: "Main", ofItemWithID: $0) }
		let otherURL = try writeItemFile("Older", named: "Other", ofItemWithID: ids[0])
		try inMemoryDB.write { try OtherLocalFile(cachedFile: CachedFileDBManager.makeLocalFileInfo(for: ids[0], localURL: otherURL, lastModifiedDate: nil)).insert($0) }
		try inMemoryDB.write { db in
			for table in [LocalCachedFileInfo.databaseTableName, OtherLocalFile.databaseTableName] {
				try db.execute(sql: "UPDATE \(table) SET generationIdentifier = NULL")
			}
		}
		try setModificationDate(Date().addingTimeInterval(60), of: mainURLs[1])

		try manager.trackFilesOnDisk()

		XCTAssertEqual(try mainURLs[0].generationIdentifier(), try manager.getLocalCachedFileInfo(for: ids[0])?.generationIdentifier)
		XCTAssertEqual(try otherURL.generationIdentifier(), try manager.getLocalCachedFileInfo(for: ids[0], at: otherURL)?.generationIdentifier)
		XCTAssertNil(try manager.getLocalCachedFileInfo(for: ids[1])?.generationIdentifier, "The edit would no longer be recognized")
		XCTAssertEqual(try mainURLs[2].generationIdentifier(), try manager.getLocalCachedFileInfo(for: ids[2])?.generationIdentifier)
	}

	func testListingUpdatesTheIdentifiersOfAFileAndItsCloneThatAnAppOnlyMapped() throws {
		let (id, urls) = try cacheFilesThatAnAppOnlyMapped()
		let (mainURL, cloneURL) = (urls[0], urls[1])
		let recordedClone = try fetchOtherFile(at: cloneURL, ofItemWithID: id)

		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])

		XCTAssertEqual(try mainURL.generationIdentifier(), try manager.getLocalCachedFileInfo(for: id)?.generationIdentifier)
		let clone = try fetchOtherFile(at: cloneURL, ofItemWithID: id)
		XCTAssertNotEqual(recordedClone.cachedFile.generationIdentifier, clone.cachedFile.generationIdentifier)
		XCTAssertEqual(try cloneURL.generationIdentifier(), clone.cachedFile.generationIdentifier)
		XCTAssertNotNil(clone.copiedGeneration)
		XCTAssertEqual(recordedClone.copiedGeneration, clone.copiedGeneration)
	}

	/// A save that is registered between the listing's read and its write stores another identifier.
	func testEntryThatChangesDuringTheListingKeepsItsIdentifier() throws {
		let (id, urls) = try cacheFilesThatAnAppOnlyMapped()
		let registeredGeneration = Data([1])
		let database = try XCTUnwrap(inMemoryDB)
		var isPending = true
		database.inDatabase { db in
			db.trace { [weak database] event in
				if isPending, "\(event)".contains(LocalCachedFileInfo.databaseTableName) {
					isPending = false
					// Runs after the read that is under way.
					database?.asyncWrite({ db in
						for table in [LocalCachedFileInfo.databaseTableName, OtherLocalFile.databaseTableName] {
							try db.execute(sql: "UPDATE \(table) SET generationIdentifier = ?", arguments: [registeredGeneration])
						}
					}, completion: { _, _ in })
				}
			}
		}

		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])

		XCTAssertEqual(registeredGeneration, try manager.getLocalCachedFileInfo(for: id)?.generationIdentifier)
		XCTAssertEqual(registeredGeneration, try fetchOtherFile(at: urls[1], ofItemWithID: id).cachedFile.generationIdentifier)
	}

	/// Returns the item's ID and the URLs of its main file and of a clone. Their identifiers changed, but their contents didn't.
	private func cacheFilesThatAnAppOnlyMapped() throws -> (Int64, [URL]) {
		let id = try cacheItem(named: "New", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let mainURL = try writeItemFile("Latest", named: "New", ofItemWithID: id)
		try cacheMainFile(at: mainURL, ofItemWithID: id, contentHash: mainURL.computeContentHash())
		let cloneURL = mainURL.deletingLastPathComponent().appendingPathComponent("Old")
		XCTAssert(try manager.prepareFile(for: id, at: cloneURL).wasCloned)
		let urls = [mainURL, cloneURL]
		for url in urls {
			try WritableMapping(of: url).unmap()
		}
		return (id, urls)
	}

	private func fetchOtherFile(at url: URL, ofItemWithID id: Int64) throws -> OtherLocalFile {
		return try XCTUnwrap(inMemoryDB.read { try OtherLocalFile.fetchOne($0, key: url.localFileKey(forItemWithID: id)) })
	}

	func testOnlyFoldersWithoutAnItemAreRemoved() throws {
		let id = try cacheItem(named: "Deleted", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let hiddenURL = try writeItemFile("Content", named: "Deleted", ofItemWithID: id)
		_ = try DeletionTaskDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests"), storageFolder: StorageFolder(url: tmpDirURL)).createTask(for: XCTUnwrap(metadataManager.getCachedMetadata(for: id)), cloudPath: CloudPath("/Deleted"))
		let outerURL = tmpDirURL.appendingPathComponent("Outer")
		try FileManager.default.createDirectory(at: outerURL, withIntermediateDirectories: false)
		let outerFileURL = outerURL.appendingPathComponent("File")
		try Data("Outer".utf8).write(to: outerFileURL)
		let storageURL = try XCTUnwrap(tmpDirURL)
		for name in ["db.sqlite", "db.sqlite-wal", "db.sqlite-shm", "900"] {
			try Data("Kept".utf8).write(to: storageURL.appendingPathComponent(name))
		}
		for name in ["007", "0", "12a", "-3", "+5", "99999999999999999999", " 8"] {
			let folderURL = storageURL.appendingPathComponent(name, isDirectory: true)
			try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
			try Data("Kept".utf8).write(to: folderURL.appendingPathComponent("File"))
		}
		try FileManager.default.createSymbolicLink(at: storageURL.appendingPathComponent("901"), withDestinationURL: outerURL)
		let keptPaths = try Set(FileManager.default.subpathsOfDirectory(atPath: storageURL.path))
		let immutableURL = try writeItemFile("Left behind", named: "File", ofItemWithID: 902)
		try setImmutable(true, of: immutableURL)
		try setImmutable(true, of: immutableURL.deletingLastPathComponent())
		_ = try writeItemFile("Left behind", named: "File", ofItemWithID: 903)
		try FileManager.default.createSymbolicLink(at: storageURL.appendingPathComponent("903/Link"), withDestinationURL: outerFileURL)
		try setImmutable(true, of: outerFileURL)
		defer {
			for url in [outerFileURL, immutableURL.deletingLastPathComponent(), immutableURL] {
				try? setImmutable(false, of: url)
			}
		}

		try manager.trackFilesOnDisk(ofItemsWithIDs: [902])
		XCTAssert(FileManager.default.fileExists(atPath: immutableURL.path))
		XCTAssertEqual([], try fetchOtherNames(), "The item is gone")

		try manager.trackFilesOnDisk()

		XCTAssertEqual(keptPaths, try Set(FileManager.default.subpathsOfDirectory(atPath: storageURL.path)))
		XCTAssertEqual("Content", try String(contentsOf: hiddenURL, encoding: .utf8))
		XCTAssertEqual(true, try FileManager.default.attributesOfItem(atPath: outerFileURL.path)[.immutable] as? Bool, "Followed the link out of the storage folder")
	}

	/// A new item gets its row before its folder.
	func testFolderOfAnItemThatAppearsDuringTheListingStays() throws {
		let id = try cacheItem(named: "Known", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		_ = try cacheItemFile("Latest", named: "Known", ofItemWithID: id)
		let folderURL = tmpDirURL.appendingPathComponent("900", isDirectory: true)
		let database = try XCTUnwrap(inMemoryDB)
		var isPending = true
		database.inDatabase { db in
			db.trace { [weak database] event in
				if isPending, "\(event)".contains("itemMetadata") {
					isPending = false
					try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
					// Runs after the query that is about to start.
					database?.asyncWrite({ db in
						try ItemMetadata(id: 900, name: "New", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false).insert(db)
					}, completion: { _, _ in })
				}
			}
		}

		try manager.trackFilesOnDisk()

		XCTAssert(FileManager.default.fileExists(atPath: folderURL.path))
		XCTAssertNotNil(try metadataManager.getCachedMetadata(for: 900))
	}

	func testFoldersOfManyItemsStay() throws {
		let ids = try inMemoryDB.write { db in
			try (1 ... 600).map { index in
				let itemMetadata = ItemMetadata(name: "File \(index)", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
				try itemMetadata.insert(db)
				return try XCTUnwrap(itemMetadata.id)
			}
		}
		let ownerlessID = try XCTUnwrap(ids.last) + 1
		for id in ids + [ownerlessID] {
			try FileManager.default.createDirectory(at: tmpDirURL.appendingPathComponent("\(id)"), withIntermediateDirectories: false)
		}

		try manager.trackFilesOnDisk()

		XCTAssertEqual(ids, try FileManager.default.contentsOfDirectory(atPath: XCTUnwrap(tmpDirURL).path).compactMap { Int64($0) }.sorted())
	}

	/// The unlock can run inside `startProvidingItem`, where a coordinated removal would wait for the access that waits for the unlock.
	func testFolderWithoutAnItemIsRemovedWithoutCoordination() throws {
		let folderURL = try writeItemFile("Left behind", named: "File", ofItemWithID: 900).deletingLastPathComponent()
		let fileManagerHelper = CachedFileManagerHelperMock()
		fileManagerHelper.removeItemClosure = { _ in XCTFail("Coordinated the removal") }

		try CachedFileDBManager(database: inMemoryDB, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirURL)).trackFilesOnDisk()

		XCTAssertFalse(FileManager.default.fileExists(atPath: folderURL.path))
	}

	func testFolderThatCannotBeReadEndsOnlyAListingOfGivenItems() throws {
		let unreadableID = try cacheItem(named: "Unreadable", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let unreadableURL = try cacheItemFile("Latest", named: "New", ofItemWithID: unreadableID).deletingLastPathComponent()
		let id = try cacheItem(named: "New", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		_ = try cacheItemFile("Latest", named: "New", ofItemWithID: id)
		_ = try writeItemFile("Old", named: "Old", ofItemWithID: id)
		let lockedURL = try writeItemFile("Left behind", named: "File", ofItemWithID: 900).deletingLastPathComponent()
		for (url, permissions) in [(unreadableURL, 0), (lockedURL, 0o500)] {
			try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
		}
		defer {
			for url in [unreadableURL, lockedURL] {
				try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
			}
		}

		XCTAssertThrowsError(try manager.trackFilesOnDisk(ofItemsWithIDs: [id, unreadableID]))
		XCTAssertEqual([], try fetchOtherNames())

		XCTAssertNoThrow(try manager.trackFilesOnDisk())
		XCTAssertEqual(["Old"], try fetchOtherNames())
	}

	func testFileThatVanishesBeforeTheWriteGetsNoEntry() throws {
		let id = try cacheItem(named: "New", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		_ = try cacheItemFile("Latest", named: "New", ofItemWithID: id)
		let vanishingURL = try writeItemFile("Old", named: "Vanishing", ofItemWithID: id)
		_ = try writeItemFile("Old", named: "Old", ofItemWithID: id)
		inMemoryDB.inDatabase { db in
			db.trace { event in
				if "\(event)".hasPrefix("BEGIN IMMEDIATE") {
					try? FileManager.default.removeItem(at: vanishingURL)
				}
			}
		}

		try manager.trackFilesOnDisk(ofItemsWithIDs: [id])

		XCTAssertFalse(FileManager.default.fileExists(atPath: vanishingURL.path))
		XCTAssertEqual(["Old"], try fetchOtherNames())
	}

	func testCoordinatedRemovalOfAFolderTakesImmutableFilesToo() throws {
		let url = try writeItemFile("Content", named: "File", ofItemWithID: 900)
		try setImmutable(true, of: url)
		defer {
			try? setImmutable(false, of: url)
		}
		let storageFolder = StorageFolder(url: tmpDirURL)
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "CachedFileManagerTests")

		try storageFolder.removeFolder(ofItemWithID: 900, coordinatedBy: fileManagerHelper)

		XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
		XCTAssertNoThrow(try storageFolder.removeFolder(ofItemWithID: 900, coordinatedBy: fileManagerHelper))
	}

	// MARK: Clean-up of Every Name

	func testClearFromCacheRemovesTheFilesUnderEveryName() throws {
		for removal in [manager.evictCachedFile, manager.removeCachedFile] as [(Int64) throws -> Void] {
			let files = try createItemWithThreeNames()

			try removal(files.id)

			XCTAssertEqual([], try fetchNamesOnDisk(ofItemWithID: files.id))
			XCTAssertNil(try manager.getLocalCachedFileInfo(for: files.id))
			XCTAssertEqual([], try fetchOtherNames())
			let evictedVersions = try inMemoryDB.read { try EvictedVersion.filter(EvictedVersion.Columns.correspondingItem == files.id).order(EvictedVersion.Columns.name).fetchAll($0) }
			XCTAssertEqual(["Clone", "Main", "Older"], evictedVersions.map(\.name))
			XCTAssertEqual([cloudDate, cloudDate, nil], evictedVersions.map(\.lastModifiedDate))
		}
	}

	func testClearFromCacheRemovesNothingWhileAnyFileOfTheItemHoldsAnEdit() throws {
		let edits: [(String, (URL) throws -> Void)] = [
			("clone with its date restored", { try $0.appendingPathComponent("Clone").saveEdit() }),
			("file without an entry", { try Data("Edit".utf8).write(to: $0.appendingPathComponent("New")); try self.setModificationDate(Date().addingTimeInterval(60), of: $0.appendingPathComponent("New")) })
		]
		for (description, edit) in edits {
			let files = try createItemWithThreeNames()
			try edit(files.folderURL)
			let names = try fetchNamesOnDisk(ofItemWithID: files.id)

			assertThrowsUnsyncedEdits(try manager.evictCachedFile(for: files.id))
			assertThrowsUnsyncedEdits(try manager.removeCachedFile(for: files.id))

			XCTAssertEqual(names, try fetchNamesOnDisk(ofItemWithID: files.id), description)
			XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: files.id), description)
			XCTAssertEqual(0, try inMemoryDB.read { try EvictedVersion.fetchCount($0) }, description)
		}
	}

	/// An app that still held the file open saved it into the locked vault.
	func testClearFromCacheIsRefusedForASaveAfterAnEviction() throws {
		let files = try createItemWithThreeNames()
		try manager.evictCachedFile(for: files.id)
		let url = try writeItemFile("Edit", named: "Main", ofItemWithID: files.id)

		assertThrowsUnsyncedEdits(try manager.evictCachedFile(for: files.id))
		try manager.clearCache()

		XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8))
	}

	func testClearCacheRemovesEveryFileThatTheCloudHolds() throws {
		let unedited = try createItemWithThreeNames()
		let edited = try createItemWithThreeNames()
		let editedURL = edited.folderURL.appendingPathComponent("Clone")
		try editedURL.saveEdit()
		let uploading = try createItemWithThreeNames()
		try inMemoryDB.insertUploadTaskRecord(for: XCTUnwrap(metadataManager.getCachedMetadata(for: uploading.id)))
		let imported = try createItemWithThreeNames()
		_ = try metadataManager.getCachedMetadata(for: imported.id).map { itemMetadata in
			itemMetadata.isPlaceholderItem = true
			try inMemoryDB.update(itemMetadata)
		}
		let interruptedID = try cacheItem(named: "Interrupted Download", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		_ = try writeItemFile("Downloaded", named: "File", ofItemWithID: interruptedID)
		let uneditedID = try cacheItem(named: "Placeholder", type: .file, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let placeholderURL = try NSFileProviderManager.placeholderURL(for: writeItemFile("", named: "File", ofItemWithID: uneditedID))
		try Data("Placeholder".utf8).write(to: placeholderURL)
		let databaseURL = try XCTUnwrap(tmpDirURL).appendingPathComponent("db.sqlite")
		try Data("Database".utf8).write(to: databaseURL)
		// "Main" and "Clone" of the unedited item, "Main" of the edited one, and "Clone" of the one with an upload. The files without an entry are missing.
		XCTAssertEqual((2 + 1 + 1) * "Content".utf8.count, try manager.getLocalCacheSizeInBytes())

		try manager.clearCache()

		XCTAssertEqual([], try fetchNamesOnDisk(ofItemWithID: unedited.id))
		XCTAssertEqual(["Clone"], try fetchNamesOnDisk(ofItemWithID: edited.id))
		XCTAssertEqual("Edit", try String(contentsOf: editedURL, encoding: .utf8))
		XCTAssertEqual(["Main"], try fetchNamesOnDisk(ofItemWithID: uploading.id))
		XCTAssertEqual(["Clone", "Main", "Older"], try fetchNamesOnDisk(ofItemWithID: imported.id))
		XCTAssertEqual([], try fetchNamesOnDisk(ofItemWithID: interruptedID))
		XCTAssertEqual([placeholderURL.lastPathComponent], try fetchNamesOnDisk(ofItemWithID: uneditedID))
		XCTAssertEqual("Database", try String(contentsOf: databaseURL, encoding: .utf8))
		XCTAssertEqual(0, try manager.getLocalCacheSizeInBytes())

		let registeredUpload = try XCTUnwrap(UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: metadataManager).registerWaitingEdit(forItemWithID: edited.id))
		XCTAssertEqual(cloudDate, registeredUpload.taskRecord.baseCloudDate)
		XCTAssertEqual(editedURL.lastPathComponent, try manager.getLocalCachedFileInfo(for: edited.id)?.localURL.lastPathComponent)
	}

	/// Without its main file, the item's older version would count as an edit from then on.
	func testClearCacheLeavesOutAnItemWhoseFolderCannotBeRead() throws {
		let unreadable = try createItemWithThreeNames()
		let readable = try createItemWithThreeNames()
		try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: unreadable.folderURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.folderURL.path)
		}

		try manager.clearCache()

		try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.folderURL.path)
		XCTAssertEqual(["Clone", "Main", "Older"], try fetchNamesOnDisk(ofItemWithID: unreadable.id))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: unreadable.id))
		XCTAssertEqual([], try fetchNamesOnDisk(ofItemWithID: readable.id))
	}

	func testRemovalOfAFolderTakesTheFilesUnderEveryName() throws {
		for removal in [manager.removeContents, { _ = try self.manager.removeVanishedItem(withID: $0) }] as [(Int64) throws -> Void] {
			let folderID = try cacheItem(named: "Former File", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			// An earlier version made the folder out of a file.
			_ = try cacheItemFile("Content", named: "Main", ofItemWithID: folderID)
			_ = try writeItemFile("Older", named: "Older", ofItemWithID: folderID)
			let files = try createItemWithThreeNames(parentID: folderID)

			try removal(folderID)

			XCTAssertNil(try metadataManager.getCachedMetadata(for: files.id))
			XCTAssertEqual([], try fetchNamesOnDisk(ofItemWithID: folderID) + fetchNamesOnDisk(ofItemWithID: files.id))
			XCTAssertEqual([], try fetchOtherNames())
		}
	}

	func testRemovalOfAFolderKeepsAnEditUnderAnyName() throws {
		let edits: [(String, (ItemFiles) throws -> URL)] = [
			("clone with its date restored", { files in
				let url = files.folderURL.appendingPathComponent("Clone")
				try url.saveEdit()
				return url
			}),
			("save after an eviction", { files in
				try self.manager.evictCachedFile(for: files.id)
				return try self.writeItemFile("Edit", named: "Main", ofItemWithID: files.id)
			})
		]
		for (description, edit) in edits {
			let folderID = try cacheItem(named: description, type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
			let files = try createItemWithThreeNames(parentID: folderID)
			let url = try edit(files)

			assertThrowsUnsyncedEdits(try manager.removeContents(ofFolderWithID: folderID))
			let removal = try manager.removeVanishedItem(withID: folderID)

			XCTAssertEqual([], removal.removedIDs, description)
			XCTAssertEqual([folderID], removal.changedFolderIDs, description)
			XCTAssertEqual("Edit", try String(contentsOf: url, encoding: .utf8), description)
			XCTAssertEqual(true, try inMemoryDB.read { try UploadTaskRecord.fetchOne($0, key: files.id) }?.failed(with: .noSuchItem), description)
			XCTAssertEqual(url.lastPathComponent, try manager.getLocalCachedFileInfo(for: files.id)?.localURL.lastPathComponent, "\(description): Retry would send another file")
		}
	}

	func testRemovalOfAFolderKeepsEverythingIfAFolderOfItsFilesCannotBeRead() throws {
		let folderID = try cacheItem(named: "Folder", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let files = try createItemWithThreeNames(parentID: folderID)
		try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: files.folderURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.folderURL.path)
		}

		assertThrowsUnsyncedEdits(try manager.removeContents(ofFolderWithID: folderID))
		assertThrowsUnsyncedEdits(try manager.removeVanishedItem(withID: folderID))

		try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.folderURL.path)
		XCTAssertEqual(["Clone", "Main", "Older"], try fetchNamesOnDisk(ofItemWithID: files.id))
		XCTAssertNotNil(try metadataManager.getCachedMetadata(for: files.id))
	}

	private struct ItemFiles {
		let id: Int64
		let folderURL: URL
	}

	/// The main file "Main" with its clone "Clone", and the older version "Older", which has no entry.
	private func createItemWithThreeNames(parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue) throws -> ItemFiles {
		let id = try cacheItem(named: UUID().uuidString, type: .file, parentID: parentID)
		let folderURL = try cacheItemFile("Content", named: "Main", ofItemWithID: id).deletingLastPathComponent()
		XCTAssert(try manager.prepareFile(for: id, at: folderURL.appendingPathComponent("Clone")).wasCloned)
		_ = try writeItemFile("Older", named: "Older", ofItemWithID: id)
		return ItemFiles(id: id, folderURL: folderURL)
	}

	private func fetchNamesOnDisk(ofItemWithID id: Int64) throws -> [String] {
		return try FileManager.default.contentsOfDirectory(atPath: XCTUnwrap(tmpDirURL).appendingPathComponent("\(id)").path).sorted()
	}

	private func fetchOtherNames() throws -> [String] {
		return try inMemoryDB.read { try OtherLocalFile.fetchAll($0).map(\.cachedFile.localURL.nfcFileName).sorted() }
	}

	/// At the place that `LocalURLProvider` gives the item's file.
	private func writeItemFile(_ content: String, named name: String, ofItemWithID id: Int64, modificationDate: Date = Date(timeIntervalSince1970: 1)) throws -> URL {
		let folderURL = tmpDirURL.appendingPathComponent("\(id)", isDirectory: true)
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
		let url = folderURL.appendingPathComponent(name)
		try Data(content.utf8).write(to: url)
		try setModificationDate(modificationDate, of: url)
		return url
	}

	private func cacheItemFile(_ content: String, named name: String, ofItemWithID id: Int64) throws -> URL {
		let url = try writeItemFile(content, named: name, ofItemWithID: id)
		try manager.cacheLocalFileInfo(for: id, localURL: url, lastModifiedDate: cloudDate)
		return url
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
		let manager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirURL))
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
				let file = try self.downloadFile(named: "Kept", parentID: parentID)
				try file.url.saveEdit()
				return file.id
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
		try tree.fileURLs[1].saveEdit()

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
		let (id, url) = try cacheFile(named: "Edited", sizeInBytes: 16)
		try url.saveEdit()
		try inMemoryDB.setProtection(.ended(saveDeadline: XCTUnwrap(url.getStatusChangeDate()).addingTimeInterval(10)), ofFileAt: url, ofItemWithID: id)
		let itemMetadata = try metadataManager.getCachedMetadata(for: id)

		let removal = try manager.removeVanishedItem(withID: id)

		XCTAssertEqual([], removal.removedIDs)
		XCTAssertEqual([], removal.changedFolderIDs)
		XCTAssertEqual(itemMetadata, try metadataManager.getCachedMetadata(for: id))
		XCTAssertEqual(0, try inMemoryDB.read { try UploadTaskRecord.fetchCount($0) })
		XCTAssertEqual(.full, try manager.getLocalCachedFileInfo(for: id)?.protection, "Without a record, only the row can keep what the time of the save tells")
	}

	/// An earlier version turned a file into the folder.
	func testVanishedFolderWithOnlyAnEditOfItsOwnIsNoLostFolder() throws {
		let folderID = try cacheItem(named: "Former File", type: .folder, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)
		let emptyFolderID = try cacheItem(named: "Empty", type: .folder, parentID: folderID)
		let url = tmpDirURL.appendingPathComponent("Former File")
		try Data("Original".utf8).write(to: url)
		try manager.cacheLocalFileInfo(for: folderID, localURL: url, lastModifiedDate: nil)
		try url.saveEdit()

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

		assertThrowsUnsyncedEdits(try CachedFileDBManager(database: inMemoryDB, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: tmpDirURL)).removeVanishedItem(withID: folderID))

		XCTAssertEqual("Saved meanwhile", try String(contentsOf: file.url, encoding: .utf8))
		XCTAssertNotNil(try manager.getLocalCachedFileInfo(for: file.id))
		XCTAssertEqual(false, try metadataManager.getCachedMetadata(for: folderID)?.isGoneFromTheCloud)

		XCTAssertEqual([folderID], try manager.removeVanishedItem(withID: folderID).changedFolderIDs)
		XCTAssertEqual("Saved meanwhile", try String(contentsOf: file.url, encoding: .utf8))
	}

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
	let cloudDate = Date(timeIntervalSince1970: 10)
	var tmpDirURL: URL!
	var inMemoryDB: DatabaseQueue!

	override func setUpWithError() throws {
		inMemoryDB = try DatabaseQueue()
		try DatabaseHelper.migrate(inMemoryDB)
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

	/// Describes the file as it is now, so it counts as unedited.
	func cacheMainFile(at url: URL, ofItemWithID id: Int64, cachingDate: Date = Date(), contentHash: String? = nil) throws {
		try inMemoryDB.write { db in
			try LocalCachedFileInfo(lastModifiedDate: cloudDate, correspondingItem: id, localLastModifiedDate: cachingDate, localURL: url, contentHash: contentHash, generationIdentifier: url.generationIdentifier()).save(db)
		}
	}

	/// Gives the file a row of its own next to the item's main file.
	func cacheOtherFile(at url: URL, ofItemWithID id: Int64, lastModifiedDate: Date? = nil, contentHash: String? = nil, downloadedContentHash: String? = nil, copiedGeneration: Data? = nil) throws {
		let cachedFile = try LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: id, localLastModifiedDate: Date(), localURL: url, contentHash: contentHash, downloadedContentHash: downloadedContentHash, generationIdentifier: url.generationIdentifier())
		try inMemoryDB.write { try OtherLocalFile(cachedFile: cachedFile, copiedGeneration: copiedGeneration).insert($0) }
	}

	func setModificationDate(_ modificationDate: Date, of url: URL) throws {
		try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: url.path)
	}

	func setImmutable(_ isImmutable: Bool, of url: URL) throws {
		try FileManager.default.setAttributes([.immutable: isImmutable], ofItemAtPath: url.path)
	}

	func getRandomData(sizeInBytes: Int) -> Data {
		let bytes = [UInt32](repeating: 0, count: sizeInBytes).map { _ in UInt32.random(in: UInt32.min ... UInt32.max) }
		return Data(bytes: bytes, count: sizeInBytes)
	}
}

extension URL {
	/// Saves the file without a report, like an app that gives the file its earlier modification date back.
	func saveEdit(_ content: String = "Edit", options: Data.WritingOptions = []) throws {
		let modificationDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
		try Data(content.utf8).write(to: self, options: options)
		try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: path)
	}

	/// Changes the file's attributes without a save.
	func moveStatusChangeDate() throws {
		let statusChangeDate = try XCTUnwrap(getStatusChangeDate())
		try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
		XCTAssertGreaterThan(try XCTUnwrap(getStatusChangeDate()), statusChangeDate)
	}
}

/// Maps a file for writing like an app can, which hides the file's generation identifier as long as the mapping exists.
final class WritableMapping {
	private let address: UnsafeMutableRawPointer
	private let size: Int
	private var isMapped = true

	init(of url: URL) throws {
		self.size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
		let fileDescriptor = open(url.path, O_RDWR)
		guard fileDescriptor != -1 else {
			throw POSIXError(.init(rawValue: errno) ?? .EIO)
		}
		// The mapping outlives the descriptor.
		defer { close(fileDescriptor) }
		guard let address = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fileDescriptor, 0), address != MAP_FAILED else {
			throw POSIXError(.init(rawValue: errno) ?? .EIO)
		}
		self.address = address
	}

	deinit {
		unmap()
	}

	/// Replaces the first bytes of the file.
	func write(_ content: String) {
		let bytes = Array(content.utf8)
		precondition(isMapped && bytes.count <= size)
		address.copyMemory(from: bytes, byteCount: bytes.count)
	}

	func unmap() {
		if isMapped {
			munmap(address, size)
			isMapped = false
		}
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
