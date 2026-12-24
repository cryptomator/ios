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
		_ = try manager.recordFailure(of: firstRecord, error: uploadError, cloudItemMetadata: nil)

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
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, cloudItemMetadata: nil)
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
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, cloudItemMetadata: nil)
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
		_ = try manager.recordFailure(of: registeredRecord, error: uploadError, cloudItemMetadata: nil)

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

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 7), uploadedSize: 7))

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

		_ = try manager.finishUpload(of: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 8), uploadedSize: 7)

		XCTAssertEqual(.isUploaded, try getRow(id).statusCode)
		XCTAssertNil(try manager.getTaskRecord(for: id))
		let cachedFile = try XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id))
		XCTAssertNil(cachedFile.lastModifiedDate)
		XCTAssert(FileManager.default.fileExists(atPath: localURL.path))
	}

	func testSaveDuringTheUploadSurvivesItsSuccess() throws {
		try assertSaveSurvives { try self.manager.finishUpload(of: $0, cloudItemMetadata: self.cloudItemMetadata(size: 7), uploadedSize: 7) }
	}

	func testSaveDuringTheUploadSurvivesASizeMismatch() throws {
		try assertSaveSurvives { try self.manager.finishUpload(of: $0, cloudItemMetadata: self.cloudItemMetadata(size: 8), uploadedSize: 7) }
	}

	func testSaveDuringTheUploadSurvivesItsFailure() throws {
		try assertSaveSurvives { try self.manager.recordFailure(of: $0, error: self.uploadError, cloudItemMetadata: nil) }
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
		_ = try manager.recordFailure(forItemWithID: id, error: NSFileProviderError(.noSuchItem) as NSError)

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 7), uploadedSize: 7))

		XCTAssertEqual(.uploadError, itemMetadata.statusCode)
		XCTAssertEqual(true, try manager.getTaskRecord(for: id)?.failed(with: .noSuchItem))
	}

	func testFailureWithoutAttemptCreatesARecordWhenThereIsNone() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)

		XCTAssertEqual(.uploadError, try manager.recordFailure(forItemWithID: id, error: uploadError)?.statusCode)

		let taskRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
		XCTAssert(taskRecord.failed(with: .serverUnreachable))
		XCTAssertNotNil(taskRecord.attemptID)
	}

	func testClaimThatFailsOutsideMaintenanceModeThrows() throws {
		let id = try cacheFile()
		let failedRecord = try register(id).taskRecord
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, cloudItemMetadata: nil)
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

		let itemMetadata = try XCTUnwrap(manager.finishUpload(of: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 7), uploadedSize: 7))

		XCTAssertFalse(itemMetadata.isPlaceholderItem)
		XCTAssertEqual(7, itemMetadata.size)
		XCTAssertEqual(.isUploaded, itemMetadata.statusCode)
		XCTAssertEqual(cloudDate, try cachedFileManager.getLocalCachedFileInfo(for: id)?.lastModifiedDate)
	}

	func testFailureWhoseRecordIsGoneRecordsNothing() throws {
		let id = try cacheFile()
		_ = try register(id)
		let taskRecord = try claim(id)
		_ = try manager.finishUpload(of: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 7), uploadedSize: 7)

		XCTAssertEqual(.isUploaded, try manager.recordFailure(of: taskRecord, error: uploadError, cloudItemMetadata: nil)?.statusCode)

		XCTAssertNil(try manager.getTaskRecord(for: id))
	}

	func testFailedBookkeepingLetsTheNewerSaveReplaceTheUploadedFile() throws {
		let id = try cacheFile(statusCode: .isUploading, isPlaceholderItem: true)
		_ = try register(id)
		let earlierRecord = try claim(id)
		let save = try register(id)

		_ = try manager.recordFailure(of: earlierRecord, error: uploadError, cloudItemMetadata: cloudItemMetadata(size: 7))

		let claimedUpload = try XCTUnwrap(manager.claimUpload(forItemWithID: save.taskRecord.correspondingItem))
		XCTAssertEqual(save.taskRecord.attemptID, claimedUpload.taskRecord.attemptID)
		XCTAssertFalse(claimedUpload.itemMetadata.isPlaceholderItem, "The save's upload would collide with the item's own cloud file")
	}

	func testChangesMadeDuringTheUploadSurviveItsSuccess() throws {
		try assertChangesSurvive { try self.manager.finishUpload(of: $0, cloudItemMetadata: self.cloudItemMetadata(size: 7), uploadedSize: 7) }
	}

	func testChangesMadeDuringTheUploadSurviveItsFailure() throws {
		try assertChangesSurvive { try self.manager.recordFailure(of: $0, error: self.uploadError, cloudItemMetadata: self.cloudItemMetadata(size: 7)) }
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
		_ = try manager.recordFailure(of: failedRecord, error: uploadError, cloudItemMetadata: nil)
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
		let itemMetadata = ItemMetadata(name: "File", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		try database.write { db in
			try itemMetadata.insert(db)
			try db.execute(sql: "INSERT INTO uploadTasks (correspondingItem, lastFailedUploadDate, uploadErrorCode, uploadErrorDomain, uploadStartedAt) VALUES (?, ?, ?, ?, ?)", arguments: [itemMetadata.id, Date(), uploadError.code, uploadError.domain, Date()])
		}
		let id = try XCTUnwrap(itemMetadata.id)

		try DatabaseHelper.migrate(database)

		let manager = UploadTaskDBManager(database: database, itemMetadataManager: ItemMetadataDBManager(database: database))
		let migratedRecord = try XCTUnwrap(manager.getTaskRecord(for: id))
		XCTAssertNil(migratedRecord.attemptID)
		XCTAssertFalse(migratedRecord.comparesWithCloud)
		XCTAssertNil(migratedRecord.baseCloudDate)
		XCTAssertEqual([id], try manager.getRetryableUploadTaskRecords().map(\.correspondingItem))
		XCTAssertEqual(.uploadError, try manager.recordFailure(of: migratedRecord, error: uploadError, cloudItemMetadata: nil)?.statusCode)
		try CachedFileDBManager(database: database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "UploadTaskManagerTests")).cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: nil)
		let retriedUpload = try XCTUnwrap(manager.restartUpload(of: migratedRecord))
		XCTAssertNotNil(retriedUpload.taskRecord.attemptID)
		XCTAssert(retriedUpload.taskRecord.comparesWithCloud)
		XCTAssertNil(retriedUpload.taskRecord.baseCloudDate)
		XCTAssertEqual(.isUploading, retriedUpload.itemMetadata.statusCode)
	}

	// MARK: - Comparison with the Cloud

	func testSaveInAnUnlockedVaultIsNotComparedButKeepsTheCloudDateItIsBasedOn() throws {
		let id = try cacheFile()
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: cloudDate)

		let taskRecord = try register(id).taskRecord

		XCTAssertFalse(taskRecord.comparesWithCloud)
		XCTAssertEqual(cloudDate, taskRecord.baseCloudDate, "Took the file's own date")
		try assertStored(taskRecord)
	}

	func testEveryAttemptAfterAFailureIsComparedWithTheSameBase() throws {
		let laterAttempts: [(String, (Int64, UploadTaskRecord) throws -> RegisteredUpload?)] = [
			("save", { id, _ in try self.register(id) }),
			("restart of the item", { id, _ in try self.manager.restartUpload(forItemWithID: id) }),
			("restart of the attempt", { _, taskRecord in try self.manager.restartUpload(of: taskRecord) }),
			("claim", { _, taskRecord in try self.manager.claimUpload(forItemWithID: taskRecord.correspondingItem) })
		]
		for (description, startLaterAttempt) in laterAttempts {
			let id = try cacheFile()
			try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: cloudDate)
			let failedRecord = try register(id).taskRecord
			_ = try manager.recordFailure(of: failedRecord, error: uploadError, cloudItemMetadata: nil)

			let taskRecord = try XCTUnwrap(startLaterAttempt(id, failedRecord), description).taskRecord
			XCTAssert(taskRecord.comparesWithCloud, description)
			XCTAssertEqual(cloudDate, taskRecord.baseCloudDate, description)
			try assertStored(taskRecord)

			let savedRecord = try register(id).taskRecord
			XCTAssert(savedRecord.comparesWithCloud, "\(description), then a save")
			XCTAssertEqual(cloudDate, savedRecord.baseCloudDate, "\(description), then a save")
			try removeItem(id)
		}
	}

	/// Without an unreported edit, so that only the interruption calls for the comparison.
	func testRestartOfAnInterruptedUploadIsCompared() throws {
		let restarts: [(String, (UploadTaskRecord) throws -> RegisteredUpload?)] = [
			("restart of the item", { try self.manager.restartUpload(forItemWithID: $0.correspondingItem) }),
			("restart of the attempt", { try self.manager.restartUpload(of: $0) })
		]
		for (description, restart) in restarts {
			let id = try cacheFile()
			try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: cloudDate)
			let interruptedRecord = try register(id).taskRecord
			XCTAssertFalse(interruptedRecord.comparesWithCloud)
			XCTAssertNil(try cachedFileManager.getLocalCachedFileInfo(for: id)?.unreportedEditDate(ofFileAt: localURL))

			let taskRecord = try XCTUnwrap(restart(interruptedRecord), description).taskRecord

			XCTAssert(taskRecord.comparesWithCloud, description)
			XCTAssertEqual(cloudDate, taskRecord.baseCloudDate, description)
			try assertStored(taskRecord)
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

		XCTAssert(upload.taskRecord.comparesWithCloud)
		XCTAssertEqual(cloudDate, upload.taskRecord.baseCloudDate)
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

	func testSaveDuringAnUploadIsBasedOnTheUploadedVersion() throws {
		for (cloudSize, expectedDate) in [(7, cloudDate), (8, nil)] as [(Int, Date?)] {
			let id = try cacheFile()
			try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: Date(timeIntervalSince1970: 5))
			let earlierRecord = try register(id).taskRecord
			_ = try register(id)

			_ = try manager.finishUpload(of: earlierRecord, cloudItemMetadata: cloudItemMetadata(size: cloudSize), uploadedSize: 7)

			XCTAssertEqual(expectedDate, try XCTUnwrap(manager.getTaskRecord(for: id)).baseCloudDate)
			try removeItem(id)
		}
	}

	func testFailedRegistrationKeepsTheCloudDateThatTheSaveIsBasedOn() throws {
		let id = try cacheFile()
		try cachedFileManager.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: cloudDate)

		_ = try manager.recordFailure(forItemWithID: id, error: uploadError)

		XCTAssertEqual(cloudDate, try XCTUnwrap(manager.getTaskRecord(for: id)).baseCloudDate)
	}

	/// `cachedFiles` has no cascade, so its row goes first.
	private func removeItem(_ id: Int64) throws {
		_ = try inMemoryDB.write { db in
			try LocalCachedFileInfo.deleteOne(db, key: id)
		}
		try itemMetadataManager.removeItemMetadata(with: id)
	}

	private func assertStored(_ taskRecord: UploadTaskRecord, file: StaticString = #filePath, line: UInt = #line) throws {
		let storedRecord = try XCTUnwrap(manager.getTaskRecord(for: taskRecord.correspondingItem), file: file, line: line)
		XCTAssertEqual(taskRecord.comparesWithCloud, storedRecord.comparesWithCloud, file: file, line: line)
		XCTAssertEqual(taskRecord.baseCloudDate, storedRecord.baseCloudDate, file: file, line: line)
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

	private func cloudItemMetadata(size: Int) -> CloudItemMetadata {
		return CloudItemMetadata(name: "File", cloudPath: CloudPath("/File"), itemType: .file, lastModifiedDate: cloudDate, size: size)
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
		_ = try manager.finishUpload(of: taskRecord, cloudItemMetadata: cloudItemMetadata(size: 7), uploadedSize: uploadedSize)
		return taskRecord
	}

	private func getRow(_ id: Int64) throws -> ItemMetadata {
		return try XCTUnwrap(itemMetadataManager.getCachedMetadata(for: id))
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
