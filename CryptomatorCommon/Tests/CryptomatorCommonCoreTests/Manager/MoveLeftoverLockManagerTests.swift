//
//  MoveLeftoverLockManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore

class MoveLeftoverLockManagerTests: XCTestCase {
	var manager: MoveLeftoverLockDBManager!
	var providerAccountManager: CloudProviderAccountDBManager!
	var vaultAccountManager: VaultAccountDBManager!
	let accountUID = UUID().uuidString
	let vaultPath = CloudPath("/Vault")

	override func setUpWithError() throws {
		manager = MoveLeftoverLockDBManager()
		providerAccountManager = CloudProviderAccountDBManager()
		vaultAccountManager = VaultAccountDBManager()
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .s3(type: .custom)))
	}

	func testAddRemoveAndEntries() throws {
		let first = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath)
		let second = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath)
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: vaultPath)))
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: CloudPath("/Vault/"))))
		XCTAssert(try manager.entries(accountUID: accountUID, vaultPath: CloudPath("/Other")).isEmpty)

		try manager.removeEntry(operationID: first, accountUID: accountUID, vaultPath: vaultPath)
		XCTAssertEqual([second], try manager.entries(accountUID: accountUID, vaultPath: vaultPath))

		try manager.removeAllEntries(accountUID: accountUID, vaultPath: vaultPath)
		XCTAssert(try manager.entries(accountUID: accountUID, vaultPath: vaultPath).isEmpty)
	}

	func testCopyEntriesReturnsOnlyInsertedIDs() throws {
		let targetVaultPath = CloudPath("/Target")
		let first = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath)
		XCTAssertEqual([first], try manager.copyEntries(accountUID: accountUID, from: vaultPath, to: targetVaultPath))

		let second = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath)
		XCTAssertEqual([second], try manager.copyEntries(accountUID: accountUID, from: vaultPath, to: targetVaultPath))
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: targetVaultPath)))
		XCTAssertEqual(Set([first, second]), try Set(manager.entries(accountUID: accountUID, vaultPath: vaultPath)))
	}

	func testEntriesSurviveVaultRemovalAndGoWithCloudAccount() throws {
		let vaultUID = UUID().uuidString
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: vaultUID, delegateAccountUID: accountUID, vaultPath: vaultPath, vaultName: "Vault"))
		let operationID = try manager.addEntry(accountUID: accountUID, vaultPath: vaultPath)

		try vaultAccountManager.removeAccount(with: vaultUID)
		XCTAssertEqual([operationID], try manager.entries(accountUID: accountUID, vaultPath: vaultPath))

		try providerAccountManager.removeAccount(with: accountUID)
		XCTAssert(try manager.entries(accountUID: accountUID, vaultPath: vaultPath).isEmpty)
	}
}
