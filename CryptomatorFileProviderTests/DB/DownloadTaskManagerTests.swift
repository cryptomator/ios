//
//  DownloadTaskManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 19.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class DownloadTaskManagerTests: CacheTestCase {
	var manager: DownloadTaskDBManager!
	var itemMetadataManager: ItemMetadataDBManager!
	var cachedFileManager: CachedFileDBManager!
	var uploadTaskManager: UploadTaskDBManager!
	var inMemoryDB: DatabaseQueue!

	override func setUpWithError() throws {
		try super.setUpWithError()
		inMemoryDB = try DatabaseQueue()
		try DatabaseHelper.migrate(inMemoryDB)
		manager = try DownloadTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
		itemMetadataManager = ItemMetadataDBManager(database: inMemoryDB)
		cachedFileManager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "DownloadTaskManagerTests"))
		uploadTaskManager = UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: itemMetadataManager)
	}

	func testCreateAndGetTaskRecord() throws {
		let createdTask = try createTestTask()
		let fetchedTask = try getTaskRecord(for: XCTUnwrap(createdTask.itemMetadata.id))
		XCTAssertEqual(fetchedTask, createdTask.taskRecord)
		XCTAssertEqual(createdTask.itemMetadata.id, fetchedTask.correspondingItem)
		XCTAssertEqual(createdTask.taskRecord.localURL, fetchedTask.localURL)
		XCTAssert(fetchedTask.replaceExisting)
	}

	func testInitWipesPendingDownloadTasksOnly() throws {
		// Init must wipe only download tasks, not the enumeration table.
		let freshDB = try DatabaseQueue()
		try DatabaseHelper.migrate(freshDB)
		let metadataManager = ItemMetadataDBManager(database: freshDB)

		let downloadItem = ItemMetadata(name: "DL.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let enumItem = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManager.cacheMetadata(downloadItem)
		try metadataManager.cacheMetadata(enumItem)
		try freshDB.write { db in
			try DownloadTaskRecord(correspondingItem: downloadItem.id!, replaceExisting: false, localURL: URL(string: "/tmp/dl")!).save(db)
			try ItemEnumerationTaskRecord(correspondingItem: enumItem.id!, pageToken: nil).save(db)
		}

		_ = try DownloadTaskDBManager(database: freshDB, itemMetadataManager: metadataManager)

		try freshDB.read { db in
			XCTAssertEqual(0, try DownloadTaskRecord.fetchCount(db), "init should wipe pending download tasks")
			XCTAssertEqual(1, try ItemEnumerationTaskRecord.fetchCount(db), "init must not touch the enumeration table")
		}
	}

	func testRemoveTaskRecord() throws {
		let createdTask = try createTestTask()
		try manager.removeTaskRecord(createdTask.taskRecord)
		XCTAssertThrowsError(try getTaskRecord(for: XCTUnwrap(createdTask.itemMetadata.id))) { XCTAssert($0 is RecordError, "Throws the wrong error: \($0)") }
	}

	// MARK: - Finish Replacing Download

	func testReplacingDownloadPublishesOverAnUntouchedFile() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: nil)

		let finishedDownload = try finishReplacingDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testReplacingDownloadPublishesOverAFileModifiedInTheMillisecondOfItsCaching() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cache(item, cachingDate: Date(timeIntervalSince1970: 1_700_000_000.123_1))
		try setModificationDate(Date(timeIntervalSince1970: 1_700_000_000.123_4), of: item.localURL)

		let finishedDownload = try finishReplacingDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testReplacingDownloadPublishesOverAFileWithAFutureDate() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: nil)
		try setModificationDate(Date().addingTimeInterval(3600), of: item.localURL)

		let finishedDownload = try finishReplacingDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	/// An interrupted first download leaves a file without a cached file row.
	func testReplacingDownloadPublishesOverAFileWithoutACachedFileRow() throws {
		let item = try cacheItem()
		try write("Interrupted", to: item.localURL)

		let finishedDownload = try finishReplacingDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testReplacingDownloadKeepsAndRegistersAnUnreportedEdit() throws {
		let item = try cacheItem()
		try write("Edit", to: item.localURL)
		let baseCloudDate = Date(timeIntervalSince1970: 1)
		try cache(item, cachingDate: Date().addingTimeInterval(-60), lastModifiedDate: baseCloudDate)

		let finishedDownload = try finishReplacingDownload(of: item)

		guard case let .keptEdit(registeredUpload?) = finishedDownload.outcome else {
			return XCTFail("Replaced or did not register the edit: \(finishedDownload.outcome)")
		}
		XCTAssertEqual("Edit", try String(contentsOf: item.localURL, encoding: .utf8))
		XCTAssertEqual(registeredUpload.attemptID, try uploadTaskManager.getTaskRecord(for: item.id)?.attemptID)
		XCTAssertNotNil(registeredUpload.attemptID)
		XCTAssertEqual(baseCloudDate, registeredUpload.baseCloudDate)
		XCTAssertEqual(.isUploading, finishedDownload.itemMetadata.statusCode)
		XCTAssertEqual(.isUploading, try getRow(item).statusCode)
	}

	func testReplacingDownloadKeepsAnEditWithAnUploadRecord() throws {
		let error = NSFileProviderError(.serverUnreachable) as NSError
		try assertReplacingDownloadKeepsEdit(recordError: nil, attemptID: UUID(), expectedStatus: .isUploading)
		try assertReplacingDownloadKeepsEdit(recordError: error, attemptID: UUID(), expectedStatus: .uploadError)
		try assertReplacingDownloadKeepsEdit(recordError: error, attemptID: nil, expectedStatus: .uploadError)
	}

	private func assertReplacingDownloadKeepsEdit(recordError: NSError?, attemptID: UUID?, expectedStatus: ItemStatus, file: StaticString = #filePath, line: UInt = #line) throws {
		let item = try cacheItem()
		try write("Edit", to: item.localURL)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: Date(timeIntervalSince1970: 1))
		try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: recordError, attemptID: attemptID)

		let finishedDownload = try finishReplacingDownload(of: item)

		guard case .keptEdit(registeredUpload: nil) = finishedDownload.outcome else {
			return XCTFail("Unexpected outcome: \(finishedDownload.outcome)", file: file, line: line)
		}
		XCTAssertEqual("Edit", try String(contentsOf: item.localURL, encoding: .utf8), file: file, line: line)
		XCTAssertEqual(expectedStatus, try getRow(item).statusCode, file: file, line: line)
		let uploadTaskRecord = try XCTUnwrap(uploadTaskManager.getTaskRecord(for: item.id), file: file, line: line)
		XCTAssertEqual(attemptID, uploadTaskRecord.attemptID, file: file, line: line)
		XCTAssertEqual(Date(timeIntervalSince1970: 1), try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.lastModifiedDate, file: file, line: line)
	}

	func testReplacingDownloadRemembersTheReplacedVersion() throws {
		let cases = [
			("OLDER", false, true),
			(nil, false, true),
			("OLDER", true, true),
			(downloadedContentHash, true, false)
		]
		for (contentHash, wasMarked, isMarked) in cases {
			let item = try cacheItem()
			try write("Old", to: item.localURL)
			try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: nil)
			try inMemoryDB.write { db in
				_ = try LocalCachedFileInfo.filter(key: item.id).updateAll(db, LocalCachedFileInfo.Columns.contentHash.set(to: contentHash), LocalCachedFileInfo.Columns.replacedAnotherVersion.set(to: wasMarked))
			}

			try assertPublished(finishReplacingDownload(of: item), of: item)

			XCTAssertEqual(isMarked, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "\(String(describing: contentHash)), \(wasMarked)")
		}
	}

	/// After a rename, an editor can still hold the file under its old name, and the entry describes a later one or is gone.
	func testDownloadOverAFileThatTheEntryDoesNotDescribeReplacesAnUnknownVersion() throws {
		for evictsTheLaterFile in [false, true] {
			let item = try cacheItem()
			try write("Old", to: item.localURL)
			let laterURL = item.localURL.deletingLastPathComponent().appendingPathComponent("New Name")
			try write("Downloaded", to: laterURL)
			try inMemoryDB.write { db in
				try LocalCachedFileInfo(lastModifiedDate: cloudDate, correspondingItem: item.id, localLastModifiedDate: Date(), localURL: laterURL, contentHash: downloadedContentHash).insert(db)
			}
			if evictsTheLaterFile {
				try cachedFileManager.removeCachedFile(for: item.id)
			}

			try assertPublished(finishReplacingDownload(of: item), of: item)

			XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "A save of the old version would replace the downloaded one")
		}
	}

	func testEvictedVersionCountsOnlyUntilTheFileIsCachedAgain() throws {
		let item = try cacheItem()
		func cacheAndEvict(lastModifiedDate: Date) throws {
			try write("Old", to: item.localURL)
			try inMemoryDB.write { db in
				try LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: item.id, localLastModifiedDate: Date(), localURL: item.localURL, contentHash: downloadedContentHash).insert(db)
			}
			try cachedFileManager.removeCachedFile(for: item.id)
		}
		try cacheAndEvict(lastModifiedDate: Date(timeIntervalSince1970: 1))
		// An editor that saves under another name leaves an entry without a download.
		try inMemoryDB.write { db in
			try LocalCachedFileInfo(lastModifiedDate: cloudDate, correspondingItem: item.id, localLastModifiedDate: Date(), localURL: item.localURL, contentHash: downloadedContentHash).insert(db)
		}
		try write("Saved", to: item.localURL)
		try setModificationDate(Date().addingTimeInterval(-60), of: item.localURL)

		try assertPublished(finishReplacingDownload(of: item), of: item)
		XCTAssertEqual(false, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "Compared with the version before the save")

		try cachedFileManager.removeCachedFile(for: item.id)
		try cacheAndEvict(lastModifiedDate: cloudDate)
		_ = try finishFirstDownload(of: item)
		XCTAssertEqual(false, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "Kept the version of the first eviction")
	}

	/// An editor can still hold the version whose cached file is gone.
	func testFirstDownloadAfterAnEvictionRemembersTheReplacedVersion() throws {
		let cases = [
			(Date(timeIntervalSince1970: 1), cloudDate, false, true),
			(nil, cloudDate, false, true),
			(nil, nil, false, true),
			(cloudDate, cloudDate, true, true),
			(cloudDate, cloudDate, false, false)
		]
		let evictions: [(String, (Int64) throws -> Void)] = [
			("removed download", { try self.cachedFileManager.removeCachedFile(for: $0) }),
			("cleared cache", { _ in try self.cachedFileManager.clearCache() })
		]
		for (description, evict) in evictions {
			for (evictedDate, downloadedDate, wasMarked, isMarked) in cases {
				let item = try cacheItem()
				try write("Old", to: item.localURL)
				try inMemoryDB.write { db in
					try LocalCachedFileInfo(lastModifiedDate: evictedDate, correspondingItem: item.id, localLastModifiedDate: Date(), localURL: item.localURL, contentHash: downloadedContentHash, replacedAnotherVersion: wasMarked).insert(db)
				}
				try evict(item.id)

				_ = try finishFirstDownload(of: item, lastModifiedDate: downloadedDate)

				let message = "\(description): \(String(describing: evictedDate)), \(String(describing: downloadedDate)), \(wasMarked)"
				let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: item.id))
				XCTAssertEqual(isMarked, cachedFile.replacedAnotherVersion, message)
				XCTAssertEqual(downloadedDate, cachedFile.lastModifiedDate, message)
				XCTAssertEqual(isMarked ? downloadedContentHash : nil, cachedFile.contentHash, "\(message): only the date tells that it is the evicted version")
				XCTAssertNil(try inMemoryDB.read { try EvictedVersion.fetchOne($0, key: item.id) }, "\(description): a later download would compare with this version again")
			}
		}
	}

	/// After a rename, the first download under the new name takes the place of the version that an editor can still hold.
	func testFirstDownloadUnderANewNameRemembersTheReplacedVersion() throws {
		for (contentHash, isMarked) in [("OLDER", true), (nil, true), (downloadedContentHash, false)] {
			let item = try cacheItem()
			let oldURL = item.localURL.deletingLastPathComponent().appendingPathComponent("Old Name")
			try write("Old", to: oldURL)
			try inMemoryDB.write { db in
				try LocalCachedFileInfo(lastModifiedDate: cloudDate, correspondingItem: item.id, localLastModifiedDate: Date(), localURL: oldURL, contentHash: contentHash).insert(db)
			}

			try assertPublished(finishFirstDownload(of: item), of: item)

			XCTAssertEqual(isMarked, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, String(describing: contentHash))
		}
	}

	func testFirstDownloadReplacesNothing() throws {
		let item = try cacheItem()

		_ = try finishFirstDownload(of: item)

		XCTAssertEqual(false, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion)
	}

	func testFailedReplacementLeavesFileAndRowsAsTheyWere() throws {
		let item = try cacheItem(statusCode: .downloadError)
		try write("Old", to: item.localURL)
		let cachedDate = Date(timeIntervalSince1970: 1)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: cachedDate)
		let taskRecord = DownloadTaskRecord(correspondingItem: item.id, replaceExisting: true, localURL: item.localURL)

		XCTAssertThrowsError(try manager.finishDownload(taskRecord, downloadedFileURL: tmpDirURL.appendingPathComponent("Missing"), lastModifiedDate: cloudDate, contentHash: nil))

		XCTAssertEqual("Old", try String(contentsOf: item.localURL, encoding: .utf8))
		XCTAssertEqual(cachedDate, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.lastModifiedDate)
		XCTAssertEqual(.downloadError, try getRow(item).statusCode)
	}

	// MARK: - Finish First Download

	func testFirstDownloadRemovesAFailedRecordWhoseFileIsGone() throws {
		let item = try cacheItem(statusCode: .uploadError)
		try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: NSFileProviderError(.noSuchItem) as NSError)

		let finishedDownload = try finishFirstDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testFirstDownloadRemovesAFailedRecordWhoseURLDiffersOnlyInUnicodeForm() throws {
		let item = try cacheItem(named: "Erh\u{F6}hung", statusCode: .uploadError)
		let decomposedURL = item.localURL.deletingLastPathComponent().appendingPathComponent("Erho\u{308}hung")
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: decomposedURL, lastModifiedDate: nil)
		try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: NSFileProviderError(.noSuchItem) as NSError)

		let finishedDownload = try finishFirstDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testFirstDownloadKeepsTheFailedRecordOfAPlaceholder() throws {
		for code in [NSFileProviderError.filenameCollision, .serverUnreachable] {
			let item = try cacheItem(statusCode: .uploadError, isPlaceholderItem: true)
			try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: NSFileProviderError(code) as NSError)
			try inMemoryDB.write { db in
				_ = try UploadTaskRecord.filter(key: item.id).updateAll(db, UploadTaskRecord.Columns.baseContentHash.set(to: UploadTaskRecord.collidedContentHash))
			}

			let finishedDownload = try finishFirstDownload(of: item)

			XCTAssertEqual(UploadTaskRecord.collidedContentHash, try uploadTaskManager.getTaskRecord(for: item.id)?.baseContentHash)
			XCTAssertEqual(.uploadError, finishedDownload.itemMetadata.statusCode, "A listing would leave the cloud's file out")
			XCTAssertEqual(true, try uploadTaskManager.getTaskRecord(for: item.id)?.failed(with: code), "A later attempt would forget which cloud file can be its own")
		}
	}

	func testFirstDownloadKeepsAnEditUnderTheItemsOldName() throws {
		let error = NSFileProviderError(.serverUnreachable) as NSError
		for (recordError, expectedStatus) in [(nil, .isUploading), (error, .uploadError)] as [(NSError?, ItemStatus)] {
			let item = try cacheItem()
			let oldURL = item.localURL.deletingLastPathComponent().appendingPathComponent("Old Name")
			try write("Edit", to: oldURL)
			let saveDate = Date(timeIntervalSince1970: 1)
			try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: oldURL, lastModifiedDate: saveDate)
			let taskRecord = try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: recordError)

			let finishedDownload = try finishFirstDownload(of: item)

			guard case .published = finishedDownload.outcome else {
				return XCTFail("Reported a conflict: \(finishedDownload.outcome)")
			}
			XCTAssertEqual(expectedStatus, finishedDownload.itemMetadata.statusCode)
			XCTAssertEqual(taskRecord.attemptID, try uploadTaskManager.getTaskRecord(for: item.id)?.attemptID)
			let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: item.id))
			XCTAssertEqual(oldURL, cachedFile.localURL)
			XCTAssertEqual(saveDate, cachedFile.lastModifiedDate)
			XCTAssertNil(cachedFile.contentHash, "The entry describes the edited file, not the downloaded one")
		}
	}

	func testFirstDownloadKeepsARunningUploadUnderTheSameName() throws {
		let item = try cacheItem(statusCode: .isUploading)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: nil)
		let taskRecord = try inMemoryDB.insertUploadTaskRecord(for: getRow(item))

		let finishedDownload = try finishFirstDownload(of: item)

		XCTAssertEqual(.isUploading, finishedDownload.itemMetadata.statusCode)
		XCTAssertEqual(taskRecord.attemptID, try uploadTaskManager.getTaskRecord(for: item.id)?.attemptID)
	}

	func testFirstDownloadRemovesAFailedRecordWhoseFileIsGoneUnderTheOldName() throws {
		let item = try cacheItem(statusCode: .uploadError)
		let oldURL = item.localURL.deletingLastPathComponent().appendingPathComponent("Old Name")
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: oldURL, lastModifiedDate: nil)
		try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: NSFileProviderError(.noSuchItem) as NSError)

		let finishedDownload = try finishFirstDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testDownloadNextToAnEditUnderTheOldNameIsReplacedOnceTheEditIsUploaded() throws {
		let item = try cacheItemWithUploadedEditUnderItsOldName()

		let finishedDownload = try finishReplacingDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testUnreportedEditOfADownloadNextToAnEditUnderTheOldNameStays() throws {
		let item = try cacheItemWithUploadedEditUnderItsOldName()
		try write("Edit", to: item.localURL)

		let finishedDownload = try finishReplacingDownload(of: item)

		guard case .keptEdit(registeredUpload: .some) = finishedDownload.outcome else {
			return XCTFail("Replaced or did not register the edit: \(finishedDownload.outcome)")
		}
		XCTAssertEqual("Edit", try String(contentsOf: item.localURL, encoding: .utf8))
	}

	/// The item's file under its current name is the version that was downloaded before the edit reached the cloud.
	private func cacheItemWithUploadedEditUnderItsOldName() throws -> TestItem {
		let item = try cacheItem()
		let oldURL = item.localURL.deletingLastPathComponent().appendingPathComponent("Old Name")
		try write("Edit", to: oldURL)
		try cache(TestItem(id: item.id, localURL: oldURL), cachingDate: Date().addingTimeInterval(-60))
		try inMemoryDB.insertUploadTaskRecord(for: getRow(item))
		_ = try finishFirstDownload(of: item)
		try uploadTaskManager.removeTaskRecord(for: item.id)
		return item
	}

	func testChangesMadeDuringTheDownloadSurvive() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: nil)
		let changedMetadata = try getRow(item)
		changedMetadata.name = "Renamed"
		changedMetadata.tagData = Data("Tag".utf8)
		changedMetadata.favoriteRank = 7
		changedMetadata.lastEnumeratedAt = Date(timeIntervalSince1970: 3)
		try inMemoryDB.update(changedMetadata)

		_ = try finishReplacingDownload(of: item)

		XCTAssertEqual(changedMetadata, try getRow(item))
	}

	func testFinishDownloadOfARemovedItemReturnsNil() throws {
		let taskRecord = DownloadTaskRecord(correspondingItem: 99, replaceExisting: false, localURL: tmpDirURL.appendingPathComponent("File"))

		XCTAssertNil(try manager.finishDownload(taskRecord, downloadedFileURL: taskRecord.localURL, lastModifiedDate: nil, contentHash: nil))
	}

	private let cloudDate = Date(timeIntervalSince1970: 10)
	private let downloadedContentHash = "DOWNLOADED"

	private struct TestItem {
		let id: Int64
		/// Lies in a folder of the item's own.
		let localURL: URL
	}

	private func cacheItem(named name: String = "File", statusCode: ItemStatus = .isUploaded, isPlaceholderItem: Bool = false) throws -> TestItem {
		let itemMetadata = ItemMetadata(name: "\(UUID().uuidString) \(name)", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: cloudDate, statusCode: statusCode, isPlaceholderItem: isPlaceholderItem)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)
		let itemDirectory = tmpDirURL.appendingPathComponent("\(id)", isDirectory: true)
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		return TestItem(id: id, localURL: itemDirectory.appendingPathComponent(name))
	}

	private func cache(_ item: TestItem, cachingDate: Date, lastModifiedDate: Date? = nil) throws {
		try inMemoryDB.write { db in
			try LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: item.id, localLastModifiedDate: cachingDate, localURL: item.localURL).save(db)
		}
	}

	private func write(_ content: String, to url: URL) throws {
		try Data(content.utf8).write(to: url)
	}

	private func setModificationDate(_ date: Date, of url: URL) throws {
		try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
	}

	private func getRow(_ item: TestItem) throws -> ItemMetadata {
		return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: item.id))
	}

	private func finishReplacingDownload(of item: TestItem) throws -> FinishedDownload {
		let downloadedFileURL = item.localURL.createCollisionURL()
		try write("Downloaded", to: downloadedFileURL)
		let taskRecord = DownloadTaskRecord(correspondingItem: item.id, replaceExisting: true, localURL: item.localURL)
		return try XCTUnwrap(manager.finishDownload(taskRecord, downloadedFileURL: downloadedFileURL, lastModifiedDate: cloudDate, contentHash: downloadedContentHash))
	}

	private func finishFirstDownload(of item: TestItem) throws -> FinishedDownload {
		return try finishFirstDownload(of: item, lastModifiedDate: cloudDate)
	}

	private func finishFirstDownload(of item: TestItem, lastModifiedDate: Date?) throws -> FinishedDownload {
		try write("Downloaded", to: item.localURL)
		let taskRecord = DownloadTaskRecord(correspondingItem: item.id, replaceExisting: false, localURL: item.localURL)
		return try XCTUnwrap(manager.finishDownload(taskRecord, downloadedFileURL: item.localURL, lastModifiedDate: lastModifiedDate, contentHash: downloadedContentHash))
	}

	private func assertPublished(_ finishedDownload: FinishedDownload, of item: TestItem, file: StaticString = #filePath, line: UInt = #line) throws {
		guard case .published = finishedDownload.outcome else {
			return XCTFail("Kept an edit where there is none: \(finishedDownload.outcome)", file: file, line: line)
		}
		XCTAssertEqual("Downloaded", try String(contentsOf: item.localURL, encoding: .utf8), file: file, line: line)
		XCTAssertEqual(.isUploaded, finishedDownload.itemMetadata.statusCode, file: file, line: line)
		XCTAssertEqual(try getRow(item), finishedDownload.itemMetadata, file: file, line: line)
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: item.id), file: file, line: line)
		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: item.id), file: file, line: line)
		XCTAssertEqual(cloudDate, cachedFile.lastModifiedDate, file: file, line: line)
		XCTAssertEqual(downloadedContentHash, cachedFile.contentHash, file: file, line: line)
		XCTAssertEqual(item.localURL, cachedFile.localURL, file: file, line: line)
	}

	private func createTestTask() throws -> DownloadTask {
		let cloudPath = CloudPath("/Test")
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let localURL = URL(string: "/Test")!
		let createdTask = try manager.createTask(for: itemMetadata, replaceExisting: true, localURL: localURL, onURLSessionTaskCreation: nil)
		XCTAssertEqual(cloudPath, createdTask.cloudPath)
		return createdTask
	}

	private func getTaskRecord(for id: Int64) throws -> DownloadTaskRecord {
		try inMemoryDB.read({ db in
			try DownloadTaskRecord.find(db, key: id)
		})
	}
}
