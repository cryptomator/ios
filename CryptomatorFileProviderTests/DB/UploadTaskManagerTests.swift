//
//  UploadTaskManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 07.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import FileProvider
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class UploadTaskManagerTests: CacheTestCase {
	var manager: UploadTaskDBManager!
	var itemMetadataManager: ItemMetadataDBManager!
	var cachedFileManager: CachedFileDBManager!
	private var localURL: URL!

	override func setUpWithError() throws {
		try super.setUpWithError()
		manager = UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
		itemMetadataManager = ItemMetadataDBManager(database: inMemoryDB)
		cachedFileManager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskManagerTests"), storageFolder: StorageFolder(url: tmpDirURL))
		localURL = tmpDirURL.appendingPathComponent("File")
		try Data("Content".utf8).write(to: localURL)
	}

	func testCachedAndFetchEntry() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		guard let fetchedUploadTask = try manager.getTaskRecord(for: XCTUnwrap(itemMetadata.id)) else {
			XCTFail("UploadTask not found")
			return
		}
		XCTAssertEqual(itemMetadata.id, fetchedUploadTask.correspondingItem)
		XCTAssertNil(fetchedUploadTask.lastFailedUploadDate)
		XCTAssertNil(fetchedUploadTask.uploadErrorCode)
		XCTAssertNil(fetchedUploadTask.uploadErrorDomain)
	}

	func testDeleteCascadeWorks() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		let taskBeforeRemoval = try manager.getTaskRecord(for: XCTUnwrap(itemMetadata.id))
		XCTAssertNotNil(taskBeforeRemoval)
		let itemManager = ItemMetadataDBManager(database: inMemoryDB)
		try itemManager.removeItemMetadata(with: XCTUnwrap(itemMetadata.id))
		let taskAfterRemoval = try manager.getTaskRecord(for: XCTUnwrap(itemMetadata.id))
		XCTAssertNil(taskAfterRemoval)
	}

	func testGetCorrespondingTaskRecords() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let savedTask = try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		let ids = try [XCTUnwrap(itemMetadata.id) + 1, XCTUnwrap(itemMetadata.id), XCTUnwrap(itemMetadata.id) - 1]
		let tasks = try manager.getCorrespondingTaskRecords(ids: ids)
		XCTAssertEqual(3, tasks.count)
		XCTAssertNil(tasks[0])
		XCTAssertNil(tasks[2])
		XCTAssertEqual(savedTask.correspondingItem, tasks[1]?.correspondingItem)
	}

	func testGetTask() throws {
		let cloudPath = CloudPath("/Test")
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let taskRecord = try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		let fetchedTask = try manager.getTask(for: taskRecord, onURLSessionTaskCreation: nil)
		XCTAssertEqual(itemMetadata, fetchedTask.itemMetadata)
		XCTAssertEqual(itemMetadata.id, fetchedTask.taskRecord.correspondingItem)
		XCTAssertEqual(cloudPath, fetchedTask.cloudPath)
	}

	func testGetTaskResolvesCloudPathAfterLocalMoveOfItem() throws {
		let folderMetadata = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata([folderMetadata, itemMetadata])
		let taskRecord = try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		itemMetadata.name = "RenamedTest"
		itemMetadata.parentID = try XCTUnwrap(folderMetadata.id)
		try inMemoryDB.update(itemMetadata)
		let fetchedTask = try manager.getTask(for: taskRecord, onURLSessionTaskCreation: nil)
		XCTAssertEqual(CloudPath("/Folder/RenamedTest"), fetchedTask.cloudPath)
	}

	// MARK: - getRetryableUploadTaskRecords

	func testGetRetryableUploadTaskRecordsReturnsServerUnreachable() throws {
		try createTaskRecordWithError(domain: NSFileProviderErrorDomain, code: NSFileProviderError(.serverUnreachable).errorCode)
		let retryable = try manager.getRetryableUploadTaskRecords()
		XCTAssertEqual(1, retryable.count)
	}

	func testGetRetryableUploadTaskRecordsExcludesOtherErrorCodes() throws {
		try createTaskRecordWithError(domain: NSFileProviderErrorDomain, code: NSFileProviderError(.noSuchItem).errorCode)
		try createTaskRecordWithError(domain: "com.example.test", code: NSFileProviderError(.serverUnreachable).errorCode)
		let retryable = try manager.getRetryableUploadTaskRecords()
		XCTAssertEqual(0, retryable.count)
	}

	func testGetRetryableUploadTaskRecordsExcludesNilErrorTasks() throws {
		let itemMetadata = ItemMetadata(name: "ActiveUpload", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		let retryable = try manager.getRetryableUploadTaskRecords()
		XCTAssertEqual(0, retryable.count)
	}

	// MARK: - Attempts

	func testRegisterUploadReplacesTheFailedAttempt() throws {
		let id = try cacheFile()
		let firstRecord = try register(id).taskRecord
		_ = try manager.recordFailure(of: firstRecord, error: uploadError, finishedTransfer: nil)

		let upload = try register(id)

		XCTAssertNotNil(upload.taskRecord.attemptID)
		XCTAssertNotEqual(firstRecord.attemptID, upload.taskRecord.attemptID)
		XCTAssertEqual(.isUploading, upload.itemMetadata.statusCode)
		XCTAssertEqual(try getRow(id), upload.itemMetadata)
		let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
		XCTAssertEqual(upload.taskRecord.attemptID, storedRecord.attemptID)
		XCTAssertNil(storedRecord.uploadErrorCode)
		XCTAssertEqual(localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
	}

	func testRestartStartsANewAttemptWithTheCachedFileThatIsCurrent() throws {
		let id = try cacheFile()
		let failedRecord = try register(id).taskRecord
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, finishedTransfer: nil)
		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))

		let upload = try XCTUnwrap(manager.restartUpload(forItemWithID: id))

		XCTAssertNotNil(upload.taskRecord.attemptID)
		XCTAssertNotEqual(failedRecord.attemptID, upload.taskRecord.attemptID)
		XCTAssertEqual(.isUploading, upload.itemMetadata.statusCode)
		XCTAssertEqual(try getRow(id), upload.itemMetadata)
		XCTAssertNil(try XCTUnwrap(manager.getTaskRecord(for: id)).uploadErrorCode)
		let restartedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))
		XCTAssertEqual(localURL, restartedFile.localURL)
		XCTAssertEqual(cachedFile.localLastModifiedDate, restartedFile.localLastModifiedDate, "Moved the date that tells an unreported save under another name from the uploaded version")
	}

	/// A save that the maintenance mode refused leaves its item marked as uploading, but without a record.
	func testRestartCoversASaveThatCouldNotBeRegistered() throws {
		let id = try cacheFile(statusCode: .isUploading)
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
		try localURL.saveEdit()
		XCTAssertNotNil(try cachedFileManager.getLocalCachedFileInfo(for: id)?.unreportedEditDate(ofFileAt: localURL))

		XCTAssertNotNil(try manager.restartUpload(forItemWithID: id))

		XCTAssertNil(try cachedFileManager.getLocalCachedFileInfo(for: id)?.unreportedEditDate(ofFileAt: localURL), "The uploaded save would later count as an edit")
	}

	/// As long as the mapping exists, the entry can't get an identifier.
	func testRestartedSaveOfAMappedFileIsNotFoundAgainAfterItsUpload() throws {
		for hasRecord in [false, true] {
			let id = try cacheFile()
			try cacheMainFile(at: localURL, ofItemWithID: id, contentHash: localURL.computeContentHash())
			if hasRecord {
				try inMemoryDB.insertUploadTaskRecord(for: getRow(id), error: uploadError)
			}
			let mapping = try WritableMapping(of: localURL)
			mapping.write("Mapped!")
			XCTAssertNil(try localURL.generationIdentifier(), "The mapping has to hide the identifier")
			XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits(), "Record: \(hasRecord)")

			let upload = try XCTUnwrap(manager.restartUpload(forItemWithID: id), "Record: \(hasRecord)")
			_ = try manager.finishUpload(of: upload.taskRecord, transfer: transfer(contentHash: localURL.computeContentHash()))

			XCTAssertEqual([], try manager.getIDsOfItemsWithUnreportedEdits(), "Record: \(hasRecord)")
			mapping.unmap()
			try removeItem(id)
			try Data("Content".utf8).write(to: localURL)
		}
	}

	func testSaveWithARestoredDateIsFoundAfterTheUploadOfAMappedFile() throws {
		try assertSaveWithARestoredDateIsFoundAfterTheUploadOfAMappedFile { try self.register($0) }
	}

	func testSaveWithARestoredDateIsFoundAfterTheRestartedUploadOfAMappedFile() throws {
		try assertSaveWithARestoredDateIsFoundAfterTheUploadOfAMappedFile { id in
			// Without a record, the restart registers the save like a reported one.
			try self.inMemoryDB.insertUploadTaskRecord(for: self.getRow(id), error: self.uploadError)
			return try XCTUnwrap(self.manager.restartUpload(forItemWithID: id))
		}
	}

	func testSaveWithARestoredDateIsFoundAfterTheUploadOfAMappedFileThatCouldNotBeRegistered() throws {
		try assertSaveWithARestoredDateIsFoundAfterTheUploadOfAMappedFile(hasEntry: false) { id in
			_ = try self.manager.recordFailure(forItemWithID: id, savedFileURL: self.localURL, error: self.uploadError)
			return try XCTUnwrap(self.manager.restartUpload(forItemWithID: id))
		}
	}

	private func assertSaveWithARestoredDateIsFoundAfterTheUploadOfAMappedFile(hasEntry: Bool = true, file: StaticString = #filePath, line: UInt = #line, _ register: (Int64) throws -> RegisteredUpload) throws {
		let id = try cacheFile()
		if hasEntry {
			try cacheMainFile(at: localURL, ofItemWithID: id, contentHash: localURL.computeContentHash())
		}
		let mapping = try WritableMapping(of: localURL)
		mapping.write("Mapped!")
		let taskRecord = try register(id).taskRecord
		_ = try manager.finishUpload(of: taskRecord, transfer: transfer(contentHash: localURL.computeContentHash()))
		mapping.unmap()
		XCTAssertEqual([], try manager.getIDsOfItemsWithUnreportedEdits(), file: file, line: line)

		try localURL.saveEdit()
		try setModificationDate(Date(timeIntervalSinceNow: -60), of: localURL)

		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits(), "The save would never be uploaded", file: file, line: line)
	}

	/// A second upload would find the file mapped and dated in the future again, and so would every later one.
	func testMappedFileWithADateInTheFutureIsUploadedOnlyOnce() throws {
		let id = try cacheFile()
		try cacheMainFile(at: localURL, ofItemWithID: id, contentHash: localURL.computeContentHash())
		let mapping = try WritableMapping(of: localURL)
		defer { mapping.unmap() }
		mapping.write("Mapped!")
		try setModificationDate(Date(timeIntervalSinceNow: 3600), of: localURL)

		let taskRecord = try register(id).taskRecord
		_ = try manager.finishUpload(of: taskRecord, transfer: transfer(contentHash: localURL.computeContentHash()))

		XCTAssertNil(try manager.registerWaitingEdit(forItemWithID: id))
	}

	func testSaveDuringARestartStillCountsAsUnreported() throws {
		let id = try cacheFile()
		_ = try registerAndFinish(id)
		try localURL.saveEdit()
		try inMemoryDB.write { [localURL] db in
			db.add(function: DatabaseFunction("saveFile", argumentCount: 0) { _ in
				try localURL?.saveEdit("Later edit")
				return nil
			})
			try db.execute(sql: "CREATE TRIGGER saveDuringTheRestart AFTER INSERT ON uploadTasks BEGIN SELECT saveFile(); END")
		}

		XCTAssertNotNil(try manager.restartUpload(forItemWithID: id))

		XCTAssertEqual("Later edit", try String(contentsOf: localURL, encoding: .utf8))
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits())
	}

	func testRestartReturnsNilWhenNothingIsLeftToRetry() throws {
		XCTAssertNil(try manager.restartUpload(forItemWithID: 99), "Restarted an item without a row")
		let id = try cacheFile(statusCode: .isUploading)
		XCTAssertNil(try manager.restartUpload(forItemWithID: id), "Restarted an item without a cached file")
		let finishedRecord = try registerAndFinish(id, uploadedSize: 8)
		XCTAssertNil(try manager.restartUpload(forItemWithID: id), "Restarted a finished upload")
		XCTAssertNil(try manager.restartUpload(of: finishedRecord), "Restarted a finished attempt")

		XCTAssertNil(try manager.getTaskRecord(for: id))
		XCTAssertEqual(.isUploaded, try getRow(id).statusCode)
	}

	/// The move marks its item as uploading, and the cached file can be older than the cloud's.
	func testRestartOfAnItemThatOnlyMovesReturnsNil() throws {
		let id = try cacheFile()
		_ = try registerAndFinish(id, uploadedSize: 8)
		try move(id)

		XCTAssertNil(try manager.restartUpload(forItemWithID: id), "The outdated file would take the place of a newer cloud version, which would become the copy")

		XCTAssertNil(try manager.getTaskRecord(for: id))
	}

	func testRestartCoversAFailedUploadOfAMovingItem() throws {
		let id = try cacheFile()
		let failedRecord = try register(id).taskRecord
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, finishedTransfer: nil)
		try move(id)

		XCTAssertNotNil(try manager.restartUpload(forItemWithID: id))
	}

	func testRestartCoversAnUnregisteredSaveOfAMovingItem() throws {
		let id = try cacheFile()
		_ = try registerAndFinish(id)
		try localURL.saveEdit()
		try move(id)

		XCTAssertNotNil(try manager.restartUpload(forItemWithID: id))
	}

	private func move(_ id: Int64) throws {
		let itemMetadata = try getRow(id)
		let newName = "Moved \(itemMetadata.name)"
		_ = try ReparentTaskDBManager(database: inMemoryDB).admitMove(itemMetadata, sourceCloudPath: CloudPath("/\(itemMetadata.name)"), targetCloudPath: CloudPath("/\(newName)"), newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newName: newName)
		XCTAssertEqual(.isUploading, try getRow(id).statusCode)
	}

	/// Older versions marked an item as uploaded after a download even if a save had registered meanwhile.
	func testRestartCoversAnUploadHiddenUnderTheStatusOfAFinishedOne() throws {
		let id = try cacheFile(statusCode: .isUploaded)
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
		let hiddenRecord = try inMemoryDB.insertUploadTaskRecord(for: getRow(id), attemptID: nil)

		let upload = try XCTUnwrap(manager.restartUpload(of: hiddenRecord), "The save would never be uploaded")

		XCTAssertNotNil(upload.taskRecord.attemptID)
		XCTAssertEqual(.isUploading, try getRow(id).statusCode)
	}

	func testRestartOfAnAttemptThatASaveReplacedReturnsNil() throws {
		let id = try cacheFile()
		let earlierRecord = try register(id).taskRecord
		let save = try register(id)

		XCTAssertNil(try manager.restartUpload(of: earlierRecord))

		XCTAssertEqual(save.taskRecord.attemptID, try manager.getTaskRecord(for: id)?.attemptID)
	}

	func testClaimClearsTheErrorOfTheAttemptButKeepsItsID() throws {
		let id = try cacheFile()
		let registeredRecord = try register(id).taskRecord
		_ = try manager.recordFailure(of: registeredRecord, error: uploadError, finishedTransfer: nil)

		let claimedUpload = try XCTUnwrap(manager.claimUpload(forItemWithID: registeredRecord.correspondingItem))

		XCTAssertEqual(registeredRecord.attemptID, claimedUpload.taskRecord.attemptID)
		XCTAssertNil(try XCTUnwrap(manager.getTaskRecord(for: id)).uploadErrorCode)
		XCTAssertEqual(.isUploading, claimedUpload.itemMetadata.statusCode)
		XCTAssertEqual(.isUploading, try getRow(id).statusCode)
	}

	func testFinishUploadStoresTheCloudColumnsAndReleasesTheAttempt() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		_ = try register(id)
		let cachingDate = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id)).localLastModifiedDate
		let taskRecord = try claim(id)
		try localURL.saveEdit()

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, transfer: transfer()))

		XCTAssertEqual(try getRow(id), itemMetadata)
		XCTAssertEqual(.isUploaded, itemMetadata.statusCode)
		XCTAssertFalse(itemMetadata.isPlaceholderItem)
		XCTAssertEqual(7, itemMetadata.size)
		XCTAssertEqual(cloudDate, itemMetadata.lastModifiedDate)
		XCTAssertNil(try manager.getTaskRecord(for: id))
		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))
		XCTAssertEqual(cloudDate, cachedFile.lastModifiedDate)
		XCTAssertEqual(cachingDate, cachedFile.localLastModifiedDate, "Moved the date that tells an unreported save from the uploaded version")
		XCTAssertNotNil(try cachedFile.unreportedEditDate(ofFileAt: localURL), "Took the save for the uploaded version")
	}

	func testFinishUploadWithDifferentSizeKeepsTheCachedFileAsOutdated() throws {
		let id = try cacheFile()
		_ = try register(id)
		let taskRecord = try claim(id)

		_ = try manager.finishUpload(of: taskRecord, transfer: transfer(cloudSize: 8))

		XCTAssertEqual(.isUploaded, try getRow(id).statusCode)
		XCTAssertNil(try manager.getTaskRecord(for: id))
		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))
		XCTAssertNil(cachedFile.lastModifiedDate)
		XCTAssertEqual(uploadedContentHash, cachedFile.contentHash, "The sent bytes are known whatever the cloud reports")
		XCTAssert(FileManager.default.fileExists(atPath: localURL.path))
	}

	func testSaveDuringTheUploadSurvivesItsSuccess() throws {
		try assertSaveSurvives { try self.manager.finishUpload(of: $0, transfer: self.transfer()) }
	}

	func testSaveDuringTheUploadSurvivesASizeMismatch() throws {
		try assertSaveSurvives { try self.manager.finishUpload(of: $0, transfer: self.transfer(cloudSize: 8)) }
	}

	func testSaveDuringTheUploadSurvivesItsFailure() throws {
		try assertSaveSurvives { try self.manager.recordFailure(of: $0, error: self.uploadError, finishedTransfer: nil) }
	}

	private func assertSaveSurvives(_ endOfEarlierUpload: (UploadTaskRecord) throws -> ItemMetadata?, file: StaticString = #filePath, line: UInt = #line) throws {
		let id = try cacheFile()
		_ = try register(id)
		let earlierRecord = try claim(id)
		let saveDate = Date(timeIntervalSince1970: 2)
		let save = try register(id, lastModifiedDate: saveDate)

		let itemMetadata = try XCTUnwrap(endOfEarlierUpload(earlierRecord), file: file, line: line)

		XCTAssertEqual(.isUploading, itemMetadata.statusCode, file: file, line: line)
		XCTAssertEqual(try getRow(id), itemMetadata, file: file, line: line)
		let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: id), "Removed the save's record", file: file, line: line)
		XCTAssertEqual(save.taskRecord.attemptID, storedRecord.attemptID, file: file, line: line)
		XCTAssertNil(storedRecord.uploadErrorCode, file: file, line: line)
		XCTAssertEqual(saveDate, try cachedFileManager.getLocalCachedFileInfo(for: id)?.lastModifiedDate, file: file, line: line)
		XCTAssert(FileManager.default.fileExists(atPath: localURL.path), file: file, line: line)
	}

	func testFailedRegistrationDuringTheUploadKeepsItsErrorAfterTheUploadSucceeds() throws {
		let id = try cacheFile()
		_ = try register(id)
		let taskRecord = try claim(id)
		_ = try manager.recordFailure(forItemWithID: id, savedFileURL: nil, error: NSFileProviderError(.noSuchItem) as NSError)

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, transfer: transfer()))

		XCTAssertEqual(.uploadError, itemMetadata.statusCode)
		XCTAssertEqual(true, try manager.getTaskRecord(for: id)?.failed(with: .noSuchItem))
	}

	func testFailureWithoutAttemptCreatesARecordWhenThereIsNone() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)

		XCTAssertEqual(.uploadError, try manager.recordFailure(forItemWithID: id, savedFileURL: nil, error: uploadError)?.statusCode)

		let taskRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
		XCTAssert(taskRecord.failed(with: .serverUnreachable))
		XCTAssertNotNil(taskRecord.attemptID)
	}

	func testClaimThatFailsOutsideMaintenanceModeThrows() throws {
		let id = try cacheFile()
		let failedRecord = try register(id).taskRecord
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, finishedTransfer: nil)
		try inMemoryDB.write { db in
			try db.execute(sql: "CREATE TRIGGER refuseInsert BEFORE INSERT ON uploadTasks BEGIN SELECT RAISE(ABORT, 'Disk full'); END")
		}

		XCTAssertThrowsError(try manager.claimUpload(forItemWithID: failedRecord.correspondingItem), "The edit would count as uploaded")
	}

	/// Files reports the unreported edit later, or the next unlock finds it. Sent without being registered, it would be sent again then.
	func testClaimWithoutARecordReturnsNil() throws {
		XCTAssertNil(try manager.claimUpload(forItemWithID: 99), "Claimed an item without a row")
		let id = try cacheFile()
		let finishedRecord = try registerAndFinish(id)
		try localURL.saveEdit()

		XCTAssertNil(try manager.claimUpload(forItemWithID: finishedRecord.correspondingItem))

		XCTAssertNil(try manager.getTaskRecord(for: id))
		XCTAssertEqual(.isUploaded, try getRow(id).statusCode)
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits())
	}

	func testSuccessWhoseRecordIsGoneStillStoresTheCloudColumns() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		_ = try register(id)
		let taskRecord = try claim(id)
		try manager.removeTaskRecord(for: id)

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, transfer: transfer()))

		XCTAssertFalse(itemMetadata.isPlaceholderItem)
		XCTAssertEqual(7, itemMetadata.size)
		XCTAssertEqual(.isUploaded, itemMetadata.statusCode)
		XCTAssertEqual(cloudDate, try cachedFileManager.getLocalCachedFileInfo(for: id)?.lastModifiedDate)
	}

	func testFailureWhoseRecordIsGoneRecordsNothing() throws {
		let id = try cacheFile()
		_ = try register(id)
		let taskRecord = try claim(id)
		_ = try manager.finishUpload(of: taskRecord, transfer: transfer())

		XCTAssertEqual(.isUploaded, try manager.recordFailure(of: taskRecord, error: uploadError, finishedTransfer: nil)?.statusCode)

		XCTAssertNil(try manager.getTaskRecord(for: id))
	}

	func testFailedBookkeepingLetsTheNewerSaveReplaceTheUploadedFile() throws {
		for isPlaceholderItem in [true, false] {
			let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: isPlaceholderItem)
			_ = try register(id)
			let earlierRecord = try claim(id)
			let save = try register(id)

			_ = try manager.recordFailure(of: earlierRecord, error: uploadError, finishedTransfer: transfer())

			let claimedUpload = try XCTUnwrap(manager.claimUpload(forItemWithID: save.taskRecord.correspondingItem))
			XCTAssertEqual(save.taskRecord.attemptID, claimedUpload.taskRecord.attemptID)
			XCTAssertFalse(claimedUpload.itemMetadata.isPlaceholderItem, "The save's upload would collide with the item's own cloud file")
			try assertBasedOnCachedVersion(claimedUpload.taskRecord, "The save's upload would keep the item's own version as a copy")
			try removeItem(id)
		}
	}

	func testFailedBookkeepingMakesTheUploadedFileTheBaseOfTheRetry() throws {
		let id = try cacheFile()
		let taskRecord = try register(id).taskRecord

		_ = try manager.recordFailure(of: taskRecord, error: uploadError, finishedTransfer: transfer())

		XCTAssertEqual(true, try manager.getTaskRecord(for: id)?.failed(with: .serverUnreachable))
		try assertBasedOnCachedVersion(XCTUnwrap(manager.getTaskRecord(for: id)))
	}

	func testChangesMadeDuringTheUploadSurviveItsSuccess() throws {
		try assertChangesSurvive { try self.manager.finishUpload(of: $0, transfer: self.transfer()) }
	}

	func testChangesMadeDuringTheUploadSurviveItsFailure() throws {
		try assertChangesSurvive { try self.manager.recordFailure(of: $0, error: self.uploadError, finishedTransfer: self.transfer()) }
	}

	private func assertChangesSurvive(_ endOfUpload: (UploadTaskRecord) throws -> ItemMetadata?, file: StaticString = #filePath, line: UInt = #line) throws {
		let id = try cacheFile()
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		_ = try register(id)
		let taskRecord = try claim(id)
		let changedMetadata = try getRow(id)
		changedMetadata.name = "Renamed"
		changedMetadata.parentID = try XCTUnwrap(folder.id)
		changedMetadata.tagData = Data("Tag".utf8)
		changedMetadata.favoriteRank = 7
		changedMetadata.lastEnumeratedAt = Date(timeIntervalSince1970: 3)
		try inMemoryDB.update(changedMetadata)

		_ = try endOfUpload(taskRecord)

		let itemMetadata = try getRow(id)
		XCTAssertEqual("Renamed", itemMetadata.name, file: file, line: line)
		XCTAssertEqual(folder.id, itemMetadata.parentID, file: file, line: line)
		XCTAssertEqual(Data("Tag".utf8), itemMetadata.tagData, file: file, line: line)
		XCTAssertEqual(7, itemMetadata.favoriteRank, file: file, line: line)
		XCTAssertEqual(Date(timeIntervalSince1970: 3), itemMetadata.lastEnumeratedAt, file: file, line: line)
	}

	func testMaintenanceModeRefusesRegistrationsAndClaims() throws {
		let failedID = try cacheFile()
		let failedRecord = try register(failedID).taskRecord
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, finishedTransfer: nil)
		let activeMetadata = try insertItem(named: "Active", type: .file)
		let activeRecord = try inMemoryDB.insertUploadTaskRecord(for: activeMetadata)
		try MaintenanceDBManager(database: inMemoryDB).enableMaintenanceMode(operationID: "Test", requiring: .none) {}

		XCTAssertThrowsError(try register(failedID))
		XCTAssertThrowsError(try manager.restartUpload(forItemWithID: failedID))
		XCTAssertNil(try manager.claimUpload(forItemWithID: failedRecord.correspondingItem))
		XCTAssertNil(try manager.claimUpload(forItemWithID: activeRecord.correspondingItem), "The upload would send to a vault that is being changed")

		let storedActiveRecord = try XCTUnwrap(manager.getTaskRecord(for: activeRecord.correspondingItem))
		XCTAssertEqual(activeRecord.attemptID, storedActiveRecord.attemptID)
		XCTAssertNil(storedActiveRecord.uploadErrorCode, "The next unlock wouldn't send the upload")
		XCTAssertEqual(activeMetadata, try getRow(activeRecord.correspondingItem))
		let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: failedID))
		XCTAssert(storedRecord.failed(with: .serverUnreachable))
		XCTAssertEqual(failedRecord.attemptID, storedRecord.attemptID)
		XCTAssertEqual(.uploadError, try getRow(failedID).statusCode)
	}

	func testRecordFromBeforeAttemptIDsStaysRetryableAfterTheMigration() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
		let id = try database.write { db in
			let id = try db.insertItemMetadataAtV5(name: "File", type: .file, statusCode: .uploadError)
			try db.execute(sql: "INSERT INTO uploadTasks (correspondingItem, lastFailedUploadDate, uploadErrorCode, uploadErrorDomain, uploadStartedAt) VALUES (?, ?, ?, ?, ?)", arguments: [id, Date(), uploadError.code, uploadError.domain, Date()])
			return id
		}

		try DatabaseHelper.migrate(database)

		let manager = UploadTaskDBManager(database: database, itemMetadataManager: ItemMetadataDBManager(database: database))
		let migratedRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
		XCTAssertNil(migratedRecord.attemptID)
		XCTAssertNil(migratedRecord.baseCloudDate)
		XCTAssertNil(migratedRecord.baseContentHash)
		XCTAssertEqual([id], try manager.getRetryableUploadTaskRecords().map(\.correspondingItem))
		XCTAssertEqual(.uploadError, try manager.recordFailure(of: migratedRecord, error: uploadError, finishedTransfer: nil)?.statusCode)
		try CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskManagerTests"), storageFolder: StorageFolder(url: tmpDirURL)).cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
		let retriedUpload = try XCTUnwrap(manager.restartUpload(of: migratedRecord))
		XCTAssertNotNil(retriedUpload.taskRecord.attemptID)
		XCTAssertNil(retriedUpload.taskRecord.baseCloudDate)
		XCTAssertEqual(.isUploading, retriedUpload.itemMetadata.statusCode)
	}

	func testMigrationMakesOnlyCollisionFailedFilesPlaceholders() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
		let collision = NSFileProviderError(.filenameCollision) as NSError
		let collidedFile = try insertLegacyItem(type: .file, error: collision, isMaybeOutdated: true, in: database)
		let unreachableFile = try insertLegacyItem(type: .file, error: uploadError, in: database)
		// Has the code of a name collision in another domain.
		let timedOutFile = try insertLegacyItem(type: .file, error: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut), in: database)
		let activeFile = try insertLegacyItem(type: .file, error: nil, in: database)
		let collidedFolder = try insertLegacyItem(type: .folder, error: collision, in: database)
		let unreachableFolder = try insertLegacyItem(type: .folder, error: uploadError, in: database)
		let activeFolder = try insertLegacyItem(type: .folder, error: nil, in: database)

		try DatabaseHelper.migrate(database)

		func getState(of id: Int64) throws -> (row: ItemMetadata, record: UploadTaskRecord) {
			return try database.read { db in
				try (XCTUnwrap(ItemMetadata.fetchOne(db, key: id)), XCTUnwrap(UploadTaskRecord.fetchOne(db, key: id)))
			}
		}
		let collided = try getState(of: collidedFile)
		XCTAssert(collided.row.isPlaceholderItem)
		XCTAssertFalse(collided.row.isMaybeOutdated, "The next listing would remove the only copy of the import")
		XCTAssertEqual(.uploadError, collided.row.statusCode)
		XCTAssertEqual("", collided.record.baseContentHash)
		for id in [unreachableFile, timedOutFile, activeFile, collidedFolder, unreachableFolder] {
			let state = try getState(of: id)
			XCTAssertFalse(state.row.isPlaceholderItem)
			XCTAssertEqual(.isUploading, state.row.statusCode)
			XCTAssertNil(state.record.baseContentHash)
		}
		let active = try getState(of: activeFolder)
		XCTAssert(active.record.failed(with: .noSuchItem))
		XCTAssertEqual(.isUploaded, active.row.statusCode, "Files would show Waiting forever")
		let manager = UploadTaskDBManager(database: database, itemMetadataManager: ItemMetadataDBManager(database: database))
		XCTAssertEqual([activeFile], try manager.getActiveUploadTaskRecords().map(\.correspondingItem), "The interrupted upload would never resume")
		try manager.removeTaskRecord(for: activeFile)
		XCTAssertNoThrow(try MaintenanceDBManager(database: database).enableMaintenanceMode())
	}

	private func insertLegacyItem(type: CloudItemType, error: NSError?, isMaybeOutdated: Bool = false, in database: DatabaseQueue) throws -> Int64 {
		return try database.write { db in
			let id = try db.insertItemMetadataAtV5(name: UUID().uuidString, type: type, statusCode: .isUploading, isMaybeOutdated: isMaybeOutdated)
			try db.execute(sql: "INSERT INTO uploadTasks (correspondingItem, lastFailedUploadDate, uploadErrorCode, uploadErrorDomain) VALUES (?, ?, ?, ?)", arguments: [id, error.map { _ in Date() }, error?.code, error?.domain])
			return id
		}
	}

	/// Earlier versions could turn a file with an upload into a folder.
	func testRestartOfAFolderReturnsNil() throws {
		let folder = ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(folder)
		let id = try XCTUnwrap(folder.id)
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
		try localURL.saveEdit()
		let taskRecord = try inMemoryDB.insertUploadTaskRecord(for: folder, error: uploadError)

		XCTAssertNil(try manager.restartUpload(forItemWithID: id))
		XCTAssertNil(try manager.restartUpload(of: taskRecord))

		XCTAssertEqual(uploadError.code, try manager.getTaskRecord(for: id)?.uploadErrorCode)
	}

	// MARK: - Ownership of the Cloud File

	func testRecordedCollisionMakesAFileAPlaceholder() throws {
		let collision = NSFileProviderError(.filenameCollision) as NSError
		let failures: [(String, (Int64, UploadTaskRecord) throws -> ItemMetadata?)] = [
			("of the attempt", { try self.manager.recordFailure(of: $1, error: collision, finishedTransfer: nil) }),
			("without an attempt", { id, _ in try self.manager.recordFailure(forItemWithID: id, savedFileURL: nil, error: collision) })
		]
		for (description, recordFailure) in failures {
			let id = try cacheFile()
			try cacheVersion(ofFileWithID: id)
			let taskRecord = try register(id).taskRecord
			try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

			let itemMetadata = try recordFailure(id, taskRecord)

			let row = try getRow(id)
			XCTAssertEqual(row, itemMetadata, description)
			XCTAssert(row.isPlaceholderItem, description)
			XCTAssertFalse(row.isMaybeOutdated, description)
			XCTAssertEqual(.uploadError, row.statusCode, description)
			XCTAssertEqual("", try manager.getTaskRecord(for: id)?.baseContentHash, description)
			try removeItem(id)
		}
	}

	func testCollisionOfAReplacedAttemptChangesNothing() throws {
		let id = try cacheFile()
		let earlierRecord = try register(id).taskRecord
		_ = try register(id)

		_ = try manager.recordFailure(of: earlierRecord, error: NSFileProviderError(.filenameCollision) as NSError, finishedTransfer: nil)

		XCTAssertFalse(try getRow(id).isPlaceholderItem)
		XCTAssertNil(try manager.getTaskRecord(for: id)?.uploadErrorCode)
	}

	func testHashStoreNeedsTheCurrentAttemptAndTheExpectedHash() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		let earlierRecord = try register(id).taskRecord
		let taskRecord = try register(id).taskRecord

		XCTAssertFalse(try manager.storeSentContentHash("A", replacing: nil, for: earlierRecord))
		XCTAssertFalse(try manager.storeSentContentHash("A", replacing: "B", for: taskRecord))
		XCTAssertNil(try manager.getTaskRecord(for: id)?.baseContentHash)

		XCTAssert(try manager.storeSentContentHash("A", replacing: nil, for: taskRecord))
		XCTAssertEqual("A", try manager.getTaskRecord(for: id)?.baseContentHash)
	}

	func testNameOfAMovingItemIsComparedWhereItsMoveStarts() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let itemMetadata = try insertItem(named: "Source", type: .file, isPlaceholderItem: true)
		let id = try XCTUnwrap(itemMetadata.id)
		_ = try insertItem(named: "Target", type: .file)
		_ = try ReparentTaskDBManager(database: inMemoryDB).admitMove(itemMetadata, sourceCloudPath: CloudPath("/Source"), targetCloudPath: CloudPath("/Target"), newParentID: rootID, newName: "Target")
		XCTAssertFalse(try manager.isNameHeldByAnotherItem(forItemWithID: id))

		_ = try insertItem(named: "Source", type: .file)

		XCTAssert(try manager.isNameHeldByAnotherItem(forItemWithID: id))
	}

	func testNameIsHeldByEveryItemThatHasOrHadItInTheCloud() throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		let composedName = "Erh\u{F6}hung"
		let holders: [(String, (String) throws -> Void)] = [
			("file", { _ = try self.insertItem(named: $0, type: .file) }),
			("folder", { _ = try self.insertItem(named: $0, type: .folder) }),
			("item being deleted", { name in
				let itemMetadata = try self.insertItem(named: name, type: .file)
				_ = try self.createDeletionTaskManager().createTask(for: itemMetadata, cloudPath: CloudPath("/\(name)"))
			}),
			("item moving away", { name in
				let itemMetadata = try self.insertItem(named: name, type: .file)
				_ = try ReparentTaskDBManager(database: self.inMemoryDB).admitMove(itemMetadata, sourceCloudPath: CloudPath("/\(name)"), targetCloudPath: CloudPath("/Target"), newParentID: rootID, newName: "Target")
			})
		]
		for (description, addHolder) in holders {
			for name in [composedName, composedName.decomposedStringWithCanonicalMapping] {
				let itemMetadata = try insertItem(named: composedName, type: .file, isPlaceholderItem: true)
				let id = try XCTUnwrap(itemMetadata.id)
				_ = try insertItem(named: composedName, type: .file, isPlaceholderItem: true)
				_ = try insertItem(named: "Other", type: .file)
				XCTAssertFalse(try manager.isNameHeldByAnotherItem(forItemWithID: id), description)

				try addHolder(name)

				XCTAssert(try manager.isNameHeldByAnotherItem(forItemWithID: id), description)
				_ = try inMemoryDB.write { db in
					try ItemMetadata.filter(ItemMetadata.Columns.id != rootID).deleteAll(db)
				}
			}
		}
	}

	func testAdoptionMakesTheCloudFileTheBaseOfTheAttempt() throws {
		let (id, taskRecord) = try registerSentImport()

		guard case .adopted = try manager.adoptCloudFile(for: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 7), contentHash: uploadedContentHash) else {
			return XCTFail("Refused the item's own file")
		}

		XCTAssertFalse(try getRow(id).isPlaceholderItem)
		try assertBasedOnCachedVersion(XCTUnwrap(manager.getTaskRecord(for: id)))
	}

	func testAdoptionIsRefusedOnceSomethingSpeaksAgainstIt() throws {
		let refusals: [(CloudFileAdoption, (Int64) throws -> Void)] = [
			(.attemptIsNoLongerCurrent, { _ = try self.register($0) }),
			(.nameIsTaken, { _ in _ = try self.insertItem(named: "File", type: .folder) }),
			(.heldBack, { id in _ = try self.createDeletionTaskManager().createTask(for: self.getRow(id), cloudPath: CloudPath("/Folder/File")) }),
			(.heldBack, { id in
				let folder = try XCTUnwrap(self.itemMetadataManager.getCachedMetadata(for: self.getRow(id).parentID))
				_ = try self.createDeletionTaskManager().createTask(for: folder, cloudPath: CloudPath("/Folder"))
			}),
			(.heldBack, { try self.manager.replaceSentContentHash(self.uploadedContentHash, with: "", forItemWithID: $0) })
		]
		for (index, (expectedAdoption, change)) in refusals.enumerated() {
			let folder = try insertItem(named: "Folder", type: .folder)
			let (id, taskRecord) = try registerSentImport(parentID: index < 2 ? NSFileProviderItemIdentifier.rootContainerDatabaseValue : XCTUnwrap(folder.id))
			try change(id)

			XCTAssertEqual(expectedAdoption, try manager.adoptCloudFile(for: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 7), contentHash: uploadedContentHash), "Refusal \(index)")

			XCTAssert(try getRow(id).isPlaceholderItem, "Refusal \(index)")
			try removeAllItems()
		}
	}

	/// After a forced lock, the old adapter's upload can succeed after the new adapter's failed. A listing can give the file an entry of its own in between.
	func testLateSuccessAfterACollisionClaimsNothing() throws {
		for (error, hasOtherEntry) in [(.filenameCollision, true), (.filenameCollision, false), (.serverUnreachable, true)] as [(NSFileProviderError.Code, Bool)] {
			let (id, earlierRecord) = try registerSentImport()
			let currentRecord = try register(id).taskRecord
			_ = try manager.recordFailure(of: currentRecord, error: NSFileProviderError(error) as NSError, finishedTransfer: nil)
			if hasOtherEntry {
				_ = try insertItem(named: "File", type: .file)
			}
			let failedRecord = try XCTUnwrap(manager.getTaskRecord(for: id))

			let itemMetadata = try XCTUnwrap(manager.finishUpload(of: earlierRecord, transfer: transfer()))
			_ = try manager.recordFailure(of: earlierRecord, error: uploadError, finishedTransfer: transfer())

			XCTAssert(itemMetadata.isPlaceholderItem, "A deletion would take the other item's file with it")
			XCTAssertEqual(itemMetadata, try getRow(id))
			XCTAssertEqual(.uploadError, itemMetadata.statusCode)
			let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
			XCTAssert(storedRecord.failed(with: error))
			XCTAssertEqual(failedRecord.baseContentHash, storedRecord.baseContentHash)
			XCTAssertEqual(failedRecord.baseCloudDate, storedRecord.baseCloudDate)
			try removeAllItems()
		}
	}

	/// Retry and a save clear the error of the collision, but not what it says about the cloud's file.
	func testLateSuccessAfterARetriedCollisionClaimsNothing() throws {
		let (id, earlierRecord) = try registerSentImport()
		_ = try manager.recordFailure(of: register(id).taskRecord, error: NSFileProviderError(.filenameCollision) as NSError, finishedTransfer: nil)
		_ = try manager.restartUpload(forItemWithID: id)

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: earlierRecord, transfer: transfer()))

		XCTAssert(itemMetadata.isPlaceholderItem, "A deletion would take the other item's file with it")
		XCTAssertEqual(UploadTaskRecord.collidedContentHash, try manager.getTaskRecord(for: id)?.baseContentHash)
	}

	/// After a forced lock, an old adapter's upload can be refused by the file that the new adapter's upload just created. Both can send the same attempt.
	func testRefusalOfAnotherUploadLeavesTheCurrentAttemptItsFile() throws {
		let refusals: [(String, (Int64, UploadTaskRecord) throws -> Void)] = [
			("earlier attempt", { id, _ in try self.manager.replaceSentContentHash(self.uploadedContentHash, with: UploadTaskRecord.collidedContentHash, forItemWithID: id) }),
			("same attempt", { _ = try self.manager.recordFailure(of: $1, error: NSFileProviderError(.filenameCollision) as NSError, finishedTransfer: nil) })
		]
		for (description, refuse) in refusals {
			let (id, _) = try registerSentImport()
			let taskRecord = try register(id).taskRecord
			try refuse(id, taskRecord)
			XCTAssertEqual(UploadTaskRecord.collidedContentHash, try manager.getTaskRecord(for: id)?.baseContentHash, description)

			let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, transfer: transfer()))

			XCTAssertFalse(itemMetadata.isPlaceholderItem, "\(description): the item would collide with its own cloud file")
			XCTAssertEqual(.isUploaded, itemMetadata.statusCode, description)
			XCTAssertNil(try manager.getTaskRecord(for: id), description)
			try removeAllItems()
		}
	}

	/// The save inherits the collision, which was recorded before the successful upload started.
	func testSuccessOfACollidedImportCountsForASaveDuringTheUpload() throws {
		let (id, collidedRecord) = try registerSentImport()
		_ = try manager.recordFailure(of: collidedRecord, error: NSFileProviderError(.filenameCollision) as NSError, finishedTransfer: nil)
		let taskRecord = try claim(id)
		_ = try register(id)

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, transfer: transfer()))

		XCTAssertFalse(itemMetadata.isPlaceholderItem, "The save's upload would collide with the item's own cloud file")
		try assertBasedOnCachedVersion(XCTUnwrap(manager.getTaskRecord(for: id)))
	}

	func testSuccessOfTheCurrentAttemptBesideAnotherEntryIsACollision() throws {
		let (id, taskRecord) = try registerSentImport()
		_ = try insertItem(named: "File", type: .file)

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, transfer: transfer()))

		XCTAssert(itemMetadata.isPlaceholderItem)
		XCTAssertEqual(true, try manager.getTaskRecord(for: id)?.failed(with: .filenameCollision))
	}

	/// The listing began before the upload, so it doesn't hold the file yet.
	func testFinishedUploadKeepsItsRowFromAnEarlierListing() throws {
		let id = try cacheFile()
		let taskRecord = try register(id).taskRecord
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		try itemMetadataManager.flagAllItemsAsMaybeOutdated(withParentID: rootID)

		_ = try manager.finishUpload(of: taskRecord, transfer: transfer())

		XCTAssertFalse(try getRow(id).isMaybeOutdated)
	}

	/// As an import whose attempt was about to send the file.
	private func registerSentImport(parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue) throws -> (Int64, UploadTaskRecord) {
		let itemMetadata = try insertItem(named: "File", type: .file, parentID: parentID, isPlaceholderItem: true)
		let id = try XCTUnwrap(itemMetadata.id)
		let taskRecord = try register(id).taskRecord
		XCTAssert(try manager.storeSentContentHash(uploadedContentHash, replacing: nil, for: taskRecord))
		return (id, taskRecord)
	}

	/// Always adds a row of its own, which a listing doesn't.
	private func insertItem(named name: String, type: CloudItemType, parentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue, isPlaceholderItem: Bool = false) throws -> ItemMetadata {
		let itemMetadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: isPlaceholderItem)
		try inMemoryDB.write { db in
			try itemMetadata.insert(db)
		}
		return itemMetadata
	}

	private func createDeletionTaskManager() -> DeletionTaskDBManager {
		return DeletionTaskDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskManagerTests"), storageFolder: StorageFolder(url: tmpDirURL))
	}

	// MARK: - Comparison with the Cloud

	func testSaveKeepsTheCloudVersionItIsBasedOn() throws {
		let id = try cacheFile()
		try cacheVersion(ofFileWithID: id)

		let taskRecord = try register(id).taskRecord

		try assertBasedOnCachedVersion(taskRecord, "Took the file's own date")
		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))
		XCTAssertNil(cachedFile.contentHash, "The save's contents are not in the cloud yet")
	}

	func testEveryAttemptAfterAFailureKeepsTheBase() throws {
		let laterAttempts: [(String, (Int64, UploadTaskRecord) throws -> RegisteredUpload?)] = [
			("save", { id, _ in try self.register(id) }),
			("restart of the item", { id, _ in try self.manager.restartUpload(forItemWithID: id) }),
			("restart of the attempt", { _, taskRecord in try self.manager.restartUpload(of: taskRecord) }),
			("claim", { _, taskRecord in try self.manager.claimUpload(forItemWithID: taskRecord.correspondingItem) })
		]
		for (description, startLaterAttempt) in laterAttempts {
			let id = try cacheFile()
			try cacheVersion(ofFileWithID: id)
			let failedRecord = try register(id).taskRecord
			_ = try manager.recordFailure(of: failedRecord, error: uploadError, finishedTransfer: nil)

			try assertBasedOnCachedVersion(XCTUnwrap(startLaterAttempt(id, failedRecord), description).taskRecord, description)
			try assertBasedOnCachedVersion(register(id).taskRecord, "\(description), then a save")
			try removeItem(id)
		}
	}

	func testUnreportedEditOfAnUploadedItemIsFoundAndRestarted() throws {
		let id = try cacheFile()
		_ = try registerAndFinish(id)
		XCTAssert(try manager.getIDsOfItemsWithUnreportedEdits().isEmpty)
		try localURL.saveEdit()
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits())

		let upload = try XCTUnwrap(manager.restartUpload(forItemWithID: id))

		XCTAssertEqual(cloudDate, upload.taskRecord.baseCloudDate)
		XCTAssertEqual(uploadedContentHash, upload.taskRecord.baseContentHash)
		XCTAssertEqual(.isUploading, try getRow(id).statusCode)
		XCTAssert(try manager.getIDsOfItemsWithUnreportedEdits().isEmpty)
	}

	func testUnreportedEditsLeaveOutFutureDatesAndInterruptedImports() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		// Without a generation identifier, so that the dates decide.
		try inMemoryDB.write { db in
			try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: id, localLastModifiedDate: Date().addingTimeInterval(-60), localURL: localURL).insert(db)
		}
		XCTAssert(try manager.getIDsOfItemsWithUnreportedEdits().isEmpty, "Would register an import that was interrupted")

		try inMemoryDB.insertUploadTaskRecord(for: getRow(id))
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits())

		try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(3600)], ofItemAtPath: localURL.path)
		XCTAssert(try manager.getIDsOfItemsWithUnreportedEdits().isEmpty)
	}

	func testUnreadableFileHidesNoOtherUnreportedEdit() throws {
		let folderURL = tmpDirURL.appendingPathComponent("Unreadable", isDirectory: true)
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: false)
		let unreadableID = try cacheFile()
		try cachedFileManager.cacheLocalFileInfo(for: unreadableID, localURL: folderURL.appendingPathComponent("File"), lastModifiedDate: nil)
		let otherMetadata = ItemMetadata(name: "Other", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(otherMetadata)
		let otherID = try XCTUnwrap(otherMetadata.id)
		try cachedFileManager.cacheLocalFileInfo(for: otherID, localURL: localURL, lastModifiedDate: nil)
		try localURL.saveEdit()
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folderURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folderURL.path)
		}

		XCTAssertEqual([otherID], try manager.getIDsOfItemsWithUnreportedEdits())
	}

	func testUnreportedEditsAreFoundAmongManyItems() throws {
		let ids = try (1 ... 600).map { try XCTUnwrap(insertItem(named: "File \($0)", type: .file).id) }
		try inMemoryDB.write { db in
			for id in ids {
				try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: id, localLastModifiedDate: Date(), localURL: tmpDirURL.appendingPathComponent("Missing \(id)")).insert(db)
			}
		}
		let editedIDs = stride(from: 0, to: ids.count, by: 40).map { ids[$0] }
		for (index, id) in editedIDs.enumerated() {
			let (cachedURL, otherURL) = (tmpDirURL.appendingPathComponent("\(id)"), tmpDirURL.appendingPathComponent("\(id) Old Name"))
			// In turn, an item has an edit only in the other file, only in the cached one, or in both.
			if index % 3 != 0 {
				try Data("Content".utf8).write(to: cachedURL)
				try cacheMainFile(at: cachedURL, ofItemWithID: id)
				try cachedURL.saveEdit()
			} else {
				_ = try inMemoryDB.write { try LocalCachedFileInfo.deleteOne($0, key: id) }
			}
			if index % 3 != 1 {
				try Data("Content".utf8).write(to: otherURL)
				try cacheOtherFile(at: otherURL, ofItemWithID: id)
				try otherURL.saveEdit()
			}
		}

		XCTAssertEqual(editedIDs, try manager.getIDsOfItemsWithUnreportedEdits())
	}

	/// The system provides the file before an app writes a save, so a download can replace the version that the save is based on.
	func testBaseOfASaveRightAfterAReplacingDownloadIsUnknown() throws {
		let registrations: [(String, (Int64) throws -> Void)] = [
			("save", { _ = try self.register($0) }),
			("unlock", { id in
				try self.localURL.saveEdit()
				_ = try self.manager.restartUpload(forItemWithID: id)
			}),
			("failed registration", { _ = try self.manager.recordFailure(forItemWithID: $0, savedFileURL: self.localURL, error: self.uploadError) })
		]
		for (description, registerSave) in registrations {
			let id = try cacheFile()
			try cacheVersion(ofFileWithID: id)
			try inMemoryDB.setProtection(.full, ofFileAt: localURL, ofItemWithID: id)

			try registerSave(id)

			let taskRecord = try XCTUnwrap(manager.getTaskRecord(for: id), description)
			XCTAssertNil(taskRecord.baseCloudDate, "\(description): the date of the downloaded version would match")
			XCTAssertNil(taskRecord.baseContentHash, description)
			_ = try manager.finishUpload(of: taskRecord, transfer: transfer())
			try assertBasedOnCachedVersion(register(id).taskRecord, "\(description): the next save would copy this one")
			try removeItem(id)
		}
	}

	private struct ProtectionTestCase {
		let description: String
		/// Returns the state for a save that was made at the given date.
		let makeProtection: (Date) -> ReplacedVersionProtection
		let isBaseKnown: Bool
	}

	private let protectionTestCases = [
		ProtectionTestCase(description: "full", makeProtection: { _ in .full }, isBaseKnown: false),
		ProtectionTestCase(description: "weak, saved before the deadline", makeProtection: { .weak(saveDeadline: $0.addingTimeInterval(10)) }, isBaseKnown: false),
		ProtectionTestCase(description: "weak, saved after the deadline", makeProtection: { .weak(saveDeadline: $0.addingTimeInterval(-10)) }, isBaseKnown: true),
		ProtectionTestCase(description: "ended, saved before the deadline", makeProtection: { .ended(saveDeadline: $0.addingTimeInterval(10)) }, isBaseKnown: false),
		ProtectionTestCase(description: "ended, saved after the deadline", makeProtection: { .ended(saveDeadline: $0.addingTimeInterval(-10)) }, isBaseKnown: true),
		ProtectionTestCase(description: "none", makeProtection: { _ in .none }, isBaseKnown: true)
	]

	func testBaseOfAFoundSaveDependsOnTheProtectionAtItsTime() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let registrations: [(String, (Int64, URL) throws -> Void)] = [
			("save", { _ = try self.register($0, localURL: $1) }),
			("waiting edit", { id, _ in _ = try self.manager.registerWaitingEdit(forItemWithID: id) }),
			("restart", { id, _ in _ = try self.manager.restartUpload(forItemWithID: id) }),
			("failed registration", { _ = try self.manager.recordFailure(forItemWithID: $0, savedFileURL: $1, error: self.uploadError) }),
			("failure without a file", { id, _ in _ = try self.manager.recordFailure(forItemWithID: id, savedFileURL: nil, error: self.uploadError) })
		]
		for (description, registerSave) in registrations {
			for testCase in protectionTestCases {
				for (url, contentHash) in try [(XCTUnwrap(localURL), uploadedContentHash), (otherURL, "OLDER")] {
					let message = "\(description), \(testCase.description), \(url.lastPathComponent)"
					let id = try cacheFileUnderTwoNames(otherURL)
					try url.saveEdit()
					try inMemoryDB.setProtection(testCase.makeProtection(XCTUnwrap(url.getStatusChangeDate())), ofFileAt: url, ofItemWithID: id)

					try registerSave(id, url)

					let expectedHash = testCase.isBaseKnown ? contentHash : nil
					XCTAssertEqual(expectedHash, try manager.getTaskRecord(for: id)?.baseContentHash, message)
					XCTAssertEqual(url, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, message)
					XCTAssertEqual(expectedHash, try manager.restartUpload(forItemWithID: id)?.taskRecord.baseContentHash, "\(message): a restart without an edit changed the base")
					XCTAssertEqual(ReplacedVersionProtection.none, try cachedFileManager.getLocalCachedFileInfo(for: id)?.protection, message)
					try removeItem(id)
					try Data("Content".utf8).write(to: localURL)
				}
			}
		}
	}

	/// The file can hold an edit that couldn't be read when the edits were judged.
	func testBaseOfAnUploadWhoseFileWasNeverJudgedIsUnknown() throws {
		let saveDeadline = Date(timeIntervalSince1970: 1)
		for protection in [ReplacedVersionProtection.weak(saveDeadline: saveDeadline), .ended(saveDeadline: saveDeadline)] {
			let id = try cacheFile(statusCode: .uploadError)
			try cacheVersion(ofFileWithID: id)
			try inMemoryDB.setProtection(protection, ofFileAt: localURL, ofItemWithID: id)

			let taskRecord = try XCTUnwrap(manager.restartUpload(forItemWithID: id)).taskRecord

			XCTAssertNil(taskRecord.baseCloudDate, "\(protection)")
			XCTAssertNil(taskRecord.baseContentHash, "\(protection)")
			try removeItem(id)
		}
	}

	/// The upload sent the version that the file replaced the older one with.
	func testSaveDuringAnUploadWithoutAnEditIsStillJudged() throws {
		for (saveDelay, expectedHash) in [(-10, nil), (10, uploadedContentHash)] as [(TimeInterval, String?)] {
			for isJudgedBeforeTheEnd in [false, true] {
				let message = "Saved \(saveDelay) s after the deadline, judged before the end: \(isJudgedBeforeTheEnd)"
				let id = try cacheFile(statusCode: .uploadError)
				try cacheVersion(ofFileWithID: id)
				let taskRecord = try XCTUnwrap(manager.restartUpload(forItemWithID: id)).taskRecord
				try localURL.saveEdit()
				try inMemoryDB.setProtection(.ended(saveDeadline: XCTUnwrap(localURL.getStatusChangeDate()).addingTimeInterval(-saveDelay)), ofFileAt: localURL, ofItemWithID: id)
				if isJudgedBeforeTheEnd {
					XCTAssertNil(try manager.registerWaitingEdit(forItemWithID: id), "The edit has to wait for the upload")
				}

				_ = try manager.finishUpload(of: taskRecord, transfer: transfer())

				XCTAssertEqual(expectedHash, try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id)).taskRecord.baseContentHash, message)
				try removeItem(id)
				try Data("Content".utf8).write(to: localURL)
			}
		}
	}

	/// An app can still hold the version that the uploaded file replaced.
	func testProtectionOutlastsAnUploadWithoutAnEdit() throws {
		let id = try cacheFile(statusCode: .uploadError)
		try cacheVersion(ofFileWithID: id)
		try inMemoryDB.setProtection(.full, ofFileAt: localURL, ofItemWithID: id)
		let taskRecord = try XCTUnwrap(manager.restartUpload(forItemWithID: id)).taskRecord

		_ = try manager.finishUpload(of: taskRecord, transfer: transfer())

		try localURL.saveEdit()
		XCTAssertNil(try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id)).taskRecord.baseContentHash)
	}

	/// The contents can be the version that the file replaced an older one with, while the later edit is based on the older one.
	func testContentsThatHoldNoEditAreNoBaseOfALaterEdit() throws {
		let ends: [(String, (UploadTaskRecord, FinishedTransfer) throws -> Void)] = [
			("finished", { _ = try self.manager.finishUpload(of: $0, transfer: $1) }),
			("failed", { _ = try self.manager.recordFailure(of: $0, error: self.uploadError, finishedTransfer: $1) })
		]
		for (description, end) in ends {
			for canBeBaseOfLaterEdits in [false, true] {
				let id = try cacheFile(statusCode: .uploadError)
				try cacheVersion(ofFileWithID: id)
				try inMemoryDB.setProtection(.full, ofFileAt: localURL, ofItemWithID: id)
				let earlierTaskRecord = try XCTUnwrap(manager.restartUpload(forItemWithID: id)).taskRecord
				_ = try register(id)
				var finishedTransfer = transfer()
				finishedTransfer.canBeBaseOfLaterEdits = canBeBaseOfLaterEdits

				try end(earlierTaskRecord, finishedTransfer)

				let taskRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
				XCTAssertFalse(taskRecord.isSameAttempt(as: earlierTaskRecord))
				XCTAssertEqual(canBeBaseOfLaterEdits ? uploadedContentHash : nil, taskRecord.baseContentHash, description)
				XCTAssertEqual(canBeBaseOfLaterEdits ? cloudDate : nil, taskRecord.baseCloudDate, description)
				try removeItem(id)
			}
		}
	}

	/// An editor that kept the file open during a rename saves under the old name, while the entry describes a later download under the new one.
	func testBaseOfASaveUnderAnotherNameThanTheCachedFileHasComesFromItsOwnRow() throws {
		let composedName = "Erh\u{F6}hung"
		let cachedURL = tmpDirURL.appendingPathComponent(composedName)
		let registrations: [(String, (Int64, URL) throws -> Void)] = [
			("save", { _ = try self.manager.registerUpload(forItemWithID: $0, localURL: $1, lastModifiedDate: Date()) }),
			("failed registration", { _ = try self.manager.recordFailure(forItemWithID: $0, savedFileURL: $1, error: self.uploadError) })
		]
		let expectations: [(name: String, base: CloudVersion)] = [
			("File", CloudVersion(contentHash: "OLDER")),
			("Untracked", CloudVersion()),
			(composedName, CloudVersion(date: cloudDate, contentHash: uploadedContentHash)),
			(composedName.decomposedStringWithCanonicalMapping, CloudVersion(date: cloudDate, contentHash: uploadedContentHash))
		]
		for (description, registerSave) in registrations {
			for (name, base) in expectations {
				let id = try cacheFile()
				try cacheMainFile(at: cachedURL, ofItemWithID: id, contentHash: uploadedContentHash)
				try cacheOtherFile(at: localURL, ofItemWithID: id, lastModifiedDate: Date(timeIntervalSince1970: 5), contentHash: "OLDER")

				let savedFileURL = tmpDirURL.appendingPathComponent(name)
				try Data("Edit".utf8).write(to: savedFileURL)
				try registerSave(id, savedFileURL)

				let taskRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
				XCTAssertEqual(base.date, taskRecord.baseCloudDate, "\(description): \(name)")
				XCTAssertEqual(base.contentHash, taskRecord.baseContentHash, "\(description): \(name)")
				XCTAssertEqual(name, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL.lastPathComponent, "\(description): Retry would send another file")
				try removeItem(id)
			}
		}
	}

	private struct CloudVersion {
		var date: Date?
		var contentHash: String?
	}

	private struct BaseTestCase {
		let description: String
		let cached: CloudVersion
		let other: CloudVersion
		var copiedGeneration: Data?
		var isDateKept = false
	}

	func testBaseKeepsTheDateOnlyIfTheFileHoldsTheVersionOfTheCachedFile() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let cachedGeneration = try XCTUnwrap(localURL.generationIdentifier())
		let otherDate = Date(timeIntervalSince1970: 5)
		let cases = [
			BaseTestCase(description: "copy", cached: CloudVersion(date: cloudDate, contentHash: "NEWER"), other: CloudVersion(date: cloudDate), copiedGeneration: cachedGeneration, isDateKept: true),
			BaseTestCase(description: "copy of an earlier version", cached: CloudVersion(date: cloudDate, contentHash: "NEWER"), other: CloudVersion(date: otherDate, contentHash: "OLDER"), copiedGeneration: Data([1])),
			BaseTestCase(description: "equal hashes", cached: CloudVersion(date: cloudDate, contentHash: "SAME"), other: CloudVersion(date: otherDate, contentHash: "SAME"), isDateKept: true),
			BaseTestCase(description: "equal dates", cached: CloudVersion(date: cloudDate), other: CloudVersion(date: cloudDate), isDateKept: true),
			BaseTestCase(description: "different dates", cached: CloudVersion(date: cloudDate), other: CloudVersion(date: otherDate)),
			BaseTestCase(description: "hash of the cached file only", cached: CloudVersion(date: cloudDate, contentHash: "NEWER"), other: CloudVersion(date: cloudDate)),
			BaseTestCase(description: "hash of the saved file only", cached: CloudVersion(date: cloudDate), other: CloudVersion(date: cloudDate, contentHash: "OLDER"))
		]
		for testCase in cases {
			let id = try cacheFile()
			// A `downloadedContentHash` doesn't tell the version, not even if both files have the same one.
			let downloadedContentHash = testCase.cached.contentHash ?? testCase.other.contentHash
			try inMemoryDB.write { db in
				try LocalCachedFileInfo(lastModifiedDate: testCase.cached.date, correspondingItem: id, localLastModifiedDate: Date(), localURL: localURL, contentHash: testCase.cached.contentHash, downloadedContentHash: downloadedContentHash, generationIdentifier: cachedGeneration).insert(db)
			}
			try cacheOtherFile(at: otherURL, ofItemWithID: id, lastModifiedDate: testCase.other.date, contentHash: testCase.other.contentHash, downloadedContentHash: downloadedContentHash, copiedGeneration: testCase.copiedGeneration)

			let taskRecord = try register(id, localURL: otherURL).taskRecord

			XCTAssertEqual(testCase.isDateKept ? testCase.other.date : nil, taskRecord.baseCloudDate, testCase.description)
			XCTAssertEqual(testCase.other.contentHash, taskRecord.baseContentHash, testCase.description)
			try removeItem(id)
		}
	}

	// MARK: - Files under Several Names

	func testSecondEditWaitsUntilTheFirstIsUploaded() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(otherURL)
		try localURL.saveEdit("First")
		let firstRecord = try register(id).taskRecord
		let itemMetadata = try getRow(id)
		let cachedFile = try cachedFileManager.getLocalCachedFileInfo(for: id)
		try otherURL.saveEdit("Second")

		XCTAssertNil(try manager.registerUpload(forItemWithID: id, localURL: otherURL, lastModifiedDate: Date()))
		XCTAssertNil(try manager.registerWaitingEdit(forItemWithID: id))

		XCTAssertEqual(firstRecord.attemptID, try manager.getTaskRecord(for: id)?.attemptID, "The first edit would never be uploaded")
		XCTAssertEqual(itemMetadata, try getRow(id))
		XCTAssertEqual(cachedFile?.localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)

		_ = try manager.finishUpload(of: firstRecord, transfer: transfer())
		let upload = try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id))

		XCTAssertNil(upload.taskRecord.baseCloudDate)
		XCTAssertEqual("OLDER", upload.taskRecord.baseContentHash, "The first edit would not be kept as a copy")
		XCTAssertEqual(.isUploading, upload.itemMetadata.statusCode)
		XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
		let firstFile = try XCTUnwrap(getOtherFile(at: localURL, ofItemWithID: id))
		XCTAssertEqual(uploadedContentHash, firstFile.cachedFile.contentHash)
		XCTAssertNil(try getOtherFile(at: otherURL, ofItemWithID: id))
		XCTAssert(try manager.getIDsOfItemsWithUnreportedEdits().isEmpty)
	}

	func testOpenBetweenTwoEditsLeavesThePendingUploadItsFile() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(otherURL)
		try localURL.saveEdit("First")
		let firstRecord = try register(id).taskRecord

		XCTAssert(try cachedFileManager.prepareFile(for: id, at: otherURL).wasCloned)
		XCTAssertEqual("First", try String(contentsOf: otherURL, encoding: .utf8))
		try otherURL.saveEdit("Second")
		XCTAssertNil(try manager.registerUpload(forItemWithID: id, localURL: otherURL, lastModifiedDate: Date()))

		XCTAssertEqual(firstRecord.attemptID, try manager.getTaskRecord(for: id)?.attemptID)
		XCTAssertEqual(localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, "The upload would send the second edit in place of the first")
		XCTAssertEqual("First", try String(contentsOf: localURL, encoding: .utf8))
		_ = try manager.finishUpload(of: firstRecord, transfer: transfer())
		XCTAssertNotNil(try manager.registerWaitingEdit(forItemWithID: id))
		XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
	}

	func testFinishedUploadPassesTheUploadedVersionOnToTheClonesOfItsFile() throws {
		let replacingCloneURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(replacingCloneURL)
		let otherURL = tmpDirURL.appendingPathComponent("Older Name")
		try Data("Oldest".utf8).write(to: otherURL)
		try cacheOtherFile(at: otherURL, ofItemWithID: id, contentHash: "OLDEST", copiedGeneration: Data([1]))
		try localURL.saveEdit()
		let taskRecord = try register(id).taskRecord
		let cloneURL = tmpDirURL.appendingPathComponent("New Name")
		for url in [replacingCloneURL, cloneURL] {
			XCTAssert(try cachedFileManager.prepareFile(for: id, at: url).wasCloned)
		}

		_ = try manager.finishUpload(of: taskRecord, transfer: transfer())

		for (url, replacedAnotherVersion) in [(replacingCloneURL, true), (cloneURL, false)] {
			let clone = try XCTUnwrap(getOtherFile(at: url, ofItemWithID: id)).cachedFile
			XCTAssertEqual(cloudDate, clone.lastModifiedDate, url.lastPathComponent)
			XCTAssertEqual(uploadedContentHash, clone.contentHash, url.lastPathComponent)
			XCTAssertEqual(replacedAnotherVersion, clone.replacedAnotherVersion, "\(url.lastPathComponent): an app can still hold the replaced version")
		}
		XCTAssertEqual("OLDEST", try getOtherFile(at: otherURL, ofItemWithID: id)?.cachedFile.contentHash)
	}

	/// The upload can have sent the later contents, which the clone doesn't hold. Without its record, nothing tells what the file held then.
	func testFinishedUploadLeavesTheClonesAloneIfTheyCanHoldOtherContents() throws {
		let changes: [(String, (Int64) throws -> Void)] = [
			("changed since the registration", { _ in try self.localURL.saveEdit("Later edit") }),
			("record gone", { try self.manager.removeTaskRecord(for: $0) })
		]
		let cloneURL = tmpDirURL.appendingPathComponent("New Name")
		for (description, change) in changes {
			let id = try cacheFile()
			let taskRecord = try register(id).taskRecord
			XCTAssert(try cachedFileManager.prepareFile(for: id, at: cloneURL).wasCloned)
			try change(id)

			_ = try manager.finishUpload(of: taskRecord, transfer: transfer())

			XCTAssertEqual(uploadedContentHash, try cachedFileManager.getLocalCachedFileInfo(for: id)?.contentHash, description)
			let clone = try XCTUnwrap(getOtherFile(at: cloneURL, ofItemWithID: id)).cachedFile
			XCTAssertNil(clone.contentHash, description)
			XCTAssertNotEqual(cloudDate, clone.lastModifiedDate, description)
			try removeItem(id)
			try FileManager.default.removeItem(at: cloneURL)
		}
	}

	func testWaitingSaveCountsAsAnEditWhateverItsRowSays() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let trackings: [(String, (Int64) throws -> Void)] = [
			("without a row", { _ in }),
			("recorded by the unlock", { try self.cacheOtherFile(at: otherURL, ofItemWithID: $0) }),
			("back at its known contents", { try self.cacheOtherFile(at: otherURL, ofItemWithID: $0, contentHash: otherURL.computeContentHash()) })
		]
		let registrations: [(String, (Int64) throws -> Void)] = [
			("save", { XCTAssertNil(try self.manager.registerUpload(forItemWithID: $0, localURL: otherURL, lastModifiedDate: Date())) }),
			("failed registration", { _ = try self.manager.recordFailure(forItemWithID: $0, savedFileURL: otherURL, error: self.uploadError) })
		]
		for (rowDescription, trackFile) in trackings {
			for (description, registerSave) in registrations {
				let id = try cacheFile()
				let firstRecord = try register(id).taskRecord
				try Data("Second".utf8).write(to: otherURL)
				try trackFile(id)

				try registerSave(id)

				let message = "\(description) \(rowDescription)"
				XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits(), message)
				XCTAssertEqual(firstRecord.attemptID, try manager.getTaskRecord(for: id)?.attemptID, message)
				XCTAssertNil(try manager.getTaskRecord(for: id)?.uploadErrorCode, message)
				XCTAssertEqual(.isUploading, try getRow(id).statusCode, message)
				_ = try manager.finishUpload(of: firstRecord, transfer: transfer())
				XCTAssertNotNil(try manager.restartUpload(forItemWithID: id), message)
				XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, message)
				try removeItem(id)
			}
		}
	}

	func testFoundEditsUnderSeveralNamesAreJudgedBeforeOneOfThemWaits() throws {
		let localURL = try XCTUnwrap(localURL)
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let hashes = [localURL: uploadedContentHash, otherURL: "OLDER"]
		for (firstURL, secondURL) in [(localURL, otherURL), (otherURL, localURL)] {
			for isFirstProtected in [true, false] {
				let message = "Saved first: \(firstURL.lastPathComponent), protected: \(isFirstProtected)"
				let id = try cacheFileUnderTwoNames(otherURL)
				for (url, isProtected) in [(firstURL, isFirstProtected), (secondURL, !isFirstProtected)] {
					try url.saveEdit()
					try inMemoryDB.setProtection(.ended(saveDeadline: XCTUnwrap(url.getStatusChangeDate()).addingTimeInterval(isProtected ? 0.01 : -0.01)), ofFileAt: url, ofItemWithID: id)
					Thread.sleep(forTimeInterval: 0.05)
				}

				let firstRecord = try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id), message).taskRecord
				try secondURL.moveStatusChangeDate()
				_ = try manager.finishUpload(of: firstRecord, transfer: transfer(of: firstURL))
				let secondRecord = try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id), message).taskRecord

				XCTAssertEqual(secondURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, message)
				XCTAssertEqual(isFirstProtected ? nil : hashes[firstURL], firstRecord.baseContentHash, message)
				XCTAssertEqual(isFirstProtected ? hashes[secondURL] : nil, secondRecord.baseContentHash, message)
				try removeItem(id)
				try Data("Content".utf8).write(to: localURL)
			}
		}
	}

	private struct WaitingEditTestCase {
		let description: String
		var hasRecord = true
		let write: (Int64) throws -> Void
	}

	func testEditIsJudgedByTheFirstWriteThatLeavesItWaiting() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let cases = [
			WaitingEditTestCase(description: "save", write: { XCTAssertNil(try self.manager.registerUpload(forItemWithID: $0, localURL: otherURL, lastModifiedDate: nil)) }),
			WaitingEditTestCase(description: "finished upload", write: { XCTAssertNil(try self.manager.registerWaitingEdit(forItemWithID: $0)) }),
			WaitingEditTestCase(description: "failed registration", write: { _ = try self.manager.recordFailure(forItemWithID: $0, savedFileURL: otherURL, error: self.uploadError) }),
			WaitingEditTestCase(description: "open", write: { _ = try self.cachedFileManager.prepareFile(for: $0, at: otherURL) }),
			WaitingEditTestCase(description: "open without a record", hasRecord: false, write: { _ = try self.cachedFileManager.prepareFile(for: $0, at: otherURL) })
		]
		for testCase in cases {
			let description = testCase.description
			let id = try cacheFileUnderTwoNames(otherURL)
			let firstRecord = try testCase.hasRecord ? register(id).taskRecord : nil
			try otherURL.saveEdit("Second")
			try inMemoryDB.setProtection(.ended(saveDeadline: XCTUnwrap(otherURL.getStatusChangeDate()).addingTimeInterval(0.01)), ofFileAt: otherURL, ofItemWithID: id)

			try testCase.write(id)

			XCTAssertEqual(firstRecord?.attemptID, try manager.getTaskRecord(for: id)?.attemptID, description)
			XCTAssertEqual(.full, try getOtherFile(at: otherURL, ofItemWithID: id)?.cachedFile.protection, description)
			Thread.sleep(forTimeInterval: 0.05)
			try otherURL.moveStatusChangeDate()
			if let firstRecord = firstRecord {
				_ = try manager.finishUpload(of: firstRecord, transfer: transfer())
			}
			let upload = try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id), description)
			XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, description)
			XCTAssertNil(upload.taskRecord.baseContentHash, description)
			try removeItem(id)
		}
	}

	/// The first file can be gone although its upload still runs, because the upload sends a copy.
	func testSecondEditTakesThePlaceOfAMissingFirstOneAndKeepsItsBase() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let registrations: [(String, (Int64) throws -> RegisteredUpload?)] = [
			("save", { try self.manager.registerUpload(forItemWithID: $0, localURL: otherURL, lastModifiedDate: Date()) }),
			("waiting edit", { try self.manager.registerWaitingEdit(forItemWithID: $0) }),
			("restart", { try self.manager.restartUpload(forItemWithID: $0) })
		]
		let lateAnswers: [(String, (UploadTaskRecord) throws -> ItemMetadata?)] = [
			("success", { try self.manager.finishUpload(of: $0, transfer: self.transfer()) }),
			("failed bookkeeping", { try self.manager.recordFailure(of: $0, error: self.uploadError, finishedTransfer: self.transfer()) })
		]
		for (registrationDescription, registerSecondEdit) in registrations {
			for (answerDescription, answer) in lateAnswers {
				let id = try cacheFileUnderTwoNames(otherURL)
				try localURL.saveEdit("First")
				let firstRecord = try register(id).taskRecord
				try otherURL.saveEdit("Second")
				try FileManager.default.removeItem(at: localURL)
				let message = "\(registrationDescription), \(answerDescription)"

				let upload = try XCTUnwrap(registerSecondEdit(id), message)

				XCTAssertEqual("OLDER", upload.taskRecord.baseContentHash, message)
				let secondFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id), message)
				XCTAssertEqual(otherURL, secondFile.localURL, message)
				XCTAssertEqual(.isUploading, try answer(firstRecord)?.statusCode, message)
				let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: id), message)
				XCTAssertEqual(upload.taskRecord.attemptID, storedRecord.attemptID, message)
				XCTAssertNil(storedRecord.baseCloudDate, "\(message): the second edit would replace the first")
				XCTAssertEqual("OLDER", storedRecord.baseContentHash, "\(message): the second edit would replace the first")
				try removeItem(id)
				try Data("Content".utf8).write(to: localURL)
			}
		}
	}

	func testLateSuccessWithoutARecordLeavesAFileUnderAnotherNameAlone() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(otherURL)
		let taskRecord = try register(id).taskRecord
		try manager.removeTaskRecord(for: id)
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: otherURL, lastModifiedDate: nil)

		_ = try manager.finishUpload(of: taskRecord, transfer: transfer())

		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))
		XCTAssertEqual(otherURL, cachedFile.localURL)
		XCTAssertNil(cachedFile.contentHash, "Would count as the uploaded version")
	}

	func testEditThatWasSavedFirstIsRegisteredFirst() throws {
		let id = try cacheFile()
		_ = try registerAndFinish(id)
		let laterURL = tmpDirURL.appendingPathComponent("A Later Name")
		let earlierURL = tmpDirURL.appendingPathComponent("Earlier Name")
		for url in [laterURL, earlierURL] {
			try Data("Content".utf8).write(to: url)
			try cacheOtherFile(at: url, ofItemWithID: id)
		}
		for (url, modificationDate) in [(earlierURL, 50), (laterURL, 40), (localURL, 30)] as [(URL, TimeInterval)] {
			try Data("Edit".utf8).write(to: url)
			try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modificationDate)], ofItemAtPath: url.path)
			Thread.sleep(forTimeInterval: 0.01)
		}
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits())

		for url in [earlierURL, laterURL, localURL] {
			let taskRecord = try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id)).taskRecord
			XCTAssertEqual(url, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
			_ = try manager.finishUpload(of: taskRecord, transfer: transfer(of: url))
		}
		XCTAssertNil(try manager.registerWaitingEdit(forItemWithID: id))
	}

	func testSaveWaitsForAnEarlierEditThatWasNeverRegistered() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		for isTracked in [true, false] {
			let message = "Tracked: \(isTracked)"
			let id: Int64
			if isTracked {
				id = try cacheFileUnderTwoNames(otherURL)
			} else {
				id = try cacheFile()
				try cacheVersion(ofFileWithID: id)
			}
			try localURL.saveEdit("First")
			Thread.sleep(forTimeInterval: 0.01)
			try Data("Second".utf8).write(to: otherURL)

			let firstRecord = try register(id, localURL: otherURL).taskRecord

			XCTAssertEqual(localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, "\(message): the earlier edit would replace the later one in the cloud")
			XCTAssertEqual(cloudDate, firstRecord.baseCloudDate, message)
			XCTAssertEqual(firstRecord.attemptID, try manager.getTaskRecord(for: id)?.attemptID, message)
			XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits(), "\(message): the later save would be lost")
			_ = try manager.finishUpload(of: firstRecord, transfer: transfer())
			XCTAssertNotNil(try manager.registerWaitingEdit(forItemWithID: id), message)
			XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, message)
			try removeItem(id)
			try Data("Content".utf8).write(to: localURL)
		}
	}

	func testSaveOfTheMainFileThatWaitsForAnEarlierEditCountsAsAnEditWhateverItsRowSays() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(otherURL)
		try otherURL.saveEdit("First")
		Thread.sleep(forTimeInterval: 0.01)
		try localURL.saveEdit("Second")
		try cacheVersion(ofFileWithID: id)

		_ = try register(id)

		XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits(), "The save would never be uploaded")
	}

	func testSaveGoesBeforeALaterEditThatWasNeverRegistered() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(otherURL)
		try otherURL.saveEdit("First")
		Thread.sleep(forTimeInterval: 0.01)
		try localURL.saveEdit("Second")

		_ = try register(id, localURL: otherURL)

		XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits())
	}

	func testNextSaveOfTheUploadingFileGoesBeforeAnEarlierWaitingEdit() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(otherURL)
		try localURL.saveEdit("First")
		_ = try register(id)
		try otherURL.saveEdit("Second")
		Thread.sleep(forTimeInterval: 0.01)
		try localURL.saveEdit("Third")

		_ = try register(id)

		XCTAssertEqual(localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, "The running upload would lose its file")
	}

	/// The import registers its own file once the copy is complete.
	func testSaveDuringAnImportDoesNotRegisterTheImportedFile() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		try cacheOtherFile(at: localURL, ofItemWithID: id)
		try localURL.saveEdit("First")
		Thread.sleep(forTimeInterval: 0.01)
		try Data("Second".utf8).write(to: otherURL)

		_ = try register(id, localURL: otherURL)

		XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
	}

	func testWaitingEditOfAnItemWithoutACachedFileIsRegistered() throws {
		let id = try cacheFile()
		try cacheOtherFile(at: localURL, ofItemWithID: id, contentHash: "OLDER")
		try localURL.saveEdit()

		let upload = try XCTUnwrap(manager.restartUpload(forItemWithID: id))

		XCTAssertEqual("OLDER", upload.taskRecord.baseContentHash)
		XCTAssertEqual(localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
	}

	func testWaitingEditOfAnInterruptedImportIsLeftOutUntilItHasARecord() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		try cacheOtherFile(at: localURL, ofItemWithID: id, contentHash: "OLDER")
		try localURL.saveEdit()
		XCTAssertNil(try manager.registerWaitingEdit(forItemWithID: id))

		try inMemoryDB.insertUploadTaskRecord(for: getRow(id), error: uploadError)

		let taskRecord = try XCTUnwrap(manager.registerWaitingEdit(forItemWithID: id)).taskRecord
		XCTAssertNil(taskRecord.baseContentHash, "The item has no version in the cloud")
	}

	/// Retry sends the cached file.
	func testFailureWithoutASavedFileMakesTheEditTheCachedFile() throws {
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		let id = try cacheFileUnderTwoNames(otherURL)
		try otherURL.saveEdit()

		_ = try manager.recordFailure(forItemWithID: id, savedFileURL: nil, error: uploadError)

		XCTAssertEqual(otherURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL)
		XCTAssertEqual("OLDER", try manager.getTaskRecord(for: id)?.baseContentHash)
		XCTAssertNotNil(try getOtherFile(at: localURL, ofItemWithID: id))
	}

	/// It makes no difference whether the saved file is the item's main one, another one or one without an entry.
	func testFailedRegistrationLeavesTheRecordToAnEarlierEdit() throws {
		let localURL = try XCTUnwrap(localURL)
		let otherURL = tmpDirURL.appendingPathComponent("Old Name")
		for (earlierURL, laterURL) in [(otherURL, localURL), (localURL, otherURL), (localURL, tmpDirURL.appendingPathComponent("Older Name"))] {
			let message = "Saved last: \(laterURL.lastPathComponent)"
			let id = try cacheFileUnderTwoNames(otherURL)
			try earlierURL.saveEdit("First")
			Thread.sleep(forTimeInterval: 0.01)
			try Data("Second".utf8).write(to: laterURL)

			_ = try manager.recordFailure(forItemWithID: id, savedFileURL: laterURL, error: uploadError)

			for url in [earlierURL, laterURL] {
				let upload = try XCTUnwrap(manager.restartUpload(forItemWithID: id), message)
				XCTAssertEqual(url, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, message)
				_ = try manager.finishUpload(of: upload.taskRecord, transfer: transfer(of: url))
			}
			XCTAssertEqual([], try manager.getIDsOfItemsWithUnreportedEdits(), message)
			try removeItem(id)
			try Data("Content".utf8).write(to: localURL)
		}
	}

	/// `localURL` holds the item's current version, and `otherURL` an older one.
	private func cacheFileUnderTwoNames(_ otherURL: URL) throws -> Int64 {
		let id = try cacheFile()
		try cacheVersion(ofFileWithID: id)
		try Data("Older".utf8).write(to: otherURL)
		try cacheOtherFile(at: otherURL, ofItemWithID: id, lastModifiedDate: Date(timeIntervalSince1970: 5), contentHash: "OLDER")
		return id
	}

	private func getOtherFile(at url: URL, ofItemWithID id: Int64) throws -> OtherLocalFile? {
		return try inMemoryDB.read { db in
			try OtherLocalFile.fetchOne(db, key: url.localFileKey(forItemWithID: id))
		}
	}

	func testFailedRegistrationOfAMissingFileKeepsTheFileThatWaits() throws {
		let id = try cacheFile()
		_ = try register(id)

		_ = try manager.recordFailure(forItemWithID: id, savedFileURL: tmpDirURL.appendingPathComponent("Old Name"), error: uploadError)

		XCTAssertEqual(localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, "Retry would look for the missing file")
	}

	func testAppThatReadTheFileTwiceBasesItsSaveOnItUnlessAnEditWaits() throws {
		let id = try cacheFile()
		func readTwice(_ url: URL) throws {
			for _ in 1 ... 2 {
				try cachedFileManager.recordAccess(.byPath, toFileOf: id, at: url, hasReplacedAnotherVersion: false, saveDelayLimit: 600)
			}
		}
		try cacheVersion(ofFileWithID: id)
		try inMemoryDB.setProtection(.full, ofFileAt: localURL, ofItemWithID: id)
		try localURL.saveEdit()

		try readTwice(localURL)
		XCTAssertEqual(.full, try cachedFileManager.getLocalCachedFileInfo(for: id)?.protection, "The edit was written before this access")

		try cacheVersion(ofFileWithID: id)
		try inMemoryDB.setProtection(.full, ofFileAt: localURL, ofItemWithID: id)
		try readTwice(tmpDirURL.appendingPathComponent("Old Name"))
		XCTAssertEqual(.full, try cachedFileManager.getLocalCachedFileInfo(for: id)?.protection, "The access was given another file")

		try readTwice(localURL)
		try assertBasedOnCachedVersion(register(id).taskRecord)
	}

	func testSaveDuringAnUploadIsBasedOnTheUploadedVersion() throws {
		for (cloudSize, expectedDate) in [(7, cloudDate), (8, nil)] as [(Int, Date?)] {
			let id = try cacheFile()
			try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: Date(timeIntervalSince1970: 5))
			let earlierRecord = try register(id).taskRecord
			_ = try register(id)

			_ = try manager.finishUpload(of: earlierRecord, transfer: transfer(cloudSize: cloudSize))

			let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
			XCTAssertEqual(expectedDate, storedRecord.baseCloudDate)
			XCTAssertEqual(uploadedContentHash, storedRecord.baseContentHash)
			try removeItem(id)
		}
	}

	func testFailedRegistrationKeepsTheVersionThatTheSaveIsBasedOn() throws {
		let id = try cacheFile()
		try cacheVersion(ofFileWithID: id)

		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))

		_ = try manager.recordFailure(forItemWithID: id, savedFileURL: localURL, error: uploadError)

		try assertBasedOnCachedVersion(XCTUnwrap(manager.getTaskRecord(for: id)))
		XCTAssertEqual(cachedFile.localLastModifiedDate, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localLastModifiedDate, "The next clean-up or download would take an older file for an edit")
	}

	/// `cachedFiles` has no cascade, so its row goes first.
	private func removeItem(_ id: Int64) throws {
		_ = try inMemoryDB.write { db in
			try LocalCachedFileInfo.deleteOne(db, key: id)
		}
		try itemMetadataManager.removeItemMetadata(with: id)
	}

	private func removeAllItems() throws {
		try inMemoryDB.write { db in
			try LocalCachedFileInfo.deleteAll(db)
			try ItemMetadata.filter(ItemMetadata.Columns.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue).deleteAll(db)
		}
	}

	/// As a finished upload or download leaves the entry.
	private func cacheVersion(ofFileWithID id: Int64) throws {
		try cacheMainFile(at: localURL, ofItemWithID: id, contentHash: uploadedContentHash)
	}

	private func assertBasedOnCachedVersion(_ taskRecord: UploadTaskRecord, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
		let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: taskRecord.correspondingItem), message, file: file, line: line)
		for taskRecord in [taskRecord, storedRecord] {
			XCTAssertEqual(cloudDate, taskRecord.baseCloudDate, message, file: file, line: line)
			XCTAssertEqual(uploadedContentHash, taskRecord.baseContentHash, message, file: file, line: line)
		}
	}

	/// The cache and maintenance services open pools of their own on the database that the adapter uses.
	func testRegistrationWaitsForAWriteOfAnotherPool() throws {
		let databaseURL = tmpDirURL.appendingPathComponent("db.sqlite")
		let database = try DatabaseHelper.default.getMigratedDB(at: databaseURL, purposeIdentifier: "UploadTaskManagerTests")
		let otherPool = try DatabaseHelper.default.getMigratedDB(at: databaseURL, purposeIdentifier: "UploadTaskManagerTests")
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let itemMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)
		let writeStarted = DispatchSemaphore(value: 0)
		DispatchQueue.global().async {
			do {
				try otherPool.write { _ in
					writeStarted.signal()
					Thread.sleep(forTimeInterval: 0.2)
				}
			} catch {
				XCTFail("The other pool could not write: \(error)")
			}
		}
		XCTAssertEqual(.success, writeStarted.wait(timeout: .now() + 120))

		XCTAssertNoThrow(try UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager).registerUpload(forItemWithID: id, localURL: localURL, lastModifiedDate: nil))
	}

	// MARK: - Helpers

	private let uploadError = NSFileProviderError(.serverUnreachable) as NSError
	private let uploadedContentHash = "UPLOADED"

	private func cloudItemMetadata(size: Int) -> CloudItemMetadata {
		return CloudItemMetadata(name: "File", cloudPath: CloudPath("/File"), itemType: .file, lastModifiedDate: cloudDate, size: size)
	}

	private func transfer(of localURL: URL? = nil, cloudSize: Int = 7, uploadedSize: Int = 7, contentHash: String? = nil) -> FinishedTransfer {
		return FinishedTransfer(cloudItemMetadata: cloudItemMetadata(size: cloudSize), uploadedSize: uploadedSize, contentHash: contentHash ?? uploadedContentHash, fileName: (localURL ?? self.localURL).lastPathComponent)
	}

	private func createTaskRecordWithError(domain: String, code: Int) throws {
		let itemMetadata = ItemMetadata(name: "File-\(domain)-\(code)", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata, error: NSError(domain: domain, code: code))
	}

	private func cacheFile(statusCode: ItemStatus = .isUploaded, isPlaceholderItem: Bool = false) throws -> Int64 {
		let itemMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: statusCode, isPlaceholderItem: isPlaceholderItem)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		return try XCTUnwrap(itemMetadata.id)
	}

	private func register(_ id: Int64, localURL: URL? = nil, lastModifiedDate: Date? = Date(timeIntervalSince1970: 1)) throws -> RegisteredUpload {
		// Outside of `XCTUnwrap`, which records a thrown error as a failure.
		let upload = try manager.registerUpload(forItemWithID: id, localURL: localURL ?? self.localURL, lastModifiedDate: lastModifiedDate)
		return try XCTUnwrap(upload)
	}

	private func claim(_ id: Int64) throws -> UploadTaskRecord {
		return try XCTUnwrap(manager.claimUpload(forItemWithID: id)).taskRecord
	}

	private func registerAndFinish(_ id: Int64, uploadedSize: Int = 7) throws -> UploadTaskRecord {
		let taskRecord = try register(id).taskRecord
		_ = try manager.finishUpload(of: taskRecord, transfer: transfer(uploadedSize: uploadedSize))
		return taskRecord
	}

	private func getRow(_ id: Int64) throws -> ItemMetadata {
		return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
	}
}

extension Database {
	/// Names the columns of v5, because `ItemMetadata` writes later ones as well.
	func insertItemMetadataAtV5(name: String, type: CloudItemType, statusCode: ItemStatus, isPlaceholderItem: Bool = false, isMaybeOutdated: Bool = false) throws -> Int64 {
		try execute(sql: "INSERT INTO itemMetadata (name, type, parentID, statusCode, isPlaceholderItem, isMaybeOutdated) VALUES (?, ?, ?, ?, ?, ?)", arguments: [name, type, NSFileProviderItemIdentifier.rootContainerDatabaseValue, statusCode, isPlaceholderItem, isMaybeOutdated])
		return lastInsertedRowID
	}
}

extension DatabaseWriter {
	/// Puts the protection straight into the row of the item's file, for a state that would take several accesses.
	func setProtection(_ protection: ReplacedVersionProtection, ofFileAt url: URL, ofItemWithID id: Int64) throws {
		try write { db in
			if var mainFile = try LocalCachedFileInfo.fetchOne(db, key: id), mainFile.describesFile(at: url) {
				mainFile.protection = protection
				try mainFile.update(db)
			} else {
				var otherFile = try XCTUnwrap(OtherLocalFile.fetchOne(db, key: url.localFileKey(forItemWithID: id)))
				otherFile.cachedFile.protection = protection
				try otherFile.update(db)
			}
		}
	}

	/// Writes every column of the row, for a test that needs a state no single production write leaves.
	func update(_ itemMetadata: ItemMetadata) throws {
		try write { db in
			try itemMetadata.update(db)
		}
	}

	/// Only adds the record, without the status and the cached file that a registration writes along with it.
	@discardableResult
	func insertUploadTaskRecord(for itemMetadata: ItemMetadata, error: NSError? = nil, attemptID: UUID? = UUID(), baseCloudDate: Date? = nil) throws -> UploadTaskRecord {
		let taskRecord = try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), lastFailedUploadDate: error.map { _ in Date() }, uploadErrorCode: error?.code, uploadErrorDomain: error?.domain, uploadStartedAt: Date(), attemptID: attemptID, baseCloudDate: baseCloudDate)
		try write { db in
			try taskRecord.insert(db)
		}
		return taskRecord
	}
}
