//
//  DatabaseHelperTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import GRDB
import os
import XCTest
@testable import CryptomatorFileProvider

class DatabaseHelperTests: XCTestCase {
	private var tmpDirURL: URL!

	override func setUpWithError() throws {
		tmpDirURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: tmpDirURL, withIntermediateDirectories: true)
	}

	override func tearDownWithError() throws {
		try FileManager.default.removeItem(at: tmpDirURL)
	}

	func testBridgedErrorIsRecognizableAndHoldsNoDatabaseDetails() {
		// A directory can't be opened as a database.
		XCTAssertThrowsError(try DatabaseHelper.default.getMigratedDB(at: tmpDirURL, purposeIdentifier: "DatabaseHelperTests")) { error in
			XCTAssert((error as? VaultDatabaseError)?.underlyingError is DatabaseError, "\(error)")
			let bridgedError = XPCErrorHelper.bridgeError(error)
			XCTAssertEqual(VaultDatabaseError.errorDomain, bridgedError.domain)
			XCTAssertEqual(LocalizedString.getValue("fileProvider.error.vaultDatabase"), bridgedError.localizedDescription)
			XCTAssertFalse(String(describing: bridgedError.userInfo).contains("SQLite"), "\(bridgedError.userInfo)")
		}
	}

	func testFinishedUploadPostsACacheChange() throws {
		try assertPostsACacheChange { db, itemID in
			try UploadTaskRecord.deleteOne(db, key: itemID)
		}
	}

	func testCachedFilePostsACacheChange() throws {
		try assertPostsACacheChange { db, itemID in
			try LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: itemID, localLastModifiedDate: Date(), localURL: URL(fileURLWithPath: "/test.txt")).insert(db)
		}
	}

	func testOtherLocalFilePostsACacheChange() throws {
		try assertPostsACacheChange { db, itemID in
			try OtherLocalFile(cachedFile: LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: itemID, localLastModifiedDate: Date(), localURL: URL(fileURLWithPath: "/test.txt"))).insert(db)
		}
	}

	private func assertPostsACacheChange(_ change: (Database, _ itemID: Int64) throws -> Void) throws {
		let database = try DatabaseHelper.default.getMigratedDB(at: tmpDirURL.appendingPathComponent("db.sqlite"), purposeIdentifier: "DatabaseHelperTests")
		let itemMetadata = ItemMetadata(name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try database.write { db in
			try itemMetadata.save(db)
			try UploadTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), uploadStartedAt: Date()).insert(db)
		}

		let cacheChange = expectation(description: "Cache change posted")
		cacheChange.assertForOverFulfill = false
		let subscription = CacheChangeNotification.publisher.sink { cacheChange.fulfill() }
		try database.write { db in
			try change(db, XCTUnwrap(itemMetadata.id))
		}
		wait(for: [cacheChange], timeout: 120)
		subscription.cancel()
	}

	/// The first run fails at recording v5, the second at a column that the other pool has already added for v6.
	func testMigrationSucceedsWhenAnotherPoolIsAheadTwice() throws {
		try assertMigrationSucceeds(from: "v4", whileAnotherPoolWrites: [{ db in
			try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v5')")
		}, { db in
			try db.alter(table: "uploadTasks") { table in
				table.add(column: "attemptID", .blob)
			}
			try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v6')")
		}])
	}

	/// Rebuilding the table of v5 succeeds a second time, so only recording the migration fails.
	func testMigrationSucceedsWhenAnotherPoolRebuildsTheTableFirst() throws {
		try assertMigrationSucceeds(from: "v4", whileAnotherPoolWrites: [{ db in
			try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v5')")
		}])
	}

	func testPermanentlyFailingMigrationRunsOnce() throws {
		let (database, runCount) = try createDatabase(migratedUpTo: "v5")
		try addOperationIDColumn(to: database)

		XCTAssertThrowsError(try DatabaseHelper.migrate(database)) { error in
			XCTAssertEqual("duplicate column name: operationID", (error as? DatabaseError)?.message)
		}
		XCTAssertEqual(1, runCount.withLock { $0 })
	}

	/// The first run applies one migration and then fails at the next.
	func testMigrationThatFailsPermanentlyAfterProgressEnds() throws {
		let (database, runCount) = try createDatabase(migratedUpTo: "v4")
		try addOperationIDColumn(to: database)

		XCTAssertThrowsError(try DatabaseHelper.migrate(database)) { error in
			XCTAssertEqual("duplicate column name: operationID", (error as? DatabaseError)?.message)
		}
		XCTAssertEqual(2, runCount.withLock { $0 })
	}

	/// Every run would wait for the busy timeout.
	func testMigrationOfALockedDatabaseRunsOnce() throws {
		let (database, runCount) = try createDatabase(migratedUpTo: "v5")
		let otherPool = try DatabasePool(path: database.path)

		try otherPool.write { _ in
			XCTAssertThrowsError(try DatabaseHelper.migrate(database)) { error in
				XCTAssertEqual(.SQLITE_BUSY, (error as? DatabaseError)?.resultCode, "\(error)")
			}
		}
		XCTAssertEqual(1, runCount.withLock { $0 })
	}

	/// The error ends up in the log that users can export.
	func testFailedMigrationKeepsItemNamesOutOfItsError() throws {
		let (database, _) = try createDatabase(migratedUpTo: "v5")
		try database.writeWithoutTransaction { db in
			try db.execute(sql: "PRAGMA foreign_keys = OFF")
			try db.execute(sql: "INSERT INTO itemMetadata (name, type, parentID, statusCode, isPlaceholderItem, isMaybeOutdated) VALUES ('Secret.txt', 'file', 999, 'isUploaded', 0, 0)")
			try db.execute(sql: "PRAGMA foreign_keys = ON")
		}

		XCTAssertThrowsError(try DatabaseHelper.migrate(database)) { error in
			XCTAssertEqual(.SQLITE_CONSTRAINT_FOREIGNKEY, (error as? DatabaseError)?.extendedResultCode, "\(error)")
			XCTAssertFalse("\(error)".contains("Secret"), "\(error)")
		}
	}

	func testMigrationMarksNoFolderAsGoneAndClearsTheErrorOfFoldersInTheCloud() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
		let (folderID, placeholderFolderID, fileID) = try database.write { db in
			try (
				db.insertItemMetadataAtV5(name: "Folder", type: .folder, statusCode: .uploadError),
				db.insertItemMetadataAtV5(name: "Placeholder", type: .folder, statusCode: .uploadError, isPlaceholderItem: true),
				db.insertItemMetadataAtV5(name: "File", type: .file, statusCode: .uploadError)
			)
		}

		try DatabaseHelper.migrate(database)

		let rows = try database.read { try ItemMetadata.fetchAll($0) }
		XCTAssertEqual(4, rows.count)
		XCTAssertFalse(rows.contains(where: \.isGoneFromTheCloud))
		let statusCodes = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.statusCode) })
		XCTAssertEqual(.isUploaded, statusCodes[folderID])
		XCTAssertEqual(.uploadError, statusCodes[placeholderFolderID])
		XCTAssertEqual(.uploadError, statusCodes[fileID])
	}

	func testMigrationKeepsCachedFilesAndTheirRecordsAndTracksFilesByName() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
		let localURL = tmpDirURL.appendingPathComponent("New")
		let cachingDate = Date(timeIntervalSince1970: 1)
		let itemID = try database.write { db in
			let itemID = try db.insertItemMetadataAtV5(name: "New", type: .file, statusCode: .isUploading)
			try db.execute(sql: "INSERT INTO cachedFiles (correspondingItem, localLastModifiedDate, localURL) VALUES (?, ?, ?)", arguments: [itemID, cachingDate, localURL])
			try db.execute(sql: "INSERT INTO uploadTasks (correspondingItem) VALUES (?)", arguments: [itemID])
			return itemID
		}

		try DatabaseHelper.migrate(database)

		try database.write { db in
			var cachedFile = try XCTUnwrap(LocalCachedFileInfo.fetchOne(db, key: itemID))
			XCTAssertEqual(localURL, cachedFile.localURL)
			XCTAssertEqual(cachingDate, cachedFile.localLastModifiedDate)
			XCTAssertNil(cachedFile.generationIdentifier)
			XCTAssertEqual(ReplacedVersionProtection.none, cachedFile.protection)
			cachedFile.downloadedContentHash = "HASH"
			try cachedFile.update(db)
			XCTAssertEqual("HASH", try LocalCachedFileInfo.fetchOne(db, key: itemID)?.downloadedContentHash)
			XCTAssert(try UploadTaskRecord.exists(db, key: itemID))
			for name in ["Old", "Older"] {
				try OtherLocalFile(cachedFile: LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: itemID, localLastModifiedDate: Date(), localURL: tmpDirURL.appendingPathComponent(name))).insert(db)
				try EvictedVersion(correspondingItem: itemID, name: name, lastModifiedDate: nil).insert(db)
			}
			try cachedFile.delete(db)
			try ItemMetadata.deleteOne(db, key: itemID)
			XCTAssertEqual(0, try OtherLocalFile.fetchCount(db), "An earlier version of the app couldn't delete the item")
			XCTAssertEqual(0, try EvictedVersion.fetchCount(db))
		}
	}

	func testMigrationKeepsAPendingMoveWithoutANumber() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
		let itemID = try database.write { db in
			let itemID = try db.insertItemMetadataAtV5(name: "New", type: .file, statusCode: .isUploading)
			try db.execute(sql: "INSERT INTO reparentTasks (correspondingItem, sourceCloudPath, targetCloudPath, oldParentId, newParentId) VALUES (?, '/Folder/Old', '/New', 7, 1)", arguments: [itemID])
			return itemID
		}

		try DatabaseHelper.migrate(database)

		let expectedRecord = ReparentTaskRecord(correspondingItem: itemID, sourceCloudPath: CloudPath("/Folder/Old"), targetCloudPath: CloudPath("/New"), oldParentID: 7, newParentID: 1, admissionOrder: nil)
		XCTAssertEqual([expectedRecord], try database.read { try ReparentTaskRecord.fetchAll($0) })
	}

	/// Up to v5, triggers in the database refuse the maintenance mode while a task is open.
	func testMigratedDatabaseWithOpenTasksAllowsMaintenanceModeButNoNewTasks() throws {
		let database = try DatabaseQueue()
		try DatabaseHelper.makeMigrator().migrate(database, upTo: "v5")
		let insertions = [
			"INSERT INTO uploadTasks (correspondingItem) VALUES (?)",
			"INSERT INTO reparentTasks (correspondingItem, sourceCloudPath, targetCloudPath, oldParentId, newParentId) VALUES (?, '/A', '/B', 1, 1)",
			"INSERT INTO deletionTasks (correspondingItem, cloudPath, parentID, itemType) VALUES (?, '/A', 1, 'file')",
			"INSERT INTO itemEnumerationTasks (correspondingItem) VALUES (?)",
			"INSERT INTO downloadTasks (correspondingItem, replaceExisting, localURL) VALUES (?, 0, '/A')"
		]
		let otherItemID = try database.write { db in
			let itemID = try db.insertItemMetadataAtV5(name: "Open", type: .file, statusCode: .isUploading)
			for insertion in insertions {
				try db.execute(sql: insertion, arguments: [itemID])
			}
			return try db.insertItemMetadataAtV5(name: "Other", type: .file, statusCode: .isUploaded)
		}

		try DatabaseHelper.migrate(database)

		// The first round inserts the entry and the second one updates it, because v5 has a trigger for each.
		let maintenanceManager = MaintenanceDBManager(database: database)
		for operationID in ["A", "B"] {
			XCTAssertNoThrow(try maintenanceManager.enableMaintenanceMode(operationID: operationID, requiring: .none) {})
			for insertion in insertions {
				XCTAssertThrowsError(try database.write { try $0.execute(sql: insertion, arguments: [otherItemID]) }, insertion) { error in
					XCTAssertEqual("Maintenance Mode", (error as? DatabaseError)?.message)
				}
			}
			try maintenanceManager.disableMaintenanceMode(operationID: operationID)
		}
	}

	/// Leaves the migration that adds the column unrecorded, so that it always fails.
	private func addOperationIDColumn(to database: DatabasePool) throws {
		try database.write { db in
			try db.alter(table: "maintenanceMode") { table in
				table.add(column: "operationID", .text)
			}
		}
	}

	private func createDatabase(migratedUpTo identifier: String) throws -> (DatabasePool, runCount: OSAllocatedUnfairLock<Int>) {
		let databaseURL = tmpDirURL.appendingPathComponent("db.sqlite")
		try DatabaseHelper.makeMigrator().migrate(DatabasePool(path: databaseURL.path), upTo: identifier)
		let runCount = OSAllocatedUnfairLock(initialState: 0)
		var configuration = Configuration()
		configuration.prepareDatabase { db in
			db.trace { event in
				if Self.sql(of: event).hasPrefix(Self.firstStatementOfARun) {
					runCount.withLock { $0 += 1 }
				}
			}
		}
		return try (DatabasePool(path: databaseURL.path, configuration: configuration), runCount)
	}

	private static let firstStatementOfARun = "CREATE TABLE IF NOT EXISTS grdb_migrations"

	private static func sql(of event: Database.TraceEvent) -> String {
		guard case let .statement(statement) = event else {
			return ""
		}
		return statement.sql
	}

	/// Each update starts right before a run reads which migrations are missing, and ends only after that run read them and wants to write.
	private func assertMigrationSucceeds(from identifier: String, whileAnotherPoolWrites updates: [@Sendable (Database) throws -> Void]) throws {
		let databaseURL = tmpDirURL.appendingPathComponent("db.sqlite")
		let otherPool = try DatabasePool(path: databaseURL.path)
		try DatabaseHelper.makeMigrator().migrate(otherPool, upTo: identifier)
		let remainingUpdates = OSAllocatedUnfairLock(initialState: updates)
		let runWantsToWrite = DispatchSemaphore(value: 0)
		var configuration = Configuration()
		configuration.busyMode = .timeout(150)
		configuration.prepareDatabase { db in
			db.trace { event in
				let sql = Self.sql(of: event)
				if sql.hasPrefix("BEGIN IMMEDIATE") {
					runWantsToWrite.signal()
				}
				guard sql.hasPrefix(Self.firstStatementOfARun), let update = remainingUpdates.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
					return
				}
				let writeStarted = DispatchSemaphore(value: 0)
				DispatchQueue.global().async {
					do {
						try otherPool.write { db in
							writeStarted.signal()
							XCTAssertEqual(.success, runWantsToWrite.wait(timeout: .now() + 120))
							try update(db)
						}
					} catch {
						XCTFail("The other pool could not migrate: \(error)")
					}
				}
				XCTAssertEqual(.success, writeStarted.wait(timeout: .now() + 120))
			}
		}
		let database = try DatabasePool(path: databaseURL.path, configuration: configuration)

		try DatabaseHelper.migrate(database)

		XCTAssert(remainingUpdates.withLock { $0.isEmpty }, "The migration never ran again")
		XCTAssert(try database.read(DatabaseHelper.makeMigrator().hasCompletedMigrations))
	}
}
