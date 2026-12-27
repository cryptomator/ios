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

	func getAccount(credentialID: String, driveID: String?, type: MicrosoftGraphType) throws -> MicrosoftGraphAccount {
		throw MockError.notMocked
	}

	func multipleAccountsExist(for credentialID: String) throws -> Bool {
		return accounts.filter { $0.credentialID == credentialID }.count > 1
	}

	func saveNewAccount(_ account: MicrosoftGraphAccount) throws {
		throw MockError.notMocked
	}
}
