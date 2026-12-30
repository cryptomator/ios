//
//  MicrosoftGraphAccountManagerMock.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore

class MicrosoftGraphAccountManagerMock: MicrosoftGraphAccountManager {
	private let accounts: [MicrosoftGraphAccount]

	init(accounts: [MicrosoftGraphAccount]) {
		self.accounts = accounts
	}

	func getAccount(for accountUID: String) throws -> MicrosoftGraphAccount {
		guard let account = accounts.first(where: { $0.accountUID == accountUID }) else {
			throw MicrosoftGraphAccountError.accountNotFoundError
		}
		return account
	}

	func getAccount(credentialID _: String, driveID _: String?, type _: MicrosoftGraphType) throws -> MicrosoftGraphAccount {
		throw MockError.notMocked
	}

	func getAccountUIDs(sharingLoginWith accountUID: String) throws -> [String] {
		guard let account = accounts.first(where: { $0.accountUID == accountUID }) else {
			return []
		}
		return accounts.filter { $0.credentialID == account.credentialID && $0.accountUID != accountUID }.map(\.accountUID)
	}

	func saveNewAccount(_: MicrosoftGraphAccount) throws {
		throw MockError.notMocked
	}
}
