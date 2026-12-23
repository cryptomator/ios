//
//  VaultAccountManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore

class VaultAccountManagerTests: XCTestCase {
	func testRenamedVaultHasItsCurrentName() throws {
		try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox))
		let accountManager = VaultAccountDBManager()
		try accountManager.saveNewAccount(VaultAccount(vaultUID: "Vault1", delegateAccountUID: "1", vaultPath: CloudPath("/Renamed"), vaultName: "Renamed"))

		XCTAssertEqual("Renamed", accountManager.currentVaultName(forVaultUID: "Vault1", domainName: "Vault"))
	}

	func testUnknownVaultKeepsNameOfDomain() {
		XCTAssertEqual("Vault", VaultAccountDBManager().currentVaultName(forVaultUID: "Vault1", domainName: "Vault"))
	}
}
