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

	override func setUpWithError() throws {
		try super.setUpWithError()
		manager = try DownloadTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
		itemMetadataManager = ItemMetadataDBManager(database: inMemoryDB)
		cachedFileManager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "DownloadTaskManagerTests"), storageFolder: StorageFolder(url: tmpDirURL))
		uploadTaskManager = UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: itemMetadataManager)
	}

	func testCreateAndGetTaskRecord() throws {
		let createdTask = try createTestTask()
		let fetchedTask = try getTaskRecord(for: XCTUnwrap(createdTask.itemMetadata.id))
		XCTAssertEqual(fetchedTask, createdTask.taskRecord)
		XCTAssertEqual(createdTask.itemMetadata.id, fetchedTask.correspondingItem)
		XCTAssertEqual(createdTask.taskRecord.localURL, fetchedTask.localURL)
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
			try DownloadTaskRecord(correspondingItem: downloadItem.id!, localURL: URL(string: "/tmp/dl")!).save(db)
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

	func testReplacingDownloadPublishesOverAFileModifiedInTheMillisecondOfItsCaching() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cache(item, cachingDate: Date(timeIntervalSince1970: 1_700_000_000.123_1))
		try setModificationDate(Date(timeIntervalSince1970: 1_700_000_000.123_4), of: item.localURL)

		let finishedDownload = try finishDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testReplacingDownloadPublishesOverAFileWithAFutureDate() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cache(item, cachingDate: Date())
		try setModificationDate(Date().addingTimeInterval(3600), of: item.localURL)

		let finishedDownload = try finishDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	/// Without the full version, every provided file is immutable.
	func testReplacingDownloadPublishesOverAnImmutableFile() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: nil)
		try setImmutable(true, of: item.localURL)
		defer {
			try? setImmutable(false, of: item.localURL)
		}

		try assertPublished(finishDownload(of: item), of: item)
	}

	/// An interrupted first download of an earlier version left a file without a cached file row.
	func testReplacingDownloadPublishesOverAFileWithoutACachedFileRow() throws {
		let item = try cacheItem()
		try write("Interrupted", to: item.localURL)

		let finishedDownload = try finishDownload(of: item)

		try assertPublished(finishedDownload, of: item)
	}

	func testReplacingDownloadKeepsAndRegistersAnUnreportedEdit() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		let baseCloudDate = Date(timeIntervalSince1970: 1)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: baseCloudDate)
		try item.localURL.saveEdit()

		let finishedDownload = try finishDownload(of: item)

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

	func testSaveOfADownloadedFileThatRestoredTheDateIsAnEdit() throws {
		for replacesAFile in [false, true] {
			let item = try cacheItem()
			_ = try finishDownload(of: item)
			if replacesAFile {
				try assertPublished(finishDownload(of: item), of: item)
			}
			let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: item.id))
			XCTAssertFalse(cachedFile.mayHoldUnreportedEdit, "Replaces a file: \(replacesAFile)")

			try item.localURL.saveEdit()

			XCTAssert(cachedFile.mayHoldUnreportedEdit, "Replaces a file: \(replacesAFile)")
		}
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

		let finishedDownload = try finishDownload(of: item)

		guard case .keptEdit(registeredUpload: nil) = finishedDownload.outcome else {
			return XCTFail("Unexpected outcome: \(finishedDownload.outcome)", file: file, line: line)
		}
		XCTAssertEqual("Edit", try String(contentsOf: item.localURL, encoding: .utf8), file: file, line: line)
		XCTAssertEqual(expectedStatus, finishedDownload.itemMetadata.statusCode, file: file, line: line)
		XCTAssertEqual(expectedStatus, try getRow(item).statusCode, file: file, line: line)
		let uploadTaskRecord = try XCTUnwrap(uploadTaskManager.getTaskRecord(for: item.id), file: file, line: line)
		XCTAssertEqual(attemptID, uploadTaskRecord.attemptID, file: file, line: line)
		XCTAssertEqual(Date(timeIntervalSince1970: 1), try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.lastModifiedDate, file: file, line: line)
	}

	/// The same contents are downloaded again if the server reports no dates or another access downloaded them first. An app can still hold the version before them.
	func testDownloadOfTheSameContentsKeepsTheProtectionAndAnyOtherProtectsTheReplacedVersion() throws {
		let saveDeadline = Date(timeIntervalSince1970: 100)
		for protection in [ReplacedVersionProtection.full, .weak(saveDeadline: saveDeadline), .ended(saveDeadline: saveDeadline), .none] {
			for (contentHash, replacedAnotherVersion) in [(downloadedContentHash, false), ("OLDER", true), (nil, true)] {
				for isMainFile in [true, false] {
					let message = "\(protection), \(String(describing: contentHash)), main file: \(isMainFile)"
					let item = try cacheItem()
					try write("Old", to: item.localURL)
					if isMainFile {
						try cacheMainFile(at: item.localURL, ofItemWithID: item.id, contentHash: contentHash)
					} else {
						try cacheMainFile(named: "Other Name", of: item)
						try cacheOtherFile(at: item.localURL, ofItemWithID: item.id, lastModifiedDate: cloudDate, contentHash: contentHash)
					}
					try inMemoryDB.setProtection(protection, ofFileAt: item.localURL, ofItemWithID: item.id)

					let finishedDownload = try finishDownload(of: item)

					try assertPublished(finishedDownload, of: item)
					XCTAssertEqual(replacedAnotherVersion, finishedDownload.replacedAnotherVersion, message)
					XCTAssertEqual(replacedAnotherVersion ? .full : protection, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.protection, message)
				}
			}
		}
	}

	/// After a rename, an editor can still hold the file under its old name, while the entry describes a later one.
	func testDownloadOverAFileThatTheEntryDoesNotDescribeReplacesAnUnknownVersion() throws {
		let item = try cacheItem()
		try write("Old", to: item.localURL)
		try cacheMainFile(named: "New Name", of: item, contentHash: downloadedContentHash)

		try assertPublished(finishDownload(of: item), of: item)

		XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "A save of the old version would replace the downloaded one")
	}

	func testDownloadKeepsAndRegistersAnEditOfAFileThatTheEntryDoesNotDescribe() throws {
		let edits: [(String, (TestItem) throws -> Void)] = [
			("a file with a row of its own", { item in
				try self.cacheMainFile(named: "New Name", of: item)
				try self.write("Old", to: item.localURL)
				try self.cacheOtherFile(at: item.localURL, ofItemWithID: item.id, lastModifiedDate: self.cloudDate)
				try item.localURL.saveEdit()
			}),
			("a later file without a row", { item in
				try self.cacheMainFile(named: "New Name", of: item, cachingDate: Date().addingTimeInterval(-60))
				try self.write("Edit", to: item.localURL)
			}),
			("a file that is back after the eviction", { item in
				try self.cacheMainFile(named: "New Name", of: item)
				try self.cachedFileManager.removeCachedFile(for: item.id)
				try self.write("Edit", to: item.localURL)
			}),
			("a file whose registration broke off", { item in
				try self.write("Edit", to: item.localURL)
				try self.inMemoryDB.insertUploadTaskRecord(for: self.getRow(item))
			})
		]
		for (description, saveEdit) in edits {
			let item = try cacheItem()
			try saveEdit(item)

			let finishedDownload = try finishDownload(of: item)

			guard case let .keptEdit(registeredUpload?) = finishedDownload.outcome else {
				XCTFail("\(description): \(finishedDownload.outcome)")
				continue
			}
			XCTAssertEqual("Edit", try String(contentsOf: item.localURL, encoding: .utf8), description)
			XCTAssertEqual(registeredUpload.attemptID, try uploadTaskManager.getTaskRecord(for: item.id)?.attemptID, description)
			XCTAssertEqual(item.localURL, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.localURL, "\(description): the upload would send another file")
			XCTAssertEqual(.isUploading, try getRow(item).statusCode, description)
		}
	}

	func testDownloadGivesWayToAnEditUnderAnotherName() throws {
		for isRegistered in [true, false] {
			for hasOutdatedFile in [true, false] {
				let message = "Registered: \(isRegistered), outdated file: \(hasOutdatedFile)"
				let item = try cacheItem()
				let otherURL = try cacheMainFile(named: "Other Name", of: item)
				if hasOutdatedFile {
					try write("Old", to: item.localURL)
					try cacheOtherFile(at: item.localURL, ofItemWithID: item.id, lastModifiedDate: cloudDate)
				}
				try otherURL.saveEdit()
				if isRegistered {
					try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: NSFileProviderError(.serverUnreachable) as NSError)
				}
				let taskRecord = try uploadTaskManager.getTaskRecord(for: item.id)

				let finishedDownload = try finishDownload(of: item)

				guard case let .keptEdit(registeredUpload) = finishedDownload.outcome else {
					XCTFail("Published an older version, \(message)")
					continue
				}
				XCTAssertEqual(isRegistered, registeredUpload == nil, message)
				XCTAssertEqual(isRegistered ? .uploadError : .isUploading, try getRow(item).statusCode, message)
				XCTAssertEqual(try getRow(item), finishedDownload.itemMetadata, message)
				XCTAssertEqual((registeredUpload ?? taskRecord)?.attemptID, try uploadTaskManager.getTaskRecord(for: item.id)?.attemptID, message)
				XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.localURL, "The upload would send another file, \(message)")
				XCTAssertEqual(hasOutdatedFile ? "Old" : nil, try? String(contentsOf: item.localURL, encoding: .utf8), message)
			}
		}
	}

	func testDownloadRegistersTheEarlierOfTwoEdits() throws {
		let item = try cacheItem()
		let otherURL = try cacheMainFile(named: "Other Name", of: item)
		try write("Old", to: item.localURL)
		try cacheOtherFile(at: item.localURL, ofItemWithID: item.id, lastModifiedDate: cloudDate)
		try otherURL.saveEdit("First")
		Thread.sleep(forTimeInterval: 0.01)
		try item.localURL.saveEdit("Second")

		let finishedDownload = try finishDownload(of: item)

		guard case let .keptEdit(registeredUpload?) = finishedDownload.outcome else {
			return XCTFail("\(finishedDownload.outcome)")
		}
		XCTAssertEqual(registeredUpload.attemptID, try uploadTaskManager.getTaskRecord(for: item.id)?.attemptID)
		XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.localURL, "The earlier edit would replace the later one in the cloud")
		XCTAssertEqual("Second", try String(contentsOf: item.localURL, encoding: .utf8))
	}

	func testDownloadBecomesTheCachedFileAndThePreviousOneKeepsItsEntry() throws {
		let item = try cacheItem()
		let previousURL = try cacheMainFile(named: "Other Name", of: item)
		try write("Old", to: item.localURL)
		try cacheOtherFile(at: item.localURL, ofItemWithID: item.id, lastModifiedDate: cloudDate)

		try assertPublished(finishDownload(of: item), of: item)

		let otherFiles = try inMemoryDB.read { try OtherLocalFile.fetchAll($0) }
		XCTAssertEqual([previousURL], otherFiles.map(\.cachedFile.localURL))
		XCTAssertEqual([false], otherFiles.map(\.cachedFile.mayHoldUnreportedEdit))
	}

	func testDownloadRemembersTheVersionOfAFileThatIsGone() throws {
		let item = try cacheItem()
		try cacheMainFile(named: "Other Name", of: item, contentHash: downloadedContentHash)
		try write("Old", to: item.localURL)
		try cacheOtherFile(at: item.localURL, ofItemWithID: item.id, lastModifiedDate: cloudDate, contentHash: "OLDER")
		try FileManager.default.removeItem(at: item.localURL)

		try assertPublished(finishDownload(of: item), of: item)

		XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "A save of the old version would replace the downloaded one")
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
		try write("Saved", to: item.localURL)
		try cacheMainFile(at: item.localURL, ofItemWithID: item.id, contentHash: downloadedContentHash)

		try assertPublished(finishDownload(of: item), of: item)
		XCTAssertEqual(false, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "Compared with the version before the save")

		try cachedFileManager.removeCachedFile(for: item.id)
		try cacheAndEvict(lastModifiedDate: cloudDate)
		_ = try finishDownload(of: item)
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

				let finishedDownload = try finishDownload(of: item, lastModifiedDate: downloadedDate)

				let message = "\(description): \(String(describing: evictedDate)), \(String(describing: downloadedDate)), \(wasMarked)"
				let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: item.id))
				XCTAssertEqual(isMarked, finishedDownload.replacedAnotherVersion, message)
				XCTAssertEqual(isMarked, cachedFile.replacedAnotherVersion, message)
				XCTAssertEqual(downloadedDate, cachedFile.lastModifiedDate, message)
				XCTAssertEqual(isMarked ? downloadedContentHash : nil, cachedFile.contentHash, "\(message): only the date tells that it is the evicted version")
				XCTAssertNil(try inMemoryDB.read { try EvictedVersion.fetchOne($0, key: item.localURL.localFileKey(forItemWithID: item.id)) }, "\(description): a later download would compare with this version again")
			}
		}
	}

	/// Two accesses can download the evicted version at the same time. The second one then replaces nothing, unless the date tells that the first contents weren't the evicted version.
	func testSecondDownloadAfterAnEvictionComparesTheDateAsWell() throws {
		for (secondDate, replacedAnotherVersion) in [(cloudDate, false), (cloudDate.addingTimeInterval(10), true)] {
			let item = try cacheItem()
			try write("Old", to: item.localURL)
			try cacheMainFile(at: item.localURL, ofItemWithID: item.id, contentHash: downloadedContentHash)
			try cachedFileManager.removeCachedFile(for: item.id)
			_ = try finishDownload(of: item)

			let finishedDownload = try finishDownload(of: item, lastModifiedDate: secondDate)

			XCTAssertEqual(replacedAnotherVersion, finishedDownload.replacedAnotherVersion, "\(secondDate)")
			let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: item.id))
			XCTAssertEqual(replacedAnotherVersion ? .full : ReplacedVersionProtection.none, cachedFile.protection, "\(secondDate)")
			XCTAssertEqual(replacedAnotherVersion ? downloadedContentHash : nil, cachedFile.contentHash, "\(secondDate)")
		}
	}

	/// An editor can hold the version of one name while the item goes on under another one.
	func testEvictedVersionCountsOnlyForDownloadsUnderItsName() throws {
		let item = try cacheItem(named: "Erh\u{F6}hung")
		let otherItem = TestItem(id: item.id, localURL: item.localURL.deletingLastPathComponent().appendingPathComponent("New Name"))
		let decomposedURL = item.localURL.deletingLastPathComponent().appendingPathComponent("Erho\u{308}hung")
		try write("Old", to: decomposedURL)
		try cache(TestItem(id: item.id, localURL: decomposedURL), cachingDate: Date(), lastModifiedDate: Date(timeIntervalSince1970: 1))
		try cachedFileManager.removeCachedFile(for: item.id)

		_ = try finishDownload(of: otherItem)
		XCTAssertEqual(false, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion)

		try cachedFileManager.removeCachedFile(for: item.id)
		_ = try finishDownload(of: item)
		XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion, "A save of the evicted version would replace the downloaded one")
	}

	/// After a rename, the first download under the new name takes the place of the version that an editor can still hold.
	func testFirstDownloadUnderANewNameRemembersTheReplacedVersion() throws {
		for (contentHash, wasProtected) in [("OLDER", false), (nil, false), (downloadedContentHash, false), (downloadedContentHash, true)] {
			let isMarked = contentHash != downloadedContentHash || wasProtected
			let item = try cacheItem()
			let oldURL = item.localURL.deletingLastPathComponent().appendingPathComponent("Old Name")
			try write("Old", to: oldURL)
			try inMemoryDB.write { db in
				try LocalCachedFileInfo(lastModifiedDate: cloudDate, correspondingItem: item.id, localLastModifiedDate: Date(), localURL: oldURL, contentHash: contentHash).insert(db)
			}
			if wasProtected {
				try inMemoryDB.setProtection(.weak(saveDeadline: Date(timeIntervalSince1970: 1)), ofFileAt: oldURL, ofItemWithID: item.id)
			}

			try assertPublished(finishDownload(of: item), of: item)

			XCTAssertEqual(isMarked ? .full : ReplacedVersionProtection.none, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.protection, "\(String(describing: contentHash)), protected: \(wasProtected)")
		}
	}

	func testFirstDownloadReplacesNothing() throws {
		let item = try cacheItem()

		_ = try finishDownload(of: item)

		XCTAssertEqual(false, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.replacedAnotherVersion)
	}

	func testFailedReplacementLeavesFileAndRowsAsTheyWere() throws {
		let item = try cacheItem(statusCode: .downloadError)
		try write("Old", to: item.localURL)
		let cachedDate = Date(timeIntervalSince1970: 1)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: cachedDate)
		try setImmutable(true, of: item.localURL)
		defer {
			try? setImmutable(false, of: item.localURL)
		}
		let taskRecord = DownloadTaskRecord(correspondingItem: item.id, localURL: item.localURL)

		XCTAssertThrowsError(try manager.finishDownload(taskRecord, downloadedFileURL: tmpDirURL.appendingPathComponent("Missing"), lastModifiedDate: cloudDate, contentHash: nil))

		XCTAssertEqual("Old", try String(contentsOf: item.localURL, encoding: .utf8))
		XCTAssertEqual(true, try FileManager.default.attributesOfItem(atPath: item.localURL.path)[.immutable] as? Bool, "The file could be edited without the full version")
		XCTAssertEqual(cachedDate, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.lastModifiedDate)
		XCTAssertEqual(.downloadError, try getRow(item).statusCode)
	}

	// MARK: - Finish First Download

	func testFirstDownloadCreatesTheFolderOfTheItem() throws {
		let item = try cacheItem()
		try FileManager.default.removeItem(at: item.localURL.deletingLastPathComponent())

		try assertPublished(finishDownload(of: item), of: item)
	}

	/// Nothing would ever remove the decrypted file.
	func testDownloadThatEndsAfterTheVaultWasRemovedLeavesNoFile() throws {
		let vaultURL = tmpDirURL.appendingPathComponent("Vault", isDirectory: true)
		let itemID = try cacheItem(statusCode: .downloadError).id
		let item = TestItem(id: itemID, localURL: vaultURL.appendingPathComponent("\(itemID)/File"))
		let cachedDate = Date(timeIntervalSince1970: 1)
		try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL, lastModifiedDate: cachedDate)

		XCTAssertThrowsError(try finishDownload(of: item)) { error in
			XCTAssertEqual(.fileNoSuchFile, (error as? CocoaError)?.code)
		}

		XCTAssertFalse(FileManager.default.fileExists(atPath: vaultURL.path))
		XCTAssertEqual(cachedDate, try cachedFileManager.getLocalCachedFileInfo(for: item.id)?.lastModifiedDate)
		XCTAssertEqual(.downloadError, try getRow(item).statusCode)
	}

	func testDownloadRemovesARecordWhoseFileIsGone() throws {
		let composedName = "Erh\u{F6}hung"
		let cachedNames = [nil, "Old Name", composedName, composedName.decomposedStringWithCanonicalMapping]
		for error in [NSFileProviderError(.noSuchItem) as NSError, nil] {
			for cachedName in cachedNames {
				let item = try cacheItem(named: composedName, statusCode: .uploadError)
				if let cachedName = cachedName {
					try cachedFileManager.cacheLocalFileInfo(for: item.id, localURL: item.localURL.deletingLastPathComponent().appendingPathComponent(cachedName), lastModifiedDate: nil)
				}
				try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: error)

				try assertPublished(finishDownload(of: item), of: item)
			}
		}
	}

	func testFirstDownloadKeepsTheFailedRecordOfAPlaceholder() throws {
		for code in [NSFileProviderError.filenameCollision, .serverUnreachable] {
			let item = try cacheItem(statusCode: .uploadError, isPlaceholderItem: true)
			try inMemoryDB.insertUploadTaskRecord(for: getRow(item), error: NSFileProviderError(code) as NSError)
			try inMemoryDB.write { db in
				_ = try UploadTaskRecord.filter(key: item.id).updateAll(db, UploadTaskRecord.Columns.baseContentHash.set(to: UploadTaskRecord.collidedContentHash))
			}

			let finishedDownload = try finishDownload(of: item)

			XCTAssertEqual(UploadTaskRecord.collidedContentHash, try uploadTaskManager.getTaskRecord(for: item.id)?.baseContentHash)
			XCTAssertEqual(.uploadError, finishedDownload.itemMetadata.statusCode, "A listing would leave the cloud's file out")
			XCTAssertEqual(true, try uploadTaskManager.getTaskRecord(for: item.id)?.failed(with: code), "A later attempt would forget which cloud file can be its own")
		}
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

		_ = try finishDownload(of: item)

		XCTAssertEqual(changedMetadata, try getRow(item))
	}

	func testFinishDownloadOfARemovedItemReturnsNil() throws {
		let taskRecord = DownloadTaskRecord(correspondingItem: 99, localURL: tmpDirURL.appendingPathComponent("File"))

		XCTAssertNil(try manager.finishDownload(taskRecord, downloadedFileURL: taskRecord.localURL, lastModifiedDate: nil, contentHash: nil))
	}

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

	/// Without a generation identifier, only the dates tell whether the file was edited.
	private func cache(_ item: TestItem, cachingDate: Date, lastModifiedDate: Date? = nil) throws {
		try inMemoryDB.write { db in
			try LocalCachedFileInfo(lastModifiedDate: lastModifiedDate, correspondingItem: item.id, localLastModifiedDate: cachingDate, localURL: item.localURL).save(db)
		}
	}

	private func write(_ content: String, to url: URL) throws {
		try Data(content.utf8).write(to: url)
	}

	private func getRow(_ item: TestItem) throws -> ItemMetadata {
		return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: item.id))
	}

	/// The item's cached file under another name than the item's own.
	@discardableResult
	private func cacheMainFile(named name: String, of item: TestItem, cachingDate: Date = Date(), contentHash: String? = nil) throws -> URL {
		let url = item.localURL.deletingLastPathComponent().appendingPathComponent(name)
		try write("Main", to: url)
		try cacheMainFile(at: url, ofItemWithID: item.id, cachingDate: cachingDate, contentHash: contentHash)
		return url
	}

	private func finishDownload(of item: TestItem) throws -> FinishedDownload {
		return try finishDownload(of: item, lastModifiedDate: cloudDate)
	}

	private func finishDownload(of item: TestItem, lastModifiedDate: Date?) throws -> FinishedDownload {
		let downloadedFileURL = tmpDirURL.appendingPathComponent(UUID().uuidString)
		try write("Downloaded", to: downloadedFileURL)
		let taskRecord = DownloadTaskRecord(correspondingItem: item.id, localURL: item.localURL)
		// Outside of `XCTUnwrap`, which records a thrown error as a failure.
		let finishedDownload = try manager.finishDownload(taskRecord, downloadedFileURL: downloadedFileURL, lastModifiedDate: lastModifiedDate, contentHash: downloadedContentHash)
		return try XCTUnwrap(finishedDownload)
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
		let createdTask = try manager.createTask(for: itemMetadata, localURL: localURL, onURLSessionTaskCreation: nil)
		XCTAssertEqual(cloudPath, createdTask.cloudPath)
		return createdTask
	}

	private func getTaskRecord(for id: Int64) throws -> DownloadTaskRecord {
		try inMemoryDB.read({ db in
			try DownloadTaskRecord.find(db, key: id)
		})
	}
}

private extension FinishedDownload {
	/// `nil` if the download gave way to an edit.
	var replacedAnotherVersion: Bool? {
		guard case let .published(replacedAnotherVersion) = outcome else {
			return nil
		}
		return replacedAnotherVersion
	}
}
