//
//  WebDAVKeychainTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 22.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccess
import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore

class WebDAVKeychainTests: XCTestCase {
	var manager: ServerCredentialManager<WebDAVCredential>!
	var keychain: CryptomatorKeychainType!

	override func setUpWithError() throws {
		keychain = CryptomatorKeychain(service: UUID().uuidString)
		manager = ServerCredentialManager(keychain: keychain)
	}

	/// Earlier versions of the app stored their logins like this.
	func testStoredLoginIsReadBySharedManager() throws {
		let identifier = "stored-webdav-test-\(UUID().uuidString)"
		let storedLogin = Data(#"{"baseURL":"https:\/\/example.com\/dav","username":"user","password":"pass","allowedCertificate":"Q2VydGlmaWNhdGU=","identifier":"\#(identifier)"}"#.utf8)
		try CryptomatorKeychain(service: "webDAV.auth").set(identifier, value: storedLogin)
		addTeardownBlock {
			try CryptomatorKeychain(service: "webDAV.auth").delete(identifier)
		}

		let expectedCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com/dav")), username: "user", password: "pass", allowedCertificate: Data("Certificate".utf8), identifier: identifier)
		XCTAssertEqual(expectedCredential, try ServerCredentialManager<WebDAVCredential>.shared.getCredential(with: identifier))
	}

	func testSaveCredentialToKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let username = "user"
		let password = "pass"
		let certificate = Data("CertificateData".utf8)
		let identifier = UUID().uuidString
		let credential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: identifier)

		XCTAssertNoThrow(try manager.saveCredential(credential))

		guard let fetchedCredential = try manager.getCredential(with: identifier) else {
			XCTFail("No Credential found in Keychain for accountUID: \(identifier)")
			return
		}
		XCTAssertEqual(baseURL, fetchedCredential.baseURL)
		XCTAssertEqual(username, fetchedCredential.username)
		XCTAssertEqual(password, fetchedCredential.password)
		XCTAssertEqual(certificate, fetchedCredential.allowedCertificate)
		XCTAssertEqual(identifier, fetchedCredential.identifier)

		XCTAssertNoThrow(try manager.removeCredential(with: identifier))
	}

	func testSaveCredentialDuplicatesToKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let username = "user"
		let password = "pass"
		let certificate = Data("CertificateData".utf8)
		let identifier = UUID().uuidString
		let credential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: identifier)

		try manager.saveCredential(credential)

		// Different Identifier is a duplicate if baseURL and username already exists in the keychain
		let duplicateCredential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: UUID().uuidString)
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: duplicateCredential, originalCredential: credential)

		// Different Password is still a duplicate if baseURL and username already exists in the keychain and the identifier does not match
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: WebDAVCredential(baseURL: baseURL, username: username, password: password + "Foo", allowedCertificate: certificate, identifier: UUID().uuidString), originalCredential: credential)

		// Different Certificate is still a duplicate if baseURL and username already exists in the keychain and the identifier does not match
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: Data("CertificateData1".utf8), identifier: UUID().uuidString), originalCredential: credential)

		// Missing Certificate is still a duplicate if baseURL and username already exists in the keychain and the identifier does not match
		checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: nil, identifier: UUID().uuidString), originalCredential: credential)
		XCTAssertNoThrow(try manager.removeCredential(with: identifier))
	}

	func testSaveCredentialDuplicateWithEquivalentURLToKeychain() throws {
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com/remote.php/webdav/")), username: "user", password: "pass", allowedCertificate: nil)
		try manager.saveCredential(credential)

		for equivalentURL in ["https://example.com/remote.php/webdav", "HTTPS://Example.COM/remote.php/webdav/", "https://example.com:443/remote.php/webdav/", "https://example.com/remote.php/webdav#note"] {
			let duplicateCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: equivalentURL)), username: "user", password: "pass", allowedCertificate: nil)
			checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for: duplicateCredential, originalCredential: credential)
		}
		let httpCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "http://example.com/remote.php/webdav/")), username: "user", password: "pass", allowedCertificate: nil)
		XCTAssertNoThrow(try manager.saveCredential(httpCredential))
		let parentFolderCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com/remote.php/webdav#/")), username: "user", password: "pass", allowedCertificate: nil)
		XCTAssertNoThrow(try manager.saveCredential(parentFolderCredential))

		XCTAssertNoThrow(try manager.removeCredential(with: credential.identifier))
		XCTAssertNoThrow(try manager.removeCredential(with: httpCredential.identifier))
		XCTAssertNoThrow(try manager.removeCredential(with: parentFolderCredential.identifier))
	}

	func testSaveUpdatesOverwritesCredentialInKeychain() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let username = "user"
		let password = "pass"
		let certificate = Data("CertificateData".utf8)
		let identifier = UUID().uuidString
		let credential = WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: certificate, identifier: identifier)
		XCTAssertNoThrow(try manager.saveCredential(credential))

		let updatedBaseURL = try XCTUnwrap(URL(string: "www.updated-testurl.com"))
		let updatedUsername = "updatedUser"
		let updatedPassword = "updatedPass"
		let updatedCredential = WebDAVCredential(baseURL: updatedBaseURL, username: updatedUsername, password: updatedPassword, allowedCertificate: nil, identifier: identifier)
		XCTAssertNoThrow(try manager.saveCredential(updatedCredential))

		guard let fetchedCredential = try manager.getCredential(with: identifier) else {
			XCTFail("No Credential found in Keychain for identifier: \(identifier)")
			return
		}
		XCTAssertEqual(updatedBaseURL, fetchedCredential.baseURL)
		XCTAssertEqual(updatedUsername, fetchedCredential.username)
		XCTAssertEqual(updatedPassword, fetchedCredential.password)
		XCTAssertNil(fetchedCredential.allowedCertificate)

		XCTAssertNoThrow(try manager.removeCredential(with: identifier))
	}

	func testMultipleCredentialSupport() throws {
		let baseURL = try XCTUnwrap(URL(string: "www.testurl.com"))
		let firstUsername = "user"
		let firstPassword = "pass"
		let certificate = Data("CertificateData".utf8)
		let firstIdentifier = UUID().uuidString
		let firstCredential = WebDAVCredential(baseURL: baseURL, username: firstUsername, password: firstPassword, allowedCertificate: certificate, identifier: firstIdentifier)

		XCTAssertNoThrow(try manager.saveCredential(firstCredential))

		let secondUsername = "user-2"
		let secondPassword = "pass-2"
		let secondIdentifier = UUID().uuidString
		let secondCredential = WebDAVCredential(baseURL: baseURL, username: secondUsername, password: secondPassword, allowedCertificate: nil, identifier: secondIdentifier)

		XCTAssertNoThrow(try manager.saveCredential(secondCredential))

		guard let fetchedCredentialForFirstAccount = try manager.getCredential(with: firstIdentifier) else {
			XCTFail("No Credential found in Keychain for identifier: \(firstIdentifier)")
			return
		}
		XCTAssertEqual(baseURL, fetchedCredentialForFirstAccount.baseURL)
		XCTAssertEqual(firstUsername, fetchedCredentialForFirstAccount.username)
		XCTAssertEqual(firstPassword, fetchedCredentialForFirstAccount.password)
		XCTAssertEqual(certificate, fetchedCredentialForFirstAccount.allowedCertificate)

		guard let fetchedCredentialForSecondAccount = try manager.getCredential(with: secondIdentifier) else {
			XCTFail("No Credential found in Keychain for identifier: \(secondIdentifier)")
			return
		}
		XCTAssertEqual(baseURL, fetchedCredentialForSecondAccount.baseURL)
		XCTAssertEqual(secondUsername, fetchedCredentialForSecondAccount.username)
		XCTAssertEqual(secondPassword, fetchedCredentialForSecondAccount.password)
		XCTAssertNil(fetchedCredentialForSecondAccount.allowedCertificate)

		XCTAssertNoThrow(try manager.removeCredential(with: firstIdentifier))
		XCTAssertNoThrow(try manager.removeCredential(with: secondIdentifier))
	}

	func testGetAllWebDAVCredentialsSkipsUndecodableItem() throws {
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "pass", allowedCertificate: nil)
		try manager.saveCredential(credential)
		let undecodableKey = UUID().uuidString
		try keychain.set(undecodableKey, value: Data("undecodable".utf8))
		defer {
			try? keychain.delete(undecodableKey)
			try? manager.removeCredential(with: credential.identifier)
		}

		let allWebDAVCredentials = try manager.getAllCredentials()

		XCTAssertEqual([credential.identifier], allWebDAVCredentials.map(\.identifier))
	}

	private func checkSaveThrowsDuplicateError(for credential: WebDAVCredential, originalIdentifier: String) {
		XCTAssertThrowsError(try manager.saveCredential(credential)) { error in
			guard case let ServerCredentialManagerError.credentialDuplicate(identifier) = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
			XCTAssertEqual(originalIdentifier, identifier)
		}
	}

	private func checkSaveThrowsDuplicateErrorAndKeychainDidNotChange(for credential: WebDAVCredential, originalCredential: WebDAVCredential) {
		checkSaveThrowsDuplicateError(for: credential, originalIdentifier: originalCredential.identifier)
		XCTAssertNil(try manager.getCredential(with: credential.identifier))
	}
}
