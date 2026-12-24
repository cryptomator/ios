//
//  CryptomatorDatabaseTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 24.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Dependencies
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class CryptomatorDatabaseTests: XCTestCase {
	/// Users can export the log.
	func testFailedMigrationKeepsVaultNamesOutOfTheLog() throws {
		let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		let database = try DatabasePool(path: databaseURL.path, configuration: .defaultCryptomatorConfiguration)
		defer {
			try? FileManager.default.removeItem(at: databaseURL)
		}
		try CryptomatorDatabase.migrator.migrate(database, upTo: "v2")
		try database.writeWithoutTransaction { db in
			try db.execute(sql: "PRAGMA foreign_keys = OFF")
			try db.execute(sql: "INSERT INTO vaultAccounts (vaultUID, delegateAccountUID, vaultPath, vaultName) VALUES ('Vault1', 'missing', '/Secret', 'Secret')")
			try db.execute(sql: "PRAGMA foreign_keys = ON")
		}
		let logger = CapturingLogger()
		DDLog.add(logger)
		defer {
			DDLog.remove(logger)
		}

		_ = withDependencies {
			$0.databaseLocation = databaseURL
		} operation: {
			CryptomatorDatabase.live
		}
		DDLog.flushLog()

		let messages = logger.messages.filter { $0.contains("Failed to migrate database") }
		XCTAssertEqual(1, messages.count)
		XCTAssert(messages.first?.contains("FOREIGN KEY constraint violation") ?? false, "\(messages)")
		XCTAssertFalse(messages.first?.contains("Secret") ?? false, "\(messages)")
	}
}
