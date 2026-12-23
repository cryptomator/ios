//
//  XCTest+Database.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Dependencies
import GRDB
import XCTest
@testable import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore

@MainActor
extension XCTestCase {
	func withCachedVault(_ vaultAccount: VaultAccount, masterkeyFileData: Data = Data(), operation: (VaultConfig) throws -> Void) throws {
		let database = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(database)
		let vaultConfig = VaultConfig.createForNewVault()
		let vaultConfigToken = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: [UInt8](repeating: 0x55, count: 64))
		try withDependencies {
			$0.database = database
		} operation: {
			try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: vaultAccount.delegateAccountUID, cloudProviderType: .dropbox))
			try VaultAccountDBManager().saveNewAccount(vaultAccount)
			try VaultDBCache().cache(CachedVault(vaultUID: vaultAccount.vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil))
			try operation(vaultConfig)
		}
	}
}
