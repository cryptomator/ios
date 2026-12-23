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
		deletionTaskManager = DeletionTaskDBManager(database: inMemoryDB, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "MaintenanceManagerTests"))
		itemEnumerationTaskManager = try ItemEnumerationTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
		downloadTaskManager = try DownloadTaskDBManager(database: inMemoryDB, itemMetadataManager: ItemMetadataDBManager(database: inMemoryDB))
	}

	func testIsMaintenanceModeEnabledReflectsFlag() throws {
		XCTAssertFalse(try manager.isMaintenanceModeEnabled())
		try manager.enableMaintenanceMode()
		XCTAssert(try manager.isMaintenanceModeEnabled())
		try manager.disableMaintenanceMode()
		XCTAssertFalse(try manager.isMaintenanceModeEnabled())
	}

	func testPreventEnablingMaintenanceModeTwice() throws {
		try manager.enableMaintenanceMode()

		XCTAssertThrowsError(try manager.enableMaintenanceMode()) { error in
			XCTAssertEqual(.runningCloudTask, error as? MaintenanceModeError)
		}
	}

	func testDatabaseErrorIsReportedAsVaultDatabaseError() throws {
		try inMemoryDB.write { db in
			try db.execute(sql: "PRAGMA query_only = ON")
		}

		XCTAssertThrowsError(try manager.enableMaintenanceMode()) { error in
			XCTAssert((error as? VaultDatabaseError)?.underlyingError is DatabaseError, "\(error)")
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
		try checkThrowsMaintenanceError(downloadTaskManager.createTask(for: itemMetadata, replaceExisting: true, localURL: XCTUnwrap(URL(string: "/Test")), onURLSessionTaskCreation: nil))
	}

	// MARK: - Prevent enabling maintenance mode for running tasks

	func testPreventEnablingMaintenanceModeForRunningUploadTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		try assertOnlyFalseAllowedForInsertOrUpdate()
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
		_ = try downloadTaskManager.createTask(for: itemMetadata, replaceExisting: false, localURL: XCTUnwrap(URL(string: "/Test")), onURLSessionTaskCreation: nil)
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
		try manager.disableMaintenanceMode()

		// Allow UPDATE with false
		try manager.disableMaintenanceMode()

		// Prevent UPDATE with true
		try checkThrowsRunningTaskError(manager.enableMaintenanceMode())
	}
}
