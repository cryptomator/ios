//
//  MoveLeftoverLockManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class MoveLeftoverLockManagerTests: XCTestCase {
	var manager: MoveLeftoverLockDBManager!
	var providerAccountManager: CloudProviderAccountDBManager!
	var vaultAccountManager: VaultAccountDBManager!
	let accountUID = UUID().uuidString
	let vaultPath = CloudPath("/Vault")
	let receipt = Data("receipt".utf8)

	override func setUpWithError() throws {
		manager = MoveLeftoverLockDBManager()
		providerAccountManager = CloudProviderAccountDBManager()
		vaultAccountManager = VaultAccountDBManager()
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .s3(type: .custom)))
	}

	func testAddRemoveAndEntries() throws {
		let first = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: receipt)
		let second = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: receipt)
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: vaultPath)))
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: CloudPath("/Vault/"))))
		XCTAssert(try manager.entries(accountUID: accountUID, vaultPath: CloudPath("/Other")).isEmpty)

		try manager.removeEntry(operationID: first, accountUID: accountUID, vaultPath: vaultPath)
		XCTAssertEqual([second], try manager.entries(accountUID: accountUID, vaultPath: vaultPath))

		try manager.removeAllEntries(accountUID: accountUID, vaultPath: vaultPath)
		XCTAssert(try manager.entries(accountUID: accountUID, vaultPath: vaultPath).isEmpty)
	}

	func testReceiptRoundTrips() throws {
		let otherReceipt = Data("other".utf8)
		let first = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: receipt)
		let second = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: otherReceipt)
		let entries = try manager.entriesWithReceipts(accountUID: accountUID, vaultPath: vaultPath)
		XCTAssertEqual([first: receipt, second: otherReceipt], Dictionary(uniqueKeysWithValues: entries.map { ($0.operationID, $0.receipt) }))
	}

	func testCopyEntriesCarriesReceipt() throws {
		let targetVaultPath = CloudPath("/Target")
		let operationID = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: receipt)
		_ = try manager.copyEntries(accountUID: accountUID, from: vaultPath, to: targetVaultPath)
		XCTAssertEqual([MoveLeftoverLockEntry(operationID: operationID, receipt: receipt)], try manager.entriesWithReceipts(accountUID: accountUID, vaultPath: targetVaultPath))
	}

	func testCopyEntriesReturnsOnlyInsertedIDs() throws {
		let targetVaultPath = CloudPath("/Target")
		let first = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: receipt)
		XCTAssertEqual([first], try manager.copyEntries(accountUID: accountUID, from: vaultPath, to: targetVaultPath))

		let second = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: receipt)
		XCTAssertEqual([second], try manager.copyEntries(accountUID: accountUID, from: vaultPath, to: targetVaultPath))
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: targetVaultPath)))
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: vaultPath)))
	}

	func testEntriesSurviveVaultRemovalAndGoWithCloudAccount() throws {
		let vaultUID = UUID().uuidString
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: vaultUID, delegateAccountUID: accountUID, vaultPath: vaultPath, vaultName: "Vault"))
		let operationID = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath, receipt: receipt)

		try vaultAccountManager.removeAccount(with: vaultUID)
		XCTAssertEqual([operationID], try manager.entries(accountUID: accountUID, vaultPath: vaultPath))

		try providerAccountManager.removeAccount(with: accountUID)
		XCTAssert(try manager.entries(accountUID: accountUID, vaultPath: vaultPath).isEmpty)
	}

	func testVaultPathsDifferingInUnicodeNormalizationKeepSeparateEntries() throws {
		let operationID = try manager.addEntry(accountUID: accountUID, vaultPath: CloudPath("/Caf\u{E9}"), receipt: receipt)
		XCTAssertEqual([operationID], try manager.entries(accountUID: accountUID, vaultPath: CloudPath("/Caf\u{E9}")))
		XCTAssert(try manager.entries(accountUID: accountUID, vaultPath: CloudPath("/Cafe\u{301}")).isEmpty)
	}

	func testReceiptMigrationDropsEntriesWithoutReceipt() throws {
		let database = try DatabaseQueue()
		try CryptomatorDatabase.migrator.migrate(database, upTo: "moveLeftoverLocks")
		try database.write { db in
			try db.execute(sql: "INSERT INTO cloudProviderAccounts (accountUID, cloudProviderType) VALUES (?, ?)", arguments: [accountUID, CloudProviderType.s3(type: .custom)])
			try db.execute(sql: "INSERT INTO moveLeftoverLocks (accountUID, vaultPath, operationID) VALUES (?, ?, ?)", arguments: [accountUID, vaultPath.path, UUID().uuidString])
		}
		try CryptomatorDatabase.migrator.migrate(database)
		try withDependencies {
			$0.database = database
		} operation: {
			XCTAssert(try MoveLeftoverLockDBManager().entries(accountUID: accountUID, vaultPath: vaultPath).isEmpty)
		}
	}

	func testNormalizedVaultPathKeyStripsTrailingSlash() throws {
		// A decoded `CloudPath` keeps the raw string, unlike one built with its initializer.
		let decodedVaultPath = try JSONDecoder().decode(CloudPath.self, from: Data(#"{"path":"/Vault/"}"#.utf8))
		XCTAssertEqual("/Vault/", decodedVaultPath.path)
		XCTAssertEqual("/Vault", MoveLeftoverLockDBManager.normalizedVaultPathKey(decodedVaultPath))
		XCTAssertEqual("/", MoveLeftoverLockDBManager.normalizedVaultPathKey(CloudPath("/")))

		@Dependency(\.database) var database
		try database.write { db in
			try db.execute(sql: "INSERT INTO moveLeftoverLocks (accountUID, vaultPath, operationID, receipt) VALUES (?, ?, ?, ?)", arguments: [accountUID, "/Vault", "Operation", receipt])
		}
		XCTAssertEqual(["Operation"], try manager.entries(accountUID: accountUID, vaultPath: decodedVaultPath))
	}
}
