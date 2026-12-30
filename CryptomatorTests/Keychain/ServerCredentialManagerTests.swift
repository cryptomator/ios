//
//  ServerCredentialManagerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import Dependencies
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class ServerCredentialManagerTests: XCTestCase {
	private var keychain: CryptomatorKeychainType!
	private var smbManager: ServerCredentialManager<SMBCredential>!
	private var sftpManager: ServerCredentialManager<SFTPCredential>!
	private var savedKeys = [String]()

	override func setUpWithError() throws {
		keychain = CryptomatorKeychain(service: UUID().uuidString)
		smbManager = ServerCredentialManager(keychain: keychain)
		sftpManager = ServerCredentialManager(keychain: keychain)
	}

	override func tearDownWithError() throws {
		for key in savedKeys {
			try keychain.delete(key)
		}
	}

	func testSavedCredentialIsReadAndRemoved() throws {
		let credential = smbCredential(domain: "WORKGROUP")
		try save(credential)
		XCTAssertEqual(credential, try smbManager.getCredential(with: credential.identifier))

		try smbManager.removeCredential(with: credential.identifier)
		XCTAssertNil(try smbManager.getCredential(with: credential.identifier))
	}

	func testSavingAndRemovingAreAnnounced() throws {
		var updateCount = 0
		let subscriber = smbManager.didUpdate.sink { updateCount += 1 }
		let credential = smbCredential()
		try save(credential)
		XCTAssertEqual(1, updateCount)
		try smbManager.removeCredential(with: credential.identifier)
		XCTAssertEqual(2, updateCount)
		subscriber.cancel()
	}

	func testUndecodableCredentialCountsAsMissingAndCanBeReplaced() throws {
		let credential = smbCredential()
		savedKeys.append(credential.identifier)
		try keychain.set(credential.identifier, value: Data("undecodable".utf8))
		XCTAssertNil(try smbManager.getCredential(with: credential.identifier))

		try smbManager.saveCredential(credential)
		XCTAssertEqual(credential, try smbManager.getCredential(with: credential.identifier))
	}

	func testSMBLoginOfAnotherAccountIsADuplicate() throws {
		let credential = smbCredential()
		try save(credential)

		for sameLogin in [smbCredential(password: "other"), smbCredential(host: "NAS.local", share: "FILES", username: "USER"), smbCredential(domain: "")] {
			assertDuplicate(of: credential.identifier) { try smbManager.saveCredential(sameLogin) }
			XCTAssertNil(try smbManager.getCredential(with: sameLogin.identifier))
		}
		for otherLogin in [smbCredential(host: "other.local"), smbCredential(port: 1445), smbCredential(share: "Other"), smbCredential(username: "other"), smbCredential(domain: "WORKGROUP")] {
			XCTAssertNil(try smbManager.identifierOfOtherAccount(withSameLoginAs: otherLogin))
		}
		XCTAssertNil(try smbManager.identifierOfOtherAccount(withSameLoginAs: credential), "An account is no duplicate of itself")
	}

	func testSFTPLoginOfAnotherAccountIsADuplicate() throws {
		let credential = sftpCredential()
		savedKeys.append(credential.identifier)
		try sftpManager.saveCredential(credential)

		for sameLogin in [sftpCredential(host: "EXAMPLE.com"), sftpCredential(authentication: .privateKey("key", passphrase: nil)), sftpCredential(hostKey: SFTPHostKey(data: Data("other".utf8)))] {
			assertDuplicate(of: credential.identifier) { try sftpManager.saveCredential(sameLogin) }
		}
		for otherLogin in [sftpCredential(host: "example.org"), sftpCredential(port: 2222), sftpCredential(username: "USER"), sftpCredential(basePath: CloudPath("/data"))] {
			XCTAssertNil(try sftpManager.identifierOfOtherAccount(withSameLoginAs: otherLogin))
		}
	}

	func testRemoveCredentialsWithoutAccountKeepsEveryAccountsCredential() throws {
		let database = try DatabaseQueue()
		try CryptomatorDatabase.migrator.migrate(database)
		let credentials = ["Known", "Unknown Type", "Unused"].map { smbCredential(share: $0) }
		try credentials.forEach(save)
		try withDependencies {
			$0.database = database
		} operation: {
			let accountManager = CloudProviderAccountDBManager()
			try accountManager.saveNewAccount(CloudProviderAccount(accountUID: credentials[0].identifier, cloudProviderType: .smb))
			try database.write { db in
				try db.execute(sql: "INSERT INTO cloudProviderAccounts (accountUID, cloudProviderType) VALUES (?, ?)", arguments: [credentials[1].identifier, #"{"futureProvider":{}}"#])
			}

			try smbManager.removeCredentialsWithoutAccount(accountManager: accountManager)
		}

		XCTAssertEqual([true, true, false], try credentials.map { try smbManager.getCredential(with: $0.identifier) != nil })
	}

	private func assertDuplicate(of identifier: String, file: StaticString = #filePath, line: UInt = #line, _ save: () throws -> Void) {
		XCTAssertThrowsError(try save(), file: file, line: line) { error in
			guard case let ServerCredentialManagerError.credentialDuplicate(existingIdentifier) = error else {
				return XCTFail("Throws the wrong error: \(error)", file: file, line: line)
			}
			XCTAssertEqual(identifier, existingIdentifier, file: file, line: line)
		}
	}

	private func save(_ credential: SMBCredential) throws {
		savedKeys.append(credential.identifier)
		try smbManager.saveCredential(credential)
	}

	private func smbCredential(host: String = "nas.local", port: UInt16 = 445, share: String = "Files", username: String = "user", password: String = "pass", domain: String? = nil) -> SMBCredential {
		return SMBCredential(host: host, port: port, share: share, username: username, password: password, domain: domain)
	}

	private func sftpCredential(host: String = "example.com", port: UInt16 = 22, username: String = "user", authentication: SFTPAuthentication = .password("pass"), basePath: CloudPath? = nil, hostKey: SFTPHostKey = SFTPHostKey(data: Data("key".utf8))) -> SFTPCredential {
		return SFTPCredential(host: host, port: port, username: username, authentication: authentication, basePath: basePath, hostKey: hostKey)
	}
}
