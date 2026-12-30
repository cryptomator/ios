//
//  LocalFileSystemBookmarkManagerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class LocalFileSystemBookmarkManagerTests: XCTestCase {
	private var accountManager: CloudProviderAccountDBManager!
	private var vaultAccountManager: VaultAccountDBManager!
	private var accountUIDs = [String]()
	@Dependency(\.database) private var database

	override func setUpWithError() throws {
		accountManager = CloudProviderAccountDBManager()
		vaultAccountManager = VaultAccountDBManager()
	}

	override func tearDownWithError() throws {
		for accountUID in accountUIDs {
			try LocalFileSystemBookmarkManager.removeBookmarkedRootURL(for: accountUID)
		}
	}

	func testRemoveAccountsWithoutVaultKeepsUsedAndCloudAccounts() throws {
		let unusedAccountUIDs = try LocalFileSystemType.allCases.map { try saveAccount(type: .localFileSystem(type: $0)) }
		let usedAccountUIDs = try LocalFileSystemType.allCases.map { try saveAccount(type: .localFileSystem(type: $0)) }
		try usedAccountUIDs.forEach(saveVault)
		let cloudAccountUID = try saveAccount(type: .dropbox)

		try removeAccountsWithoutVault()

		XCTAssertEqual(Set(usedAccountUIDs + [cloudAccountUID]), try Set(accountManager.getAllAccountUIDs()))
		XCTAssertEqual(2, try vaultAccountManager.getAllAccounts().count)
		for accountUID in unusedAccountUIDs {
			XCTAssertNil(try LocalFileSystemBookmarkManager.getBookmarkData(for: accountUID))
		}
		for accountUID in usedAccountUIDs {
			XCTAssertNotNil(try LocalFileSystemBookmarkManager.getBookmarkData(for: accountUID))
		}
	}

	func testRemoveAccountsWithoutVaultKeepsEveryAccountWithUnreadableVaults() throws {
		let accountUID = try saveAccount(type: .localFileSystem(type: .custom))
		try database.write { db in
			try db.execute(sql: "ALTER TABLE vaultAccounts RENAME TO unreadable")
		}

		XCTAssertThrowsError(try removeAccountsWithoutVault())

		XCTAssertEqual([accountUID], try accountManager.getAllAccountUIDs())
		XCTAssertNotNil(try LocalFileSystemBookmarkManager.getBookmarkData(for: accountUID))
	}

	private func removeAccountsWithoutVault() throws {
		try LocalFileSystemBookmarkManager.removeAccountsWithoutVault(accountManager: accountManager, vaultAccountManager: vaultAccountManager)
	}

	private func saveAccount(type: CloudProviderType) throws -> String {
		let accountUID = UUID().uuidString
		accountUIDs.append(accountUID)
		try LocalFileSystemBookmarkManager.saveBookmarkForRootURL(FileManager.default.temporaryDirectory, for: accountUID)
		try accountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: type))
		return accountUID
	}

	private func saveVault(accountUID: String) throws {
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault"))
	}
}
