//
//  PasswordManagerEntryTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCryptoLib
import XCTest
@testable import Cryptomator
@testable import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore

@MainActor
class PasswordManagerEntryTests: XCTestCase {
	private let vaultUID = "9B1D7E60-0000-0000-0000-000000000000"
	private var vaultCacheMock: VaultCacheMock!

	override func setUp() async throws {
		try await super.setUp()
		vaultCacheMock = VaultCacheMock()
	}

	func testUserNameContainsShortIDOfVaultConfigInUpperCase() throws {
		for vaultID in ["3f2a9673-f3e8-41a7-a43b-d29f5da65068", "3F2A9673-F3E8-41A7-A43B-D29F5DA65068"] {
			try cacheVault(vaultConfigToken: createVaultConfigToken(id: vaultID))
			let passwordEntry = PasswordManagerEntry.password(vaultName: "Private", vaultUID: vaultUID, vaultCache: vaultCacheMock)
			XCTAssertEqual("Private (3F2A)", passwordEntry.userName)
			XCTAssertEqual("Cryptomator – Private", passwordEntry.title)

			let recoveryKeyTitle = LocalizedString.getValue("recoveryKey.title")
			let recoveryKeyEntry = PasswordManagerEntry.recoveryKey(vaultName: "Private", vaultUID: vaultUID, vaultCache: vaultCacheMock)
			XCTAssertEqual("Private (3F2A) – \(recoveryKeyTitle)", recoveryKeyEntry.userName)
			XCTAssertEqual("Cryptomator – Private – \(recoveryKeyTitle)", recoveryKeyEntry.title)
		}
	}

	func testVaultsWithSameNameHaveDifferentUserNames() {
		let entry = PasswordManagerEntry.password(vaultName: "Private", vaultID: "3F2A9673-F3E8-41A7-A43B-D29F5DA65068")
		let otherEntry = PasswordManagerEntry.password(vaultName: "Private", vaultID: "ABB9F673-F3E8-41A7-A43B-D29F5DA65068")
		XCTAssertNotEqual(entry.userName, otherEntry.userName)
	}

	func testRecoveryKeyNeverSharesUserNameWithPassword() {
		let recoveryKeyEntry = PasswordManagerEntry.recoveryKey(vaultName: "X", vaultID: "3F2A")
		let passwordEntry = PasswordManagerEntry.password(vaultName: "X – \(LocalizedString.getValue("recoveryKey.title"))", vaultID: "3F2A")
		XCTAssertNotEqual(recoveryKeyEntry.userName, passwordEntry.userName)
	}

	func testVaultWithoutReadableConfigFallsBackToVaultUID() {
		for vaultConfigToken in [nil, Data("not a token".utf8)] {
			cacheVault(vaultConfigToken: vaultConfigToken)
			XCTAssertEqual("Private (9B1D)", PasswordManagerEntry.password(vaultName: "Private", vaultUID: vaultUID, vaultCache: vaultCacheMock).userName)
		}
	}

	private func createVaultConfigToken(id: String) throws -> Data {
		return try VaultConfig(id: id, format: 8, cipherCombo: .sivGcm, shorteningThreshold: 220).toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: [UInt8](repeating: 0x55, count: 64))
	}

	private func cacheVault(vaultConfigToken: Data?) {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: vaultUID, masterkeyFileData: Data(), vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
	}
}
