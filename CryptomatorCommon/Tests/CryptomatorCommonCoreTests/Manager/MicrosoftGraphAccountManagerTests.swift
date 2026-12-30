//
//  MicrosoftGraphAccountManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Dependencies
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class MicrosoftGraphAccountManagerTests: XCTestCase {
	func testAccountsSharingALogin() throws {
		let providerAccountManager = CloudProviderAccountDBManager()
		let manager = MicrosoftGraphAccountDBManager()
		let accounts = [
			MicrosoftGraphAccount(accountUID: "one-drive", credentialID: "alice", type: .oneDrive),
			MicrosoftGraphAccount(accountUID: "library-1", credentialID: "alice", driveID: "drive-1", type: .sharePoint),
			MicrosoftGraphAccount(accountUID: "library-2", credentialID: "alice", driveID: "drive-2", type: .sharePoint),
			MicrosoftGraphAccount(accountUID: "other-login", credentialID: "bob", type: .oneDrive)
		]
		for account in accounts {
			try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: account.accountUID, cloudProviderType: .microsoftGraph(type: account.type)))
			try manager.saveNewAccount(account)
		}

		// A newer version of the app can have stored a type that this one doesn't know.
		@Dependency(\.database) var database
		try database.write { db in
			try db.execute(sql: "UPDATE microsoftGraphAccounts SET type = ? WHERE accountUID = 'library-2'", arguments: [#"{"futureType":{}}"#])
		}

		XCTAssertEqual(["library-2", "one-drive"], try manager.getAccountUIDs(sharingLoginWith: "library-1").sorted())
		XCTAssertEqual([], try manager.getAccountUIDs(sharingLoginWith: "other-login"))
		XCTAssertEqual([], try manager.getAccountUIDs(sharingLoginWith: "no-microsoft-account"))
	}
}
