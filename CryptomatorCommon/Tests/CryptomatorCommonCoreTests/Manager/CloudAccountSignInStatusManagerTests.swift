//
//  CloudAccountSignInStatusManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore

class CloudAccountSignInStatusManagerTests: XCTestCase {
	var manager: CloudAccountSignInStatusDBManager!
	var providerAccountManager: CloudProviderAccountDBManager!
	var vaultAccountManager: VaultAccountDBManager!
	let account = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .dropbox)
	let vaultUID = UUID().uuidString

	override func setUpWithError() throws {
		manager = CloudAccountSignInStatusDBManager()
		providerAccountManager = CloudProviderAccountDBManager()
		vaultAccountManager = VaultAccountDBManager()
		try providerAccountManager.saveNewAccount(account)
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault"))
	}

	func testMarkByVaultSetsTheAccountsMarker() {
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: account.accountUID))
		manager.markSignInRequired(forVaultUID: vaultUID)
		XCTAssert(manager.isSignInRequired(forAccountUID: account.accountUID))
	}

	func testMarkAndClearStayWithinTheVaultsAccount() throws {
		let otherAccount = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .dropbox)
		let otherVaultUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(otherAccount)
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: otherVaultUID, delegateAccountUID: otherAccount.accountUID, vaultPath: CloudPath("/Other"), vaultName: "Other"))

		manager.markSignInRequired(forVaultUID: vaultUID)
		XCTAssert(manager.isSignInRequired(forVaultUID: vaultUID))
		XCTAssertFalse(manager.isSignInRequired(forVaultUID: otherVaultUID))
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: otherAccount.accountUID))

		manager.markSignInRequired(forVaultUID: otherVaultUID)
		manager.clearSignInRequired(forVaultUID: vaultUID)
		XCTAssert(manager.isSignInRequired(forAccountUID: otherAccount.accountUID))
		manager.markSignInRequired(forVaultUID: vaultUID)
		manager.clearSignInRequired(forAccountUID: otherAccount.accountUID)
		XCTAssert(manager.isSignInRequired(forAccountUID: account.accountUID))
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: otherAccount.accountUID))
	}

	func testUnknownVaultCountsAsNotRequiringSignIn() {
		manager.markSignInRequired(forVaultUID: vaultUID)
		XCTAssertFalse(manager.isSignInRequired(forVaultUID: UUID().uuidString))
	}

	func testLocalFileSystemVaultIsNeverMarked() throws {
		let localAccount = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .localFileSystem(type: .custom))
		let localVaultUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(localAccount)
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: localVaultUID, delegateAccountUID: localAccount.accountUID, vaultPath: CloudPath("/"), vaultName: "Local"))

		manager.markSignInRequired(forVaultUID: localVaultUID)
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: localAccount.accountUID))
		XCTAssertFalse(manager.isSignInRequired(forVaultUID: localVaultUID))
	}

	func testClearResetsTheMarker() {
		manager.markSignInRequired(forVaultUID: vaultUID)
		manager.clearSignInRequired(forVaultUID: vaultUID)
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: account.accountUID))

		manager.markSignInRequired(forVaultUID: vaultUID)
		manager.clearSignInRequired(forAccountUID: account.accountUID)
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: account.accountUID))

		manager.clearSignInRequired(forAccountUID: account.accountUID)
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: account.accountUID))
	}

	func testSavingTheAccountAgainKeepsTheMarker() throws {
		manager.markSignInRequired(forVaultUID: vaultUID)
		try providerAccountManager.saveNewAccount(account)
		XCTAssert(manager.isSignInRequired(forAccountUID: account.accountUID))
	}

	func testRemovedAccountTakesItsMarkerWithIt() throws {
		manager.markSignInRequired(forVaultUID: vaultUID)
		try providerAccountManager.removeAccount(with: account.accountUID)
		try providerAccountManager.saveNewAccount(account)
		XCTAssertFalse(manager.isSignInRequired(forAccountUID: account.accountUID))
	}
}
