//
//  DatabaseHelperTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import GRDB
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

	func testMigrationSucceedsWhenAnotherPoolAddsTheColumnFirst() throws {
		try assertMigrationSucceeds(from: "v5") { db in
			try db.alter(table: "uploadTasks") { table in
				table.add(column: "attemptID", .blob)
			}
			try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v6')")
		}
	}

	/// Rebuilding the table of v5 succeeds a second time, so only recording the migration fails.
	func testMigrationSucceedsWhenAnotherPoolRebuildsTheTableFirst() throws {
		try assertMigrationSucceeds(from: "v4") { db in
			try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v5')")
		}
	}

	private func assertMigrationSucceeds(from identifier: String, whileAnotherPoolWrites updates: @escaping @Sendable (Database) throws -> Void) throws {
		let databaseURL = tmpDirURL.appendingPathComponent("db.sqlite")
		let otherPool = try DatabasePool(path: databaseURL.path)
		try DatabaseHelper.makeMigrator().migrate(otherPool, upTo: identifier)
		var configuration = Configuration()
		configuration.busyMode = .timeout(150)
		let database = try DatabasePool(path: databaseURL.path, configuration: configuration)
		let writeStarted = DispatchSemaphore(value: 0)
		DispatchQueue.global().async {
			do {
				try otherPool.write { db in
					writeStarted.signal()
					// Gives `DatabaseHelper.migrate` time to read the migration as missing and then wait for this write.
					Thread.sleep(forTimeInterval: 0.5)
					try updates(db)
				}
			} catch {
				XCTFail("The other pool could not migrate: \(error)")
			}
		}
		XCTAssertEqual(.success, writeStarted.wait(timeout: .now() + 120))

		try DatabaseHelper.migrate(database)

		XCTAssert(try database.read(DatabaseHelper.makeMigrator().hasCompletedMigrations))
	}
}
