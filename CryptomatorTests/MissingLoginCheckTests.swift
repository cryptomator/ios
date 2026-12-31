//
//  MissingLoginCheckTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class MissingLoginCheckTests: XCTestCase {
	private let microsoftGraphAccountManagerMock = MicrosoftGraphAccountManagerMock(accounts: [MicrosoftGraphAccount(accountUID: "account-1", credentialID: "credential-1", type: .oneDrive)])

	func testEveryAccountThatSignsInAgainIsChecked() {
		var isSignedIn = false
		var checkedCredentialIDs = [String]()
		let check = MissingLoginCheck(microsoftGraphAccountManager: microsoftGraphAccountManagerMock, hasStoredLogin: { _ in isSignedIn }, hasMicrosoftGraphLogin: {
			checkedCredentialIDs.append($0)
			return isSignedIn
		})
		for cloudProviderType in [CloudProviderType.box, .dropbox, .googleDrive, .microsoftGraph(type: .oneDrive), .pCloud] {
			let account = CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType)
			isSignedIn = false
			XCTAssert(check.isLoginMissing(for: account), "\(cloudProviderType)")
			isSignedIn = true
			XCTAssertFalse(check.isLoginMissing(for: account), "\(cloudProviderType)")
		}
		XCTAssertEqual(["credential-1", "credential-1"], checkedCredentialIDs)
	}

	func testUnreadableLoginIsNotMissing() {
		let check = MissingLoginCheck(microsoftGraphAccountManager: microsoftGraphAccountManagerMock, hasStoredLogin: { _ in throw MockError.notMocked }, hasMicrosoftGraphLogin: { _ in throw MockError.notMocked })
		XCTAssertFalse(check.isLoginMissing(for: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .dropbox)))
		XCTAssertFalse(check.isLoginMissing(for: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .microsoftGraph(type: .oneDrive))))
		XCTAssertFalse(check.isLoginMissing(for: CloudProviderAccount(accountUID: "unknown-account", cloudProviderType: .microsoftGraph(type: .oneDrive))))
	}

	func testAccountWhoseCredentialIsEditedIsNotChecked() {
		let check = MissingLoginCheck(hasStoredLogin: { _ in false }, hasMicrosoftGraphLogin: { _ in false })
		for cloudProviderType in [CloudProviderType.localFileSystem(type: .custom), .s3(type: .custom), .sftp, .smb, .webDAV(type: .custom)] {
			XCTAssertFalse(check.isLoginMissing(for: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType)), "\(cloudProviderType)")
		}
	}
}
