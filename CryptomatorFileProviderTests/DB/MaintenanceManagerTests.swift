//
//  MaintenanceManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 18.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class MaintenanceManagerTests: XCTestCase {
	var manager: MaintenanceDBManager!
	var itemMetadataManager: ItemMetadataDBManager!
	var uploadTaskManager: UploadTaskDBManager!
	var reparentTaskManager: ReparentTaskDBManager!
	var deletionTaskManager: DeletionTaskDBManager!
	var itemEnumerationTaskManager: ItemEnumerationTaskDBManager!
	var downloadTaskManager: DownloadTaskDBManager!
	var inMemoryDB: DatabaseQueue!

	override func setUpWithError() throws {
		inMemoryDB = try DatabaseQueue()
		try DatabaseHelper.migrate(inMemoryDB)
		manager = MaintenanceDBManager(database: inMemoryDB)
		itemMetadataManager = ItemMetadataDBManager(database: inMemoryDB)
		uploadTaskManager = UploadTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
		reparentTaskManager = try ReparentTaskDBManager(database: inMemoryDB)
		deletionTaskManager = DeletionTaskDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "MaintenanceManagerTests"), storageFolder: StorageFolder(url: FileManager.default.temporaryDirectory))
		itemEnumerationTaskManager = try ItemEnumerationTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
		downloadTaskManager = try DownloadTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
	}

	func testIsMaintenanceModeEnabledReflectsFlag() throws {
		XCTAssertFalse(try manager.isMaintenanceModeEnabled())
		try manager.enableMaintenanceMode()
		XCTAssert(try manager.isMaintenanceModeEnabled())
		try manager.disableMaintenanceMode(operationID: "Test")
		XCTAssertFalse(try manager.isMaintenanceModeEnabled())
	}

	func testPreventEnablingMaintenanceModeTwice() throws {
		try manager.enableMaintenanceMode()

		checkThrowsRunningTaskError(try manager.enableMaintenanceMode(operationID: "B") { XCTFail("Locked the vault during another operation") })

		try assertState(isEnabled: true, operationID: "Test")
	}

	func testDatabaseErrorIsReportedAsVaultDatabaseError() throws {
		try inMemoryDB.write { db in
			try db.execute(sql: "PRAGMA query_only = ON")
		}

		XCTAssertThrowsError(try manager.enableMaintenanceMode()) { error in
			XCTAssert((error as? VaultDatabaseError)?.underlyingError is DatabaseError, "\(error)")
		}
	}

	// MARK: - Operation IDs

	func testOnlyTheMatchingIDDisablesMaintenanceMode() throws {
		try manager.enableMaintenanceMode(operationID: "A") {}

		try manager.disableMaintenanceMode(operationID: "B")
		try manager.disableMaintenanceMode(operationID: nil)
		try assertState(isEnabled: true, operationID: "A")

		try manager.disableMaintenanceMode(operationID: "A")
		try assertState(isEnabled: false, operationID: nil)
	}

	/// An earlier app version can leave the maintenance mode enabled before the update adds the column.
	func testMissingIDDisablesOnlyMaintenanceModeFromAnEarlierVersion() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
		try database.write { db in
			try db.execute(sql: "INSERT INTO maintenanceMode (id, flag) VALUES (1, 1)")
		}
		try DatabaseHelper.migrate(database)
		manager = MaintenanceDBManager(database: database)
		try assertState(isEnabled: true, operationID: nil)

		try manager.disableMaintenanceMode(operationID: "A")
		try assertState(isEnabled: true, operationID: nil)

		try manager.disableMaintenanceMode(operationID: nil)
		try assertState(isEnabled: false, operationID: nil)
	}

	func testFailedLockLeavesMaintenanceModeDisabled() throws {
		XCTAssertThrowsError(try manager.enableMaintenanceMode(operationID: "A") { throw CocoaError(.featureUnsupported) }) { error in
			XCTAssertEqual(.featureUnsupported, (error as? CocoaError)?.code)
		}
		try assertState(isEnabled: false, operationID: nil)
	}

	private func assertState(isEnabled: Bool, operationID: String?, file: StaticString = #filePath, line: UInt = #line) throws {
		let state = try manager.maintenanceState()
		XCTAssertEqual(isEnabled, state.isEnabled, file: file, line: line)
		XCTAssertEqual(operationID, state.operationID, file: file, line: line)
	}

	// MARK: - performWhileNoTaskRuns

	func testPerformWhileNoTaskRunsStoresNothing() throws {
		var runCount = 0
		try manager.performWhileNoTaskRuns { runCount += 1 }
		XCTAssertEqual(1, runCount)
		XCTAssertEqual(0, try countEntries())

		XCTAssertThrowsError(try manager.performWhileNoTaskRuns { throw CocoaError(.featureUnsupported) }) { error in
			XCTAssertEqual(.featureUnsupported, (error as? CocoaError)?.code)
		}
		XCTAssertEqual(0, try countEntries())
	}

	func testPerformWhileNoTaskRunsIsRefusedWhileATaskRuns() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)

		checkThrowsRunningTaskError(try manager.performWhileNoTaskRuns { XCTFail("Ran while a task runs") })
	}

	func testPerformWhileNoTaskRunsLeavesTheMaintenanceModeOfAnOperation() throws {
		try manager.enableMaintenanceMode(operationID: "A") {}

		checkThrowsRunningTaskError(try manager.performWhileNoTaskRuns { XCTFail("Ran during an operation") })

		try assertState(isEnabled: true, operationID: "A")
	}

	private func countEntries() throws -> Int {
		return try inMemoryDB.read { db in
			try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM maintenanceMode") ?? 0
		}
	}

	// MARK: - Prevent the creation of New tasks when in maintenance mode

	func testPreventCreatingUploadTasks() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		// Prevent INSERT
		try manager.enableMaintenanceMode()
		try checkThrowsMaintenanceError(uploadTaskManager.registerUpload(forItemWithID: XCTUnwrap(itemMetadata.id), localURL: URL(fileURLWithPath: "/Test"), lastModifiedDate: nil))
	}

	func testPreventCreatingReparentTasks() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		// Prevent INSERT
		try manager.enableMaintenanceMode()
		try checkThrowsMaintenanceError(reparentTaskManager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: CloudPath("/Foo"), newParentID: 1, newName: "Foo"))
	}

	func testPreventCreatingDeletionTasks() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		// Prevent INSERT
		try manager.enableMaintenanceMode()
		try checkThrowsMaintenanceError(deletionTaskManager.createTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name)))
	}

	func testPreventCreatingItemEnumerationTasks() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		// Prevent INSERT
		try manager.enableMaintenanceMode()
		try checkThrowsMaintenanceError(itemEnumerationTaskManager.createTask(for: itemMetadata, pageToken: nil))
	}

	func testPreventCreatingDownloadTasks() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)

		// Prevent INSERT
		try manager.enableMaintenanceMode()
		try checkThrowsMaintenanceError(downloadTaskManager.createTask(for: itemMetadata, localURL: XCTUnwrap(URL(string: "/Test")), onURLSessionTaskCreation: nil))
	}

	// MARK: - Prevent enabling maintenance mode for running tasks

	func testPreventEnablingMaintenanceModeForRunningUploadTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		try assertOnlyFalseAllowedForInsertOrUpdate()
	}

	func testEnablingWhileATaskRunsLeavesTheVaultUnlocked() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)

		checkThrowsRunningTaskError(try manager.enableMaintenanceMode(operationID: "A") { XCTFail("Locked the vault while a task runs") })
	}

	func testAllowMaintenanceModeForFailedUploadTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata, error: NSError(domain: "Test", code: -100, userInfo: nil))
		try manager.enableMaintenanceMode()
	}

	func testPreventEnablingMaintenanceModeForRunningReparentTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try reparentTaskManager.admitMove(itemMetadata, sourceCloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name), targetCloudPath: CloudPath("/Foo"), newParentID: 1, newName: "Foo")
		try assertOnlyFalseAllowedForInsertOrUpdate()
	}

	func testPreventEnablingMaintenanceModeForRunningDeletionTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try deletionTaskManager.createTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		try assertOnlyFalseAllowedForInsertOrUpdate()
	}

	func testPreventEnablingMaintenanceModeForRunningItemEnumerationTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try itemEnumerationTaskManager.createTask(for: itemMetadata, pageToken: nil)
		try assertOnlyFalseAllowedForInsertOrUpdate()
	}

	func testPreventEnablingMaintenanceModeForRunningDownloadTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try downloadTaskManager.createTask(for: itemMetadata, localURL: XCTUnwrap(URL(string: "/Test")), onURLSessionTaskCreation: nil)
		try assertOnlyFalseAllowedForInsertOrUpdate()
	}

	func checkThrowsMaintenanceError<T>(_ expression: @autoclosure () throws -> T) {
		XCTAssertThrowsError(try expression()) { error in
			guard let databaseError = error as? DatabaseError else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssertEqual("Maintenance Mode", databaseError.message)
		}
	}

	func checkThrowsRunningTaskError<T>(_ expression: @autoclosure () throws -> T) {
		XCTAssertThrowsError(try expression()) { error in
			guard case MaintenanceModeError.runningCloudTask = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
	}

	func assertOnlyFalseAllowedForInsertOrUpdate() throws {
		// Prevent INSERT true
		try checkThrowsRunningTaskError(manager.enableMaintenanceMode())

		// Allow INSERT false
		XCTAssertEqual(0, try countEntries())
		try inMemoryDB.write { db in
			try db.execute(sql: "INSERT INTO maintenanceMode (id, flag) VALUES (1, 0)")
		}

		// Allow UPDATE with false
		try inMemoryDB.write { db in
			try db.execute(sql: "UPDATE maintenanceMode SET flag = 0")
			XCTAssertEqual(1, db.changesCount)
		}

		// Prevent UPDATE with true
		try checkThrowsRunningTaskError(manager.enableMaintenanceMode())
	}
}
