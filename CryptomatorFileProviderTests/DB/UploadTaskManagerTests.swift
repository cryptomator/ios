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
	var inMemoryDB: DatabaseQueue!
	private var localURL: URL!

	override func setUpWithError() throws {
		try super.setUpWithError()
		inMemoryDB = try DatabaseQueue()
		try DatabaseHelper.migrate(inMemoryDB)
		manager = UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
		itemMetadataManager = ItemMetadataDBManager(database: inMemoryDB)
		cachedFileManager = CachedFileDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskManagerTests"))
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
		try setCachingDate(Date().addingTimeInterval(-60))
		XCTAssertNotNil(try cachedFileManager.getLocalCachedFileInfo(for: id)?.unreportedEditDate(ofFileAt: localURL))

		XCTAssertNotNil(try manager.restartUpload(forItemWithID: id))

		XCTAssertNil(try cachedFileManager.getLocalCachedFileInfo(for: id)?.unreportedEditDate(ofFileAt: localURL), "The uploaded save would later count as an edit")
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
		try setCachingDate(Date().addingTimeInterval(-60))
		try move(id)

		XCTAssertNotNil(try manager.restartUpload(forItemWithID: id))
	}

	private func move(_ id: Int64) throws {
		let itemMetadata = try getRow(id)
		let newName = "Moved \(itemMetadata.name)"
		_ = try ReparentTaskDBManager(database: inMemoryDB).admitMove(itemMetadata, sourceCloudPath: CloudPath("/\(itemMetadata.name)"), targetCloudPath: CloudPath("/\(newName)"), newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, newName: newName)
		XCTAssertEqual(.isUploading, try getRow(id).statusCode)
	}

	private func setCachingDate(_ cachingDate: Date) throws {
		try inMemoryDB.write { db in
			_ = try LocalCachedFileInfo.updateAll(db, LocalCachedFileInfo.Columns.localLastModifiedDate.set(to: cachingDate))
		}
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
		try setCachingDate(Date().addingTimeInterval(-60))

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
		try MaintenanceDBManager(database: inMemoryDB).enableMaintenanceMode()

		XCTAssertThrowsError(try register(failedID))
		XCTAssertThrowsError(try manager.restartUpload(forItemWithID: failedID))
		XCTAssertNil(try manager.claimUpload(forItemWithID: failedRecord.correspondingItem))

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
		try CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskManagerTests")).cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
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
		try setCachingDate(Date().addingTimeInterval(-60))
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
		return DeletionTaskDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskManagerTests"))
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
		try setCachingDate(Date().addingTimeInterval(-60))
		XCTAssertEqual([id], try manager.getIDsOfItemsWithUnreportedEdits())

		let upload = try XCTUnwrap(manager.restartUpload(forItemWithID: id))

		XCTAssertEqual(cloudDate, upload.taskRecord.baseCloudDate)
		XCTAssertEqual(uploadedContentHash, upload.taskRecord.baseContentHash)
		XCTAssertEqual(.isUploading, try getRow(id).statusCode)
		XCTAssert(try manager.getIDsOfItemsWithUnreportedEdits().isEmpty)
	}

	func testUnreportedEditsLeaveOutFutureDatesAndInterruptedImports() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
		try setCachingDate(Date().addingTimeInterval(-60))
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
		try setCachingDate(Date().addingTimeInterval(-60))
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folderURL.path)
		defer {
			try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folderURL.path)
		}

		XCTAssertEqual([otherID], try manager.getIDsOfItemsWithUnreportedEdits())
	}

	/// The system provides the file before an app writes a save, so a download can replace the version that the save is based on.
	func testBaseOfASaveRightAfterAReplacingDownloadIsUnknown() throws {
		let registrations: [(String, (Int64) throws -> Void)] = [
			("save", { _ = try self.register($0) }),
			("unlock", { id in
				try self.setCachingDate(Date().addingTimeInterval(-60))
				_ = try self.manager.restartUpload(forItemWithID: id)
			}),
			("failed registration", { _ = try self.manager.recordFailure(forItemWithID: $0, savedFileURL: self.localURL, error: self.uploadError) })
		]
		for (description, registerSave) in registrations {
			let id = try cacheFile()
			try cacheVersion(ofFileWithID: id)
			try markCachedVersionAsReplacement()

			try registerSave(id)

			let taskRecord = try XCTUnwrap(manager.getTaskRecord(for: id), description)
			XCTAssertNil(taskRecord.baseCloudDate, "\(description): the date of the downloaded version would match")
			XCTAssertNil(taskRecord.baseContentHash, description)
			_ = try manager.finishUpload(of: taskRecord, transfer: transfer())
			try assertBasedOnCachedVersion(register(id).taskRecord, "\(description): the next save would copy this one")
			try removeItem(id)
		}
	}

	/// An editor that kept the file open during a rename saves under the old name, while the entry describes a later download under the new one.
	func testBaseOfASaveUnderAnotherNameThanTheCachedFileHasIsUnknown() throws {
		let composedName = "Erh\u{F6}hung"
		let cachedURL = tmpDirURL.appendingPathComponent(composedName)
		let registrations: [(String, (Int64, URL) throws -> Void)] = [
			("save", { _ = try self.manager.registerUpload(forItemWithID: $0, localURL: $1, lastModifiedDate: Date()) }),
			("failed registration", { _ = try self.manager.recordFailure(forItemWithID: $0, savedFileURL: $1, error: self.uploadError) })
		]
		for (description, registerSave) in registrations {
			for (name, isBaseKnown) in [("File", false), (composedName, true), (composedName.decomposedStringWithCanonicalMapping, true)] {
				let id = try cacheFile()
				try inMemoryDB.write { db in
					try CachedFileDBManager.cacheDownloadedFileInfo(of: DownloadTaskRecord(correspondingItem: id, replaceExisting: false, localURL: cachedURL), lastModifiedDate: cloudDate, contentHash: uploadedContentHash, in: db)
				}

				let savedFileURL = tmpDirURL.appendingPathComponent(name)
				try Data("Edit".utf8).write(to: savedFileURL)
				try registerSave(id, savedFileURL)

				let taskRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
				XCTAssertEqual(isBaseKnown ? cloudDate : nil, taskRecord.baseCloudDate, "\(description): \(name)")
				XCTAssertEqual(isBaseKnown ? uploadedContentHash : nil, taskRecord.baseContentHash, "\(description): \(name)")
				XCTAssertEqual(name, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL.lastPathComponent, "\(description): Retry would send another file")
				try removeItem(id)
			}
		}
	}

	func testFailedRegistrationOfAMissingFileKeepsTheFileThatWaits() throws {
		let id = try cacheFile()
		_ = try register(id)

		_ = try manager.recordFailure(forItemWithID: id, savedFileURL: tmpDirURL.appendingPathComponent("Old Name"), error: uploadError)

		XCTAssertEqual(localURL, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localURL, "Retry would look for the missing file")
	}

	func testLaterAccessForgetsTheReplacedVersionUnlessAnEditWaits() throws {
		let id = try cacheFile()
		try cacheVersion(ofFileWithID: id)
		try markCachedVersionAsReplacement()
		try setCachingDate(Date().addingTimeInterval(-60))

		try cachedFileManager.forgetReplacedVersion(for: id, at: localURL)
		XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: id)?.replacedAnotherVersion, "The edit was written before this access")

		try setCachingDate(Date())
		try cachedFileManager.forgetReplacedVersion(for: id, at: tmpDirURL.appendingPathComponent("Old Name"))
		XCTAssertEqual(true, try cachedFileManager.getLocalCachedFileInfo(for: id)?.replacedAnotherVersion, "The access was given another file")

		try cachedFileManager.forgetReplacedVersion(for: id, at: localURL)
		try assertBasedOnCachedVersion(register(id).taskRecord)
	}

	private func markCachedVersionAsReplacement() throws {
		try inMemoryDB.write { db in
			_ = try LocalCachedFileInfo.updateAll(db, LocalCachedFileInfo.Columns.replacedAnotherVersion.set(to: true))
		}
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
		XCTAssertEqual(cachedFile.localLastModifiedDate, try cachedFileManager.getLocalCachedFileInfo(for: id)?.localLastModifiedDate, "Only the entry's date tells whether the file was edited")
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
		try inMemoryDB.write { db in
			try CachedFileDBManager.cacheDownloadedFileInfo(of: DownloadTaskRecord(correspondingItem: id, replaceExisting: false, localURL: localURL), lastModifiedDate: cloudDate, contentHash: uploadedContentHash, in: db)
		}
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
	private let cloudDate = Date(timeIntervalSince1970: 10)
	private let uploadedContentHash = "UPLOADED"

	private func cloudItemMetadata(size: Int) -> CloudItemMetadata {
		return CloudItemMetadata(name: "File", cloudPath: CloudPath("/File"), itemType: .file, lastModifiedDate: cloudDate, size: size)
	}

	private func transfer(cloudSize: Int = 7, uploadedSize: Int = 7) -> FinishedTransfer {
		return FinishedTransfer(cloudItemMetadata: cloudItemMetadata(size: cloudSize), uploadedSize: uploadedSize, contentHash: uploadedContentHash)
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

	private func register(_ id: Int64, lastModifiedDate: Date? = Date(timeIntervalSince1970: 1)) throws -> RegisteredUpload {
		return try manager.registerUpload(forItemWithID: id, localURL: localURL, lastModifiedDate: lastModifiedDate)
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
