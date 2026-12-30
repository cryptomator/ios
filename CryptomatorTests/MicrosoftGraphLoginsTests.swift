//
//  MicrosoftGraphLoginsTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import MSAL
import XCTest
@testable import CryptomatorCommonCore

/// MSAL gets its accounts from `AccountStore` instead of from a Microsoft login, and leaves the filtering to it. How MSAL filters its own logins isn't covered.
@MainActor
class MicrosoftGraphLoginsTests: XCTestCase {
	private var store: AccountStore!
	private var setup: MicrosoftGraphSetup!

	override func setUp() async throws {
		try await super.setUp()
		store = AccountStore(accounts: [Account(identifier: "alice.tenant", username: "alice@example.com"), Account(identifier: "bob.tenant", username: "bob@example.com"), Account(identifier: "nameless.tenant", username: nil)])
		setup = try createSetup(keychainSharingGroup: CryptomatorConstants.mainAppBundleId)
	}

	private func createSetup(keychainSharingGroup: String) throws -> MicrosoftGraphSetup {
		let configuration = MSALPublicClientApplicationConfig(clientId: "00000000-0000-0000-0000-000000000000", redirectUri: "msauth.test://auth", authority: nil)
		configuration.bypassRedirectURIValidation = true
		configuration.cacheConfig.keychainSharingGroup = keychainSharingGroup
		configuration.cacheConfig.addExternalAccountProvider(store)
		return try MicrosoftGraphSetup(clientApplication: MSALPublicClientApplication(configuration: configuration))
	}

	func testUsernameBelongsToTheLogin() throws {
		XCTAssertEqual("alice@example.com", try MicrosoftGraphLogins.username(for: "alice.tenant", setup: setup))
		XCTAssertEqual("bob@example.com", try MicrosoftGraphLogins.username(for: "bob.tenant", setup: setup))
	}

	func testUsernameOfUnknownLoginIsMissingCredential() {
		XCTAssertThrowsError(try MicrosoftGraphLogins.username(for: "unknown.tenant", setup: setup)) { error in
			XCTAssertEqual(.credentialMissing, error as? CloudProviderAccountError)
		}
	}

	func testLoginWithoutUsernameIsNoMissingCredential() {
		XCTAssertThrowsError(try MicrosoftGraphLogins.username(for: "nameless.tenant", setup: setup)) { error in
			XCTAssertEqual(.noUsername, error as? MicrosoftGraphCredentialError)
		}
	}

	func testStoredLoginIsASignedInOneWithOrWithoutUsername() throws {
		store.signedOutIdentifiers = ["bob.tenant"]
		XCTAssertEqual([true, true, false, false], try ["alice.tenant", "nameless.tenant", "bob.tenant", "unknown.tenant"].map { try MicrosoftGraphLogins.hasStoredLogin(for: $0, setup: setup) })
	}

	func testDeauthenticateRemovesOnlyItsLogin() throws {
		try MicrosoftGraphLogins.deauthenticate(credentialID: "alice.tenant", setup: setup)
		XCTAssertEqual(["alice.tenant"], store.removedIdentifiers)
	}

	func testDeauthenticateFindsLoginThatIsNotSignedInAnymore() throws {
		store.signedOutIdentifiers = ["alice.tenant"]
		XCTAssertThrowsError(try MicrosoftGraphLogins.username(for: "alice.tenant", setup: setup))

		try MicrosoftGraphLogins.deauthenticate(credentialID: "alice.tenant", setup: setup)
		XCTAssertEqual(["alice.tenant"], store.removedIdentifiers)
	}

	func testUnreadableKeychainIsNoMissingCredential() throws {
		let setup = try createSetup(keychainSharingGroup: "group.without.entitlement")
		XCTAssertThrowsError(try MicrosoftGraphLogins.username(for: "alice.tenant", setup: setup)) { error in
			XCTAssertEqual(NSOSStatusErrorDomain, (error as NSError).domain)
		}
		XCTAssertThrowsError(try MicrosoftGraphLogins.deauthenticate(credentialID: "alice.tenant", setup: setup)) { error in
			XCTAssertEqual(NSOSStatusErrorDomain, (error as NSError).domain)
		}
		XCTAssert(store.removedIdentifiers.isEmpty)
	}

	func testDeauthenticateUnknownLoginDoesNothing() throws {
		try MicrosoftGraphLogins.deauthenticate(credentialID: "unknown.tenant", setup: setup)
		XCTAssert(store.removedIdentifiers.isEmpty)
	}
}

private class AccountStore: NSObject, MSALExternalAccountProviding {
	private let accounts: [Account]
	var signedOutIdentifiers = Set<String>()
	private(set) var removedIdentifiers = [String?]()

	init(accounts: [Account]) {
		self.accounts = accounts
	}

	func update(_: any MSALAccountProtocol, idTokenClaims _: [AnyHashable: Any]) throws {}

	func remove(_ account: any MSALAccountProtocol, wipeAccount _: Bool, tenantProfiles _: [MSALTenantProfile]?) throws {
		removedIdentifiers.append(account.identifier)
	}

	func accounts(with parameters: MSALAccountEnumerationParameters) throws -> [any MSALAccountProtocol] {
		return accounts.filter { account in
			(parameters.identifier == nil || parameters.identifier == account.identifier) && !(parameters.returnOnlySignedInAccounts && signedOutIdentifiers.contains(account.identifier ?? ""))
		}
	}
}

private class Account: NSObject, MSALAccountProtocol {
	let identifier: String?
	let username: String?
	let environment = "login.microsoftonline.com"
	let accountClaims: [String: Any]? = nil
	let tenantProfiles: [MSALTenantProfile]? = nil
	let homeAccountId: MSALAccountId? = nil
	let isSSOAccount = false

	init(identifier: String, username: String?) {
		self.identifier = identifier
		self.username = username
	}
}
