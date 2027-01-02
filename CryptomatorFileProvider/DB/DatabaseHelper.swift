//
//  DatabaseHelper.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 21.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import Foundation
import GRDB

public protocol DatabaseHelping {
	func getDatabaseURL(for domain: NSFileProviderDomain) -> URL
	func getMigratedDB(at databaseURL: URL, purposeIdentifier: String) throws -> DatabaseWriter
}

public struct DatabaseHelper: DatabaseHelping, Sendable {
	public static let `default` = DatabaseHelper()

	public func getDatabaseURL(for domain: NSFileProviderDomain) -> URL {
		let documentStorageURL = NSFileProviderManager.default.documentStorageURL
		let domainRootURL = documentStorageURL.appendingPathComponent(domain.pathRelativeToDocumentStorage)
		return domainRootURL.appendingPathComponent("db.sqlite")
	}

	public func getMigratedDB(at databaseURL: URL, purposeIdentifier: String) throws -> DatabaseWriter {
		try VaultDatabaseError.wrap {
			let fileCoordinator = NSFileCoordinator()
			fileCoordinator.purposeIdentifier = purposeIdentifier
			let dbPool = try Self.openSharedDatabase(at: databaseURL, fileCoordinator: fileCoordinator)
			try Self.migrate(dbPool)
			dbPool.add(transactionObserver: CacheChangeObserver(), extent: .databaseLifetime)
			return dbPool
		}
	}

	/**
	 Two pools that migrate at the same time can both read a migration as missing before either applies it. The slower one then fails, e.g., with "duplicate column name" or because the migration is already recorded. The next run skips what the other pool applied, but can meet it again at every later migration.

	 Runs again only if a migration was applied in the meantime. Any other failure would repeat itself or, on a locked database, make every run wait for the busy timeout.
	 */
	static func migrate(_ dbWriter: DatabaseWriter) throws {
		let migrator = makeMigrator()
		var appliedMigrations = try dbWriter.read(migrator.appliedIdentifiers)
		while true {
			do {
				return try migrator.migrate(dbWriter)
			} catch let error as DatabaseError {
				let error = error.removingRowValues()
				let previouslyAppliedMigrations = appliedMigrations
				appliedMigrations = try dbWriter.read(migrator.appliedIdentifiers)
				guard appliedMigrations != previouslyAppliedMigrations else {
					throw error
				}
				DDLogError("Migrating the vault database failed with error: \(error), trying again")
			}
		}
	}

	// swiftlint:disable:next function_body_length
	static func makeMigrator() -> DatabaseMigrator {
		var migrator = DatabaseMigrator()

		migrator.registerMigration("v1") { db in
			try db.create(table: "itemMetadata") { table in
				table.autoIncrementedPrimaryKey("id")
				table.column("name", .text).notNull()
				table.column("type", .text).notNull()
				table.column("size", .integer)
				table.column("parentID", .integer).references("itemMetadata", onDelete: .cascade)
				table.column("lastModifiedDate", .date)
				table.column("statusCode", .text).notNull()
				table.column("cloudPath", .text).unique()
				table.column("isPlaceholderItem", .boolean).notNull().defaults(to: false)
				table.column("isMaybeOutdated", .boolean).notNull().defaults(to: false)
			}

			try db.execute(sql: """
			               		 INSERT INTO itemMetadata (id, name, type, size, parentID, lastModifiedDate, statusCode, cloudPath, isPlaceholderItem, isMaybeOutdated)
			               		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
			               """,
			               arguments: [1, "Home", "folder", nil, 1, nil, "isUploaded", "/", true, false])
			try db.create(table: "cachedFiles") { table in
				table.column("correspondingItem", .integer).primaryKey(onConflict: .replace).references("itemMetadata")
				table.column("lastModifiedDate", .text)
				table.column("localLastModifiedDate", .date).notNull()
				table.column("localURL", .text).unique()
			}
			try db.create(table: "uploadTasks") { table in
				table.column("correspondingItem", .integer).primaryKey().references("itemMetadata", onDelete: .cascade)
				table.column(
					"lastFailedUploadDate", .date
				)
				table.column("uploadErrorCode", .integer)
				table.column("uploadErrorDomain", .text)
				table.check(sql: "(lastFailedUploadDate is NULL and uploadErrorCode is NULL and uploadErrorDomain is NULL) OR (lastFailedUploadDate is NOT NULL and uploadErrorCode is NOT NULL and uploadErrorDomain is NOT NULL)")
			}
			try db.create(table: "reparentTasks") { table in
				table.column("correspondingItem", .integer).primaryKey(onConflict: .replace).references("itemMetadata", onDelete: .cascade)
				table.column("sourceCloudPath", .text).notNull()
				table.column("targetCloudPath", .text).notNull()
				table.column("oldParentId", .integer).notNull()
				table.column("newParentId", .integer).notNull()
			}
			try db.create(table: "deletionTasks") { table in
				table.column("correspondingItem", .integer).primaryKey(onConflict: .replace).references("itemMetadata", onDelete: .cascade)
				table.column("cloudPath", .text).notNull()
				table.column("parentID", .integer).notNull()
				table.column("itemType", .text).notNull()
			}
			try db.create(table: "itemEnumerationTasks") { table in
				table.column("correspondingItem", .integer).primaryKey(onConflict: .replace).references("itemMetadata", onDelete: .cascade)
				table.column("pageToken", .text)
			}
			try db.create(table: "downloadTasks") { table in
				table.column("correspondingItem", .integer).primaryKey(onConflict: .replace).references("itemMetadata", onDelete: .cascade)
				table.column("replaceExisting", .boolean).notNull()
				table.column("localURL", .text).notNull()
			}

			// Single-Row Table (see: https://github.com/groue/GRDB.swift/blob/32b2923e890df320906e64cbd0faca22a8bfda14/Documentation/SingleRowTables.md)
			try db.create(table: "maintenanceMode") { table in
				table.column("id", .integer).primaryKey(onConflict: .replace).check { $0 == 1 }
				table.column("flag", .boolean).notNull()
			}

			try db.execute(sql: """
			CREATE TRIGGER uploadTasks_prevent_insert_on_maintenance_mode
			BEFORE INSERT
			ON uploadTasks
			BEGIN
				SELECT RAISE(ABORT, 'Maintenance Mode')
				WHERE EXISTS (SELECT 1 FROM maintenanceMode WHERE flag = 1);
			END;
			""")

			try db.execute(sql: """
			CREATE TRIGGER reparentTasks_prevent_insert_on_maintenance_mode
			BEFORE INSERT
			ON reparentTasks
			BEGIN
				SELECT RAISE(ABORT, 'Maintenance Mode')
				WHERE EXISTS (SELECT 1 FROM maintenanceMode WHERE flag = 1);
			END;
			""")

			try db.execute(sql: """
			CREATE TRIGGER deletionTasks_prevent_insert_on_maintenance_mode
			BEFORE INSERT
			ON deletionTasks
			BEGIN
				SELECT RAISE(ABORT, 'Maintenance Mode')
				WHERE EXISTS (SELECT 1 FROM maintenanceMode WHERE flag = 1);
			END;
			""")

			try db.execute(sql: """
			CREATE TRIGGER itemEnumerationTasks_prevent_insert_on_maintenance_mode
			BEFORE INSERT
			ON itemEnumerationTasks
			BEGIN
				SELECT RAISE(ABORT, 'Maintenance Mode')
				WHERE EXISTS (SELECT 1 FROM maintenanceMode WHERE flag = 1);
			END;
			""")

			try db.execute(sql: """
			CREATE TRIGGER downloadTasks_prevent_insert_on_maintenance_mode
			BEFORE INSERT
			ON downloadTasks
			BEGIN
				SELECT RAISE(ABORT, 'Maintenance Mode')
				WHERE EXISTS (SELECT 1 FROM maintenanceMode WHERE flag = 1);
			END;
			""")

			try db.execute(sql: """
			CREATE TRIGGER maintenanceMode_prevent_insert_true_on_running_task
			BEFORE INSERT
			ON maintenanceMode
			FOR EACH ROW
			WHEN NEW.flag = 1
			BEGIN
				SELECT RAISE(ABORT, 'Running Task')
				WHERE EXISTS (SELECT 1 FROM uploadTasks WHERE uploadErrorCode IS NULL)
				OR EXISTS (SELECT 1 FROM reparentTasks)
				OR EXISTS (SELECT 1 FROM deletionTasks)
				OR EXISTS (SELECT 1 FROM itemEnumerationTasks)
				OR EXISTS (SELECT 1 FROM downloadTasks);
			END;
			""")

			try db.execute(sql: """
			CREATE TRIGGER maintenanceMode_prevent_update_to_true_on_running_task
			BEFORE UPDATE
			ON maintenanceMode
			FOR EACH ROW
			WHEN NEW.flag = 1
			BEGIN
				SELECT RAISE(ABORT, 'Running Task')
				WHERE EXISTS (SELECT 1 FROM uploadTasks WHERE uploadErrorCode IS NULL)
				OR EXISTS (SELECT 1 FROM reparentTasks)
				OR EXISTS (SELECT 1 FROM deletionTasks)
				OR EXISTS (SELECT 1 FROM itemEnumerationTasks)
				OR EXISTS (SELECT 1 FROM downloadTasks);
			END;
			""")
		}
		migrator.registerMigration("v2") { db in
			try db.alter(table: "itemMetadata", body: { table in
				table.add(column: "favoriteRank", .integer)
				table.add(column: "tagData", .blob)
			})
		}
		migrator.registerMigration("v3") { db in
			try db.alter(table: "uploadTasks") { table in
				table.add(column: "uploadStartedAt", .date)
			}
		}
		migrator.registerMigration("v4") { db in
			try db.alter(table: "itemMetadata") { table in
				table.add(column: "lastEnumeratedAt", .date)
			}
			try db.execute(sql: """
			UPDATE itemMetadata
			SET lastEnumeratedAt = CURRENT_TIMESTAMP
			WHERE type = 'folder'
			  AND EXISTS (
			    SELECT 1
			    FROM itemMetadata AS child
			    WHERE child.parentID = itemMetadata.id
			      AND child.id != itemMetadata.id
			  )
			""")
		}
		migrator.registerMigration("v5", foreignKeyChecks: .deferred) { db in
			// SQLite refuses DROP COLUMN on UNIQUE-constrained columns, so we must rebuild to drop `cloudPath`.
			try db.execute(sql: """
			CREATE TABLE itemMetadata_tmp (
				id INTEGER PRIMARY KEY AUTOINCREMENT,
				name TEXT NOT NULL,
				type TEXT NOT NULL,
				size INTEGER,
				parentID INTEGER REFERENCES itemMetadata(id) ON DELETE CASCADE,
				lastModifiedDate DATE,
				statusCode TEXT NOT NULL,
				isPlaceholderItem BOOLEAN NOT NULL DEFAULT 0,
				isMaybeOutdated BOOLEAN NOT NULL DEFAULT 0,
				favoriteRank INTEGER,
				tagData BLOB,
				lastEnumeratedAt DATE
			)
			""")
			try db.execute(sql: """
			INSERT INTO itemMetadata_tmp (id, name, type, size, parentID, lastModifiedDate, statusCode, isPlaceholderItem, isMaybeOutdated, favoriteRank, tagData, lastEnumeratedAt)
			SELECT id, name, type, size, parentID, lastModifiedDate, statusCode, isPlaceholderItem, isMaybeOutdated, favoriteRank, tagData, lastEnumeratedAt FROM itemMetadata
			""")
			try db.execute(sql: "DROP TABLE itemMetadata")
			try db.execute(sql: "ALTER TABLE itemMetadata_tmp RENAME TO itemMetadata")
			try db.execute(sql: "CREATE INDEX itemMetadata_parentID_idx ON itemMetadata(parentID)")
		}
		migrator.registerMigration("v6") { db in
			try db.alter(table: "uploadTasks") { table in
				table.add(column: "attemptID", .blob)
				table.add(column: "baseCloudDate", .date)
				table.add(column: "baseContentHash", .text)
			}
			try db.alter(table: "maintenanceMode") { table in
				table.add(column: "operationID", .text)
			}
			try db.execute(sql: "DROP TRIGGER maintenanceMode_prevent_insert_true_on_running_task")
			try db.execute(sql: "DROP TRIGGER maintenanceMode_prevent_update_to_true_on_running_task")
			try db.alter(table: "cachedFiles") { table in
				table.add(column: "contentHash", .text)
				table.add(column: "downloadedContentHash", .text)
				table.add(column: "replacedAnotherVersion", .boolean).notNull().defaults(to: false)
				table.add(column: "protectSavesBefore", .date)
				table.add(column: "generationIdentifier", .blob)
			}
			try db.create(table: "otherLocalFiles") { table in
				table.column("correspondingItem", .integer).notNull().references("itemMetadata", onDelete: .cascade)
				table.column("name", .text).notNull()
				table.column("lastModifiedDate", .date)
				table.column("localLastModifiedDate", .date).notNull()
				table.column("localURL", .text).notNull()
				table.column("contentHash", .text)
				table.column("downloadedContentHash", .text)
				table.column("replacedAnotherVersion", .boolean).notNull().defaults(to: false)
				table.column("protectSavesBefore", .date)
				table.column("generationIdentifier", .blob)
				table.column("copiedGeneration", .blob)
				table.primaryKey(["correspondingItem", "name"])
			}
			try db.create(table: "evictedVersions") { table in
				table.column("correspondingItem", .integer).notNull().references("itemMetadata", onDelete: .cascade)
				table.column("name", .text).notNull()
				table.column("lastModifiedDate", .date)
				table.primaryKey(["correspondingItem", "name"])
			}
			try db.alter(table: "itemMetadata") { table in
				table.add(column: "isGoneFromTheCloud", .boolean).notNull().defaults(to: false)
			}
			try db.alter(table: "reparentTasks") { table in
				table.add(column: "admissionOrder", .integer)
			}
			try markCollisionFailedFilesAsPlaceholders(db)
			try endActiveUploadsOfFolders(db)
			try clearFailedStatusOfFolders(db)
		}
		return migrator
	}

	/// Earlier versions let a listing hand the row of a failed import to the cloud file it collided with, and a deletion of the import would then delete that file.
	private static func markCollisionFailedFilesAsPlaceholders(_ db: Database) throws {
		let collision: StatementArguments = [NSFileProviderErrorDomain, NSFileProviderError.filenameCollision.rawValue]
		try db.execute(sql: """
		UPDATE itemMetadata
		SET isPlaceholderItem = 1, isMaybeOutdated = 0, statusCode = 'uploadError'
		WHERE type = 'file'
		  AND id IN (SELECT correspondingItem FROM uploadTasks WHERE uploadErrorDomain = ? AND uploadErrorCode = ?)
		""", arguments: collision)
		try db.execute(sql: """
		UPDATE uploadTasks
		SET baseContentHash = ''
		WHERE uploadErrorDomain = ? AND uploadErrorCode = ?
		  AND correspondingItem IN (SELECT id FROM itemMetadata WHERE type = 'file')
		""", arguments: collision)
	}

	/// Earlier versions could turn a file with a waiting upload into a folder. Nothing may upload that folder, and a record without an error counts as a running upload, which would block the maintenance mode.
	private static func endActiveUploadsOfFolders(_ db: Database) throws {
		try db.execute(sql: """
		UPDATE itemMetadata
		SET statusCode = 'isUploaded'
		WHERE type != 'file'
		  AND id IN (SELECT correspondingItem FROM uploadTasks WHERE uploadErrorCode IS NULL)
		""")
		try db.execute(sql: """
		UPDATE uploadTasks
		SET lastFailedUploadDate = ?, uploadErrorDomain = ?, uploadErrorCode = ?
		WHERE uploadErrorCode IS NULL
		  AND correspondingItem IN (SELECT id FROM itemMetadata WHERE type != 'file')
		""", arguments: [Date(), NSFileProviderErrorDomain, NSFileProviderError.noSuchItem.rawValue])
	}

	/// Earlier versions could leave this status on a folder that is in the cloud, which for good allowed nothing but reading and deleting the folder.
	private static func clearFailedStatusOfFolders(_ db: Database) throws {
		try db.execute(sql: """
		UPDATE itemMetadata
		SET statusCode = 'isUploaded'
		WHERE type = 'folder' AND statusCode = 'uploadError' AND NOT isPlaceholderItem
		""")
	}

	private static func openSharedDatabase(at databaseURL: URL, fileCoordinator: NSFileCoordinator) throws -> DatabasePool {
		var coordinatorError: NSError?
		var dbPool: DatabasePool?
		var dbError: Error?
		fileCoordinator.coordinate(writingItemAt: databaseURL, options: .forMerging, error: &coordinatorError, byAccessor: { _ in
			do {
				// Several pools can be open on the file, and the default is to fail at once while another one writes. Kept short, because the main actor waits too.
				var configuration = Configuration()
				configuration.busyMode = .timeout(3)
				dbPool = try DatabasePool(path: databaseURL.path, configuration: configuration)
			} catch {
				dbError = error
			}
		})
		if let error = dbError ?? coordinatorError {
			throw error
		}
		return dbPool!
	}
}

/// Once bridged to an `NSError`, e.g., over XPC, it is recognized by its `errorDomain` and no longer holds the `underlyingError`.
public struct VaultDatabaseError: LocalizedError, CustomNSError {
	let underlyingError: Error

	public var errorDescription: String? {
		return LocalizedString.getValue("fileProvider.error.vaultDatabase")
	}

	public var recoverySuggestion: String? {
		return LocalizedString.getValue("fileProvider.error.unlockButton")
	}

	static func wrap<T>(_ body: () throws -> T) throws -> T {
		do {
			return try body()
		} catch {
			DDLogError("Opening the vault database failed with error: \(error)")
			throw VaultDatabaseError(underlyingError: error)
		}
	}

	static func wrapDatabaseError<T>(during action: String, _ body: () throws -> T) throws -> T {
		do {
			return try body()
		} catch let error as DatabaseError {
			DDLogError("\(action) failed with error: \(error)")
			throw VaultDatabaseError(underlyingError: error)
		}
	}
}
