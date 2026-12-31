//
//  MaintenanceManagerTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 18.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import CryptomatorCommonCore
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

		checkThrowsRunningTaskError(try manager.enableMaintenanceMode(operationID: "B", requiring: .noOpenTask) { XCTFail("Locked the vault during another operation") })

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
		try manager.enableMaintenanceMode(operationID: "A", requiring: .noOpenTask) {}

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
		XCTAssertThrowsError(try manager.enableMaintenanceMode(operationID: "A", requiring: .noOpenTask) { throw CocoaError(.featureUnsupported) }) { error in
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

	/// Unlike an upload, a listing counts only for `noOpenTask`.
	func testPerformWhileNoTaskRunsIsRefusedWhileAListingRuns() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try itemEnumerationTaskManager.createTask(for: itemMetadata, pageToken: nil)

		checkThrowsRunningTaskError(try manager.performWhileNoTaskRuns { XCTFail("Ran while a listing runs") })
	}

	func testPerformWhileNoTaskRunsKeepsOtherConnectionsFromAddingATask() throws {
		let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer {
			for suffix in ["", "-wal", "-shm"] {
				try? FileManager.default.removeItem(atPath: databaseURL.path + suffix)
			}
		}
		let database = try DatabasePool(path: databaseURL.path)
		try DatabaseHelper.migrate(database)
		let otherDatabase = try DatabasePool(path: databaseURL.path)
		func addTask() throws {
			try otherDatabase.write { db in
				try ItemEnumerationTaskRecord(correspondingItem: NSFileProviderItemIdentifier.rootContainerDatabaseValue, pageToken: nil).insert(db)
			}
		}

		try MaintenanceDBManager(database: database).performWhileNoTaskRuns {
			XCTAssertThrowsError(try addTask()) { XCTAssertEqual(.SQLITE_BUSY, ($0 as? DatabaseError)?.resultCode, "\($0)") }
		}

		XCTAssertNoThrow(try addTask())
	}

	func testPerformWhileNoTaskRunsLeavesTheMaintenanceModeOfAnOperation() throws {
		try manager.enableMaintenanceMode(operationID: "A", requiring: .noOpenTask) {}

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
		try assertRefusesMaintenanceMode()
	}

	func testEnablingWhileATaskRunsLeavesTheVaultUnlocked() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)

		checkThrowsRunningTaskError(try manager.enableMaintenanceMode(operationID: "A", requiring: .noOpenTask) { XCTFail("Locked the vault while a task runs") })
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
		try assertRefusesMaintenanceMode()
	}

	func testPreventEnablingMaintenanceModeForRunningDeletionTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try deletionTaskManager.createTask(for: itemMetadata, cloudPath: CloudPath("/").appendingPathComponent(itemMetadata.name))
		try assertRefusesMaintenanceMode()
	}

	func testPreventEnablingMaintenanceModeForRunningItemEnumerationTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try itemEnumerationTaskManager.createTask(for: itemMetadata, pageToken: nil)
		try assertRefusesMaintenanceMode()
	}

	func testPreventEnablingMaintenanceModeForRunningDownloadTask() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		_ = try downloadTaskManager.createTask(for: itemMetadata, localURL: XCTUnwrap(URL(string: "/Test")), onURLSessionTaskCreation: nil)
		try assertRefusesMaintenanceMode()
	}

	// MARK: - Requirements of a locked vault

	func testOnlyWaitingChangesRefuseAMoveOfALockedVault() throws {
		let openTasks: [(String, (ItemMetadata) throws -> Void)] = [
			("upload", { try self.inMemoryDB.insertUploadTaskRecord(for: $0) }),
			("failed upload", { try self.inMemoryDB.insertUploadTaskRecord(for: $0, error: NSError(domain: "Test", code: -100)) }),
			("move", { _ = try self.reparentTaskManager.admitMove($0, sourceCloudPath: CloudPath("/Test"), targetCloudPath: CloudPath("/Foo"), newParentID: 1, newName: "Foo") }),
			("folder creation", { _ in try self.cachePlaceholderFolder(statusCode: .isUploading) }),
			("failed folder creation", { _ in try self.cachePlaceholderFolder(statusCode: .uploadError) }),
			("deletion", { _ = try self.deletionTaskManager.createTask(for: $0, cloudPath: CloudPath("/Test")) }),
			("listing", { _ = try self.itemEnumerationTaskManager.createTask(for: $0, pageToken: nil) }),
			("download", { _ = try self.downloadTaskManager.createTask(for: $0, localURL: URL(fileURLWithPath: "/Test"), onURLSessionTaskCreation: nil) })
		]
		for (description, createTask) in openTasks {
			try setUpWithError()
			let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			try itemMetadataManager.cacheMetadata(itemMetadata)
			try createTask(itemMetadata)

			if ["upload", "move", "folder creation", "deletion"].contains(description) {
				XCTAssertThrowsError(try manager.enableMaintenanceMode(operationID: "A", requiring: .noWaitingChange) { XCTFail("Locked the vault: \(description)") }, description) { error in
					XCTAssertEqual(.waitingChanges, error as? MaintenanceModeError, description)
				}
				try assertState(isEnabled: false, operationID: nil)
			} else {
				XCTAssertNoThrow(try manager.enableMaintenanceMode(operationID: "A", requiring: .noWaitingChange) {}, description)
				try manager.disableMaintenanceMode(operationID: "A")
			}
			XCTAssertNoThrow(try manager.enableMaintenanceMode(operationID: "A", requiring: .none) {}, description)
		}
	}

	private func cachePlaceholderFolder(statusCode: ItemStatus) throws {
		try itemMetadataManager.cacheMetadata(ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: statusCode, isPlaceholderItem: true))
	}

	/// Users send this log to support, so it must hold no name. It must say what refused the operation even if the debug mode is off.
	func testRefusalIsLoggedWithTheOpenTasks() throws {
		let itemMetadata = ItemMetadata(name: "Secret", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		_ = try itemEnumerationTaskManager.createTask(for: itemMetadata, pageToken: nil)
		try cachePlaceholderFolder(statusCode: .isUploading)

		let logger = try CapturingLogger.capture {
			checkThrowsRunningTaskError(try manager.enableMaintenanceMode())
			XCTAssertThrowsError(try manager.enableMaintenanceMode(operationID: "A", requiring: .noWaitingChange) {})
		}

		let openTasks = "already enabled: no, open tasks: 1 upload(s), 0 move(s), 0 deletion(s), 1 listing(s), 0 download(s)"
		let refusals = logger.messages(with: .error).filter { $0.contains(openTasks) }
		XCTAssertEqual([false, true], refusals.map { $0.hasSuffix(", 1 creation(s)") }, "\(logger.messages)")
		XCTAssertFalse(logger.messages.contains { $0.contains("Secret") }, "\(logger.messages)")
	}

	func testEveryRequirementIsRefusedDuringAnotherOperation() throws {
		let itemMetadata = ItemMetadata(name: "Test", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		try inMemoryDB.insertUploadTaskRecord(for: itemMetadata)
		try manager.enableMaintenanceMode(operationID: "A", requiring: .none) {}

		for requirement in [MaintenanceRequirement.none, .noWaitingChange] {
			checkThrowsRunningTaskError(try manager.enableMaintenanceMode(operationID: "B", requiring: requirement) { XCTFail("Locked the vault during another operation") })
			try assertState(isEnabled: true, operationID: "A")
		}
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

	func checkThrowsRunningTaskError<T>(_ expression: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertThrowsError(try expression(), file: file, line: line) { error in
			guard case MaintenanceModeError.runningCloudTask = error else {
				XCTFail("Threw the wrong error: \(error)", file: file, line: line)
				return
			}
		}
	}

	private func assertRefusesMaintenanceMode(file: StaticString = #filePath, line: UInt = #line) throws {
		checkThrowsRunningTaskError(try manager.enableMaintenanceMode(), file: file, line: line)
		try assertState(isEnabled: false, operationID: nil, file: file, line: line)
	}
}
