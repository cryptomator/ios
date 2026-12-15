//
//  WebDAVKeychainTests.swift
//  CryptomatorIntegrationTests
//
//  Created by Philipp Schmid on 22.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccess
import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class WebDAVKeychainTests: XCTestCase {
	var manager: WebDAVCredentialManager!
	var keychain: CryptomatorKeychainType!

	override func setUpWithError() throws {
		keychain = CryptomatorKeychain(service: UUID().uuidString)
		manager = WebDAVCredentialManager(keychain: keychain)
	}

	func testRemoveCredentialsWithoutAccountKeepsEveryAccountsCredential() throws {
		let database = try DatabaseQueue()
		try CryptomatorDatabase.migrator.migrate(database)
		let credentials = try (1 ... 4).map { index in
			try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com/\(index)")), username: "user", password: "pass", allowedCertificate: nil)
		}
		for credential in credentials {
			try manager.saveCredentialToKeychain(credential)
		}
		try withDependencies {
			$0.database = database
		} operation: {
			let accountManager = CloudProviderAccountDBManager()
			try accountManager.saveNewAccount(CloudProviderAccount(accountUID: credentials[0].identifier, cloudProviderType: .webDAV(type: .custom)))
			try accountManager.saveNewAccount(CloudProviderAccount(accountUID: credentials[1].identifier, cloudProviderType: .webDAV(type: .nextcloud)))
			try database.write { db in
				try db.execute(sql: "INSERT INTO cloudProviderAccounts (accountUID, cloudProviderType) VALUES (?, ?)", arguments: [credentials[2].identifier, #"{"webDAV":{"type":{"futureProvider":{}}}}"#])
			}

			try manager.removeCredentialsWithoutAccount(accountManager: accountManager)
		}

		XCTAssertNotNil(try manager.getCredentialFromKeychain(with: credentials[0].identifier))
		XCTAssertNotNil(try manager.getCredentialFromKeychain(with: credentials[1].identifier))
		XCTAssertNotNil(try manager.getCredentialFromKeychain(with: credentials[2].identifier))
		XCTAssertNil(try manager.getCredentialFromKeychain(with: credentials[3].identifier))
		for credential in credentials {
			try? manager.removeCredentialFromKeychain(with: credential.identifier)
		}
	}

	func testSaveCredentialToKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let username = "user"
		let password = "pass"
		let certificate = Data("CertificateData".utf8)
		let identifier = UUID().uuidString
		let credential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: identifier)

		XCTAssertNoThrow(try manager.saveCredentialToKeychain(credential))

		guard let fetchedCredential = try manager.getCredentialFromKeychain(with: identifier) else {
			XCTFail("No Credential found in Keychain for accountUID: \(identifier)")
			return
		}
		XCTAssertEqual(baseURL, fetchedCredential.baseURL)
		XCTAssertEqual(username, fetchedCredential.username)
		XCTAssertEqual(password, fetchedCredential.password)
		XCTAssertEqual(certificate, fetchedCredential.allowedCertificate)
		XCTAssertEqual(identifier, fetchedCredential.identifier)

		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: identifier))
	}

	func testSaveCredentialDuplicatesToKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let username = "user"
		let password = "pass"
		let certificate = Data("CertificateData".utf8)
		let identifier = UUID().uuidString
		let credential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: identifier)

		try manager.saveCredentialToKeychain(credential)

		// Different Identifier is a duplicate if baseURL and username already exists in the keychain
		let duplicateCredential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: UUID().uuidString)
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: duplicateCredential, originalCredential: credential)

		// Different Password is still a duplicate if baseURL and username already exists in the keychain and the identifier does not match
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: WebDAVCredential(baseURL: baseURL, username: username, password: password + "Foo", allowedCertificate: certificate, identifier: UUID().uuidString), originalCredential: credential)

		// Different Certificate is still a duplicate if baseURL and username already exists in the keychain and the identifier does not match
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: Data("CertificateData1".utf8), identifier: UUID().uuidString), originalCredential: credential)

		// Missing Certificate is still a duplicate if baseURL and username already exists in the keychain and the identifier does not match
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: nil, identifier: UUID().uuidString), originalCredential: credential)
		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: identifier))
	}

	func testSaveCredentialDuplicateWithEquivalentURLToKeychain() throws {
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com/remote.php/webdav/")), username: "user", password: "pass", allowedCertificate: nil)
		try manager.saveCredentialToKeychain(credential)

		for equivalentURL in ["https://example.com/remote.php/webdav", "HTTPS://Example.COM/remote.php/webdav/", "https://example.com:443/remote.php/webdav/", "https://example.com/remote.php/webdav#note"] {
			let duplicateCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: equivalentURL)), username: "user", password: "pass", allowedCertificate: nil)
			checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: duplicateCredential, originalCredential: credential)
		}
		let httpCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "http://example.com/remote.php/webdav/")), username: "user", password: "pass", allowedCertificate: nil)
		XCTAssertNoThrow(try manager.saveCredentialToKeychain(httpCredential))
		let parentFolderCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com/remote.php/webdav#/")), username: "user", password: "pass", allowedCertificate: nil)
		XCTAssertNoThrow(try manager.saveCredentialToKeychain(parentFolderCredential))

		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: credential.identifier))
		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: httpCredential.identifier))
		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: parentFolderCredential.identifier))
	}

	func testRemoveCredentialFromKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let username = "user"
		let password = "pass"
		let certificate = Data("CertificateData".utf8)
		let identifier = UUID().uuidString
		let credential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: identifier)
		XCTAssertNoThrow(try manager.saveCredentialToKeychain(credential))

		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: identifier))
		XCTAssertNil(try manager.getCredentialFromKeychain(with: identifier))
	}

	func testSaveUpdatesOverwritesCredentialInKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let username = "user"
		let password = "pass"
		let certificate = Data("CertificateData".utf8)
		let identifier = UUID().uuidString
		let credential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: identifier)
		XCTAssertNoThrow(try manager.saveCredentialToKeychain(credential))

		let updatedBaseURL = try XCTUnwrap(URL(string: "www.updated-testurl.com"))
		let updatedUsername = "updatedUser"
		let updatedPassword = "updatedPass"
		let updatedCredential = WebDAVCredential(baseURL: updatedBaseURL, username: updatedUsername, password: updatedPassword, allowedCertificate: nil, identifier: identifier)
		XCTAssertNoThrow(try manager.saveCredentialToKeychain(updatedCredential))

		guard let fetchedCredential = try manager.getCredentialFromKeychain(with: identifier) else {
			XCTFail("No Credential found in Keychain for identifier: \(identifier)")
			return
		}
		XCTAssertEqual(updatedBaseURL, fetchedCredential.baseURL)
		XCTAssertEqual(updatedUsername, fetchedCredential.username)
		XCTAssertEqual(updatedPassword, fetchedCredential.password)
		XCTAssertNil(fetchedCredential.allowedCertificate)

		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: identifier))
	}

	func testMultipleCredentialSupport() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let firstUsername = "user"
		let firstPassword = "pass"
		let certificate = Data("CertificateData".utf8)
		let firstIdentifier = UUID().uuidString
		let firstCredential = WebDAVCredential(baseURL: baseURL, username: firstUsername, password: firstPassword, allowedCertificate: certificate, identifier: firstIdentifier)

		XCTAssertNoThrow(try manager.saveCredentialToKeychain(firstCredential))

		let secondUsername = "user-2"
		let secondPassword = "pass-2"
		let secondIdentifier = UUID().uuidString
		let secondCredential = WebDAVCredential(baseURL: baseURL, username: secondUsername, password: secondPassword, allowedCertificate: nil, identifier: secondIdentifier)

		XCTAssertNoThrow(try manager.saveCredentialToKeychain(secondCredential))

		guard let fetchedCredentialForFirstAccount = try manager.getCredentialFromKeychain(with: firstIdentifier) else {
			XCTFail("No Credential found in Keychain for identifier: \(firstIdentifier)")
			return
		}
		XCTAssertEqual(baseURL, fetchedCredentialForFirstAccount.baseURL)
		XCTAssertEqual(firstUsername, fetchedCredentialForFirstAccount.username)
		XCTAssertEqual(firstPassword, fetchedCredentialForFirstAccount.password)
		XCTAssertEqual(certificate, fetchedCredentialForFirstAccount.allowedCertificate)

		guard let fetchedCredentialForSecondAccount = try manager.getCredentialFromKeychain(with: secondIdentifier) else {
			XCTFail("No Credential found in Keychain for identifier: \(secondIdentifier)")
			return
		}
		XCTAssertEqual(baseURL, fetchedCredentialForSecondAccount.baseURL)
		XCTAssertEqual(secondUsername, fetchedCredentialForSecondAccount.username)
		XCTAssertEqual(secondPassword, fetchedCredentialForSecondAccount.password)
		XCTAssertNil(fetchedCredentialForSecondAccount.allowedCertificate)

		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: firstIdentifier))
		XCTAssertNoThrow(try manager.removeCredentialFromKeychain(with: secondIdentifier))
	}

	func testRemoveUnusedCredentialsFromKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let firstUsername = "user"
		let firstPassword = "pass"
		let certificate = Data("CertificateData".utf8)
		let firstIdentifier = UUID().uuidString
		let firstCredential = WebDAVCredential(baseURL: baseURL, username: firstUsername, password: firstPassword, allowedCertificate: certificate, identifier: firstIdentifier)
		try manager.saveCredentialToKeychain(firstCredential)

		let secondUsername = "user-2"
		let secondPassword = "pass-2"
		let secondIdentifier = UUID().uuidString
		let secondCredential = WebDAVCredential(baseURL: baseURL, username: secondUsername, password: secondPassword, allowedCertificate: nil, identifier: secondIdentifier)
		try manager.saveCredentialToKeychain(secondCredential)

		try manager.removeUnusedWebDAVCredentials(existingAccountUIDs: [firstIdentifier])

		let allWebDAVCredentials = try keychain.getAllWebDAVCredentials()

		XCTAssertEqual(1, allWebDAVCredentials.count)
		XCTAssertEqual(firstCredential, allWebDAVCredentials[0])
		try manager.removeCredentialFromKeychain(with: firstIdentifier)
	}

	func testGetAllWebDAVCredentialsSkipsUndecodableItem() throws {
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "pass", allowedCertificate: nil)
		try manager.saveCredentialToKeychain(credential)
		let undecodableKey = UUID().uuidString
		try keychain.set(undecodableKey, value: Data("undecodable".utf8))
		defer {
			try? keychain.delete(undecodableKey)
			try? manager.removeCredentialFromKeychain(with: credential.identifier)
		}

		let allWebDAVCredentials = try keychain.getAllWebDAVCredentials()

		XCTAssertEqual([credential.identifier], allWebDAVCredentials.map(\.identifier))
	}

	func testSaveCredentialOverwritesUndecodableItemWithSameIdentifier() throws {
		let identifier = UUID().uuidString
		try keychain.set(identifier, value: Data("undecodable".utf8))
		defer {
			try? manager.removeCredentialFromKeychain(with: identifier)
		}
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "pass", allowedCertificate: nil, identifier: identifier)

		try manager.saveCredentialToKeychain(credential)

		let savedCredential = try XCTUnwrap(manager.getCredentialFromKeychain(with: identifier))
		XCTAssertEqual(credential, savedCredential)
		XCTAssertEqual("pass", savedCredential.password)
	}

	private func checkSaveThrowsDuplicateError(for credential: WebDAVCredential, originalIdentifier: String) {
		XCTAssertThrowsError(try manager.saveCredentialToKeychain(credential)) { error in
			guard case let WebDAVAuthenticatorKeychainError.credentialDuplicate(identifier) = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssertEqual(originalIdentifier, identifier)
		}
	}

	private func checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for credential: WebDAVCredential, originalCredential: WebDAVCredential) {
		checkSaveThrowsDuplicateError(for: credential, originalIdentifier: originalCredential.identifier)
		XCTAssertNil(try manager.getCredentialFromKeychain(with: credential.identifier))
	}
}
