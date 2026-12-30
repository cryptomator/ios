//
//  CloudProviderManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Philipp Schmid on 21.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import Foundation
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class CloudProviderManagerTests: XCTestCase {
	var manager: CloudProviderDBManager!
	var accountManager: CloudProviderAccountDBManager!
	var s3CredentialManagerMock: S3CredentialManagerTypeMock!
	var sftpCredentialManagerMock: ServerCredentialManagerMock<SFTPCredential>!
	var smbCredentialManagerMock: ServerCredentialManagerMock<SMBCredential>!
	var webDAVCredentialManagerMock: WebDAVCredentialManagerMock!

	override func setUpWithError() throws {
		accountManager = CloudProviderAccountDBManager()
		s3CredentialManagerMock = S3CredentialManagerTypeMock()
		sftpCredentialManagerMock = ServerCredentialManagerMock()
		smbCredentialManagerMock = ServerCredentialManagerMock()
		webDAVCredentialManagerMock = WebDAVCredentialManagerMock()
		manager = CloudProviderDBManager(accountManager: accountManager, s3CredentialManager: s3CredentialManagerMock, sftpCredentialManager: sftpCredentialManagerMock, smbCredentialManager: smbCredentialManagerMock, webDAVCredentialManager: webDAVCredentialManagerMock)
	}

	func testCreateProviderCachesTheProvider() throws {
		let account = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .dropbox)
		try accountManager.saveNewAccount(account)
		XCTAssert(CloudProviderDBManager.cachedProvider.withLock { $0.isEmpty })
		let provider = try manager.getProvider(with: account.accountUID)
		guard provider is DropboxCloudProvider else {
			XCTFail("Provider has wrong type")
			return
		}
		let accountUID = account.accountUID
		XCTAssertEqual(CloudProviderDBManager.cachedProvider.withLock { $0.filter { $0.accountUID == accountUID }.count }, 1)
	}

	func testCreatesServerProvidersFromTheirCredential() throws {
		let sftpAccount = try saveAccount(type: .sftp)
		let smbAccount = try saveAccount(type: .smb)
		sftpCredentialManagerMock.getCredentialWithClosure = { SFTPCredential(host: "example.com", username: "user", authentication: .password("pass"), hostKey: SFTPHostKey(data: Data()), identifier: $0) }
		smbCredentialManagerMock.getCredentialWithClosure = { SMBCredential(host: "nas.local", share: "Files", username: "user", password: "pass", identifier: $0) }

		XCTAssert(try manager.getProvider(with: sftpAccount.accountUID) is SFTPCloudProvider)
		XCTAssert(try manager.getBackgroundSessionProvider(with: sftpAccount.accountUID, sessionIdentifier: UUID().uuidString) is SFTPCloudProvider)
		XCTAssert(try manager.getProvider(with: smbAccount.accountUID) is SMBCloudProvider)
		XCTAssert(try manager.getBackgroundSessionProvider(with: smbAccount.accountUID, sessionIdentifier: UUID().uuidString) is SMBCloudProvider)
	}

	// MARK: - Missing Credential

	func testCredentialMissingForAbsentCredential() throws {
		let webDAVAccount = try saveAccount(type: .webDAV(type: .custom))
		let s3Account = try saveAccount(type: .s3(type: .custom))

		XCTAssertTrue(manager.credentialMissing(forAccountUID: webDAVAccount.accountUID))
		XCTAssertTrue(manager.credentialMissing(forAccountUID: s3Account.accountUID))
		XCTAssertTrue(try manager.credentialMissing(forAccountUID: saveAccount(type: .sftp).accountUID))
		XCTAssertTrue(try manager.credentialMissing(forAccountUID: saveAccount(type: .smb).accountUID))
	}

	func testCredentialMissingReadsTheAccountsOwnCredential() throws {
		let webDAVAccount = try saveAccount(type: .webDAV(type: .custom))
		let otherWebDAVAccount = try saveAccount(type: .webDAV(type: .custom))
		let s3Account = try saveAccount(type: .s3(type: .custom))
		let otherS3Account = try saveAccount(type: .s3(type: .custom))
		let webDAVCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "pass", allowedCertificate: nil, identifier: webDAVAccount.accountUID)
		let s3Credential = try S3Credential(accessKey: "access-key", secretKey: "secret-key", url: XCTUnwrap(URL(string: "https://example.com")), bucket: "bucket", region: "region", identifier: s3Account.accountUID)
		webDAVCredentialManagerMock.getCredentialFromKeychainWithClosure = { $0 == webDAVCredential.identifier ? webDAVCredential : nil }
		s3CredentialManagerMock.getCredentialWithClosure = { $0 == s3Credential.identifier ? s3Credential : nil }

		XCTAssertFalse(manager.credentialMissing(forAccountUID: webDAVAccount.accountUID))
		XCTAssertTrue(manager.credentialMissing(forAccountUID: otherWebDAVAccount.accountUID))
		XCTAssertFalse(manager.credentialMissing(forAccountUID: s3Account.accountUID))
		XCTAssertTrue(manager.credentialMissing(forAccountUID: otherS3Account.accountUID))
	}

	func testCredentialNotMissingWhenKeychainCantBeRead() throws {
		let webDAVAccount = try saveAccount(type: .webDAV(type: .custom))
		let s3Account = try saveAccount(type: .s3(type: .custom))
		webDAVCredentialManagerMock.getCredentialFromKeychainWithThrowableError = CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)
		s3CredentialManagerMock.getCredentialWithThrowableError = CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)

		XCTAssertFalse(manager.credentialMissing(forAccountUID: webDAVAccount.accountUID))
		XCTAssertFalse(manager.credentialMissing(forAccountUID: s3Account.accountUID))

		sftpCredentialManagerMock.getCredentialWithThrowableError = CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)
		smbCredentialManagerMock.getCredentialWithThrowableError = CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)
		XCTAssertFalse(try manager.credentialMissing(forAccountUID: saveAccount(type: .sftp).accountUID))
		XCTAssertFalse(try manager.credentialMissing(forAccountUID: saveAccount(type: .smb).accountUID))
	}

	func testCredentialNotMissingForOtherProviderOrMissingAccount() throws {
		let dropboxAccount = try saveAccount(type: .dropbox)

		XCTAssertFalse(manager.credentialMissing(forAccountUID: dropboxAccount.accountUID))
		XCTAssertFalse(manager.credentialMissing(forAccountUID: UUID().uuidString))
	}

	func testGetProviderThrowsCredentialMissingForAbsentCredential() throws {
		let webDAVAccount = try saveAccount(type: .webDAV(type: .custom))
		let s3Account = try saveAccount(type: .s3(type: .custom))

		for accountUID in try [webDAVAccount.accountUID, s3Account.accountUID, saveAccount(type: .sftp).accountUID, saveAccount(type: .smb).accountUID] {
			XCTAssertThrowsError(try manager.getProvider(with: accountUID)) { error in
				XCTAssertEqual(.credentialMissing, error as? CloudProviderAccountError)
			}
			XCTAssertThrowsError(try manager.getBackgroundSessionProvider(with: accountUID, sessionIdentifier: UUID().uuidString)) { error in
				XCTAssertEqual(.credentialMissing, error as? CloudProviderAccountError)
			}
		}
	}

	func testGetProviderPropagatesKeychainReadError() throws {
		let webDAVAccount = try saveAccount(type: .webDAV(type: .custom))
		let s3Account = try saveAccount(type: .s3(type: .custom))
		let keychainError = CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)
		let assertIsKeychainError = { (error: Error) in
			guard case CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed) = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}

		webDAVCredentialManagerMock.getCredentialFromKeychainWithThrowableError = keychainError
		XCTAssertThrowsError(try manager.getProvider(with: webDAVAccount.accountUID)) { assertIsKeychainError($0) }

		webDAVCredentialManagerMock.getCredentialFromKeychainWithThrowableError = nil
		s3CredentialManagerMock.getCredentialWithThrowableError = keychainError
		XCTAssertThrowsError(try manager.getProvider(with: s3Account.accountUID)) { assertIsKeychainError($0) }
	}

	func testGetProviderThrowsAccountNotFoundForMissingAccount() {
		XCTAssertThrowsError(try manager.getProvider(with: UUID().uuidString)) { error in
			XCTAssertEqual(.accountNotFoundError, error as? CloudProviderAccountError)
		}
	}

	private func saveAccount(type: CloudProviderType) throws -> CloudProviderAccount {
		let account = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: type)
		try accountManager.saveNewAccount(account)
		return account
	}
}
