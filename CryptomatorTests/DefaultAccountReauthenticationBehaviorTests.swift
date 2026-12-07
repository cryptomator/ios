//
//  DefaultAccountReauthenticationBehaviorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 01.09.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit
import XCTest
@testable import Cryptomator

/**
 Pins which outcome reaches `CloudAuthenticator.deauthenticate`, because that call removes the account and every vault that belongs to it.

 It also pins which outcome shows an alert, because callers handle only success and rely on `reauthenticate` to report every failure.
 */
@MainActor
class DefaultAccountReauthenticationBehaviorTests: XCTestCase {
	private let expectedAccount = CloudProviderAccount(accountUID: "account-1", cloudProviderType: .dropbox)
	private var window: UIWindow!
	private var navigationController: UINavigationController!
	private var coordinator: ReauthenticatingCoordinatorMock!
	private var viewController: UIViewController!

	override func setUp() async throws {
		try await super.setUp()
		let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		navigationController = UINavigationController(rootViewController: UIViewController())
		// UIKit refuses to present the alerts outside a window.
		window = UIWindow(windowScene: windowScene)
		window.rootViewController = navigationController
		window.makeKeyAndVisible()
		coordinator = ReauthenticatingCoordinatorMock(navigationController: navigationController)
		viewController = UIViewController()
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		navigationController = nil
		coordinator = nil
		viewController = nil
		try await super.tearDown()
	}

	// MARK: - Discards

	func testDiscardsAccountAddedBySignIn() async throws {
		let addedAccount = CloudProviderAccount(accountUID: "account-2", cloudProviderType: .dropbox)
		let authenticator = CloudAuthenticatorMock(reAuthAccount: addedAccount, accountUIDs: ["account-1"])

		await XCTAssertThrowsAsyncError(try await coordinator.reauthenticate(expectedAccount, from: viewController, authenticator: authenticator)) { error in
			XCTAssertEqual(AccountReauthenticationError.accountMismatch as NSError, error as NSError)
		}

		XCTAssertTrue(authenticator.authenticateCalled)
		XCTAssertEqual([addedAccount.accountUID], authenticator.deauthenticatedAccountUIDs)
		try assertAccountMismatchAlert()
	}

	// MARK: - Keeps

	func testKeepsAccountTheUserAlreadyHad() async throws {
		let otherAccount = CloudProviderAccount(accountUID: "account-2", cloudProviderType: .dropbox)
		let authenticator = CloudAuthenticatorMock(reAuthAccount: otherAccount, accountUIDs: ["account-1", "account-2"])

		await XCTAssertThrowsAsyncError(try await coordinator.reauthenticate(expectedAccount, from: viewController, authenticator: authenticator)) { error in
			XCTAssertEqual(AccountReauthenticationError.accountMismatch as NSError, error as NSError)
		}

		XCTAssertTrue(authenticator.authenticateCalled)
		XCTAssertTrue(authenticator.deauthenticatedAccountUIDs.isEmpty)
		try assertAccountMismatchAlert()
	}

	func testKeepsAccountWhenKnownAccountsCannotBeRead() async throws {
		let otherAccount = CloudProviderAccount(accountUID: "account-2", cloudProviderType: .dropbox)
		let authenticator = CloudAuthenticatorMock(reAuthAccount: otherAccount, accountUIDs: nil)

		await XCTAssertThrowsAsyncError(try await coordinator.reauthenticate(expectedAccount, from: viewController, authenticator: authenticator)) { error in
			XCTAssertEqual(AccountReauthenticationError.accountMismatch as NSError, error as NSError)
		}

		XCTAssertTrue(authenticator.authenticateCalled)
		XCTAssertTrue(authenticator.deauthenticatedAccountUIDs.isEmpty)
		try assertAccountMismatchAlert()
	}

	func testKeepsAccountOnMatch() async throws {
		let authenticator = CloudAuthenticatorMock(reAuthAccount: expectedAccount, accountUIDs: ["account-1"])

		let reAuthAccount = try await coordinator.reauthenticate(expectedAccount, from: viewController, authenticator: authenticator)

		XCTAssertTrue(authenticator.authenticateCalled)
		XCTAssertTrue(authenticator.deauthenticatedAccountUIDs.isEmpty)
		XCTAssertEqual(expectedAccount, reAuthAccount)
		XCTAssertNil(navigationController.presentedViewController)
	}

	// MARK: - Failed sign-in

	/**
	 The user closed the sign-in screen on purpose, thus the rejection passes through unchanged and no alert is shown.
	 */
	func testKeepsAccountOnCancellation() async {
		let authenticator = CloudAuthenticatorMock(authenticateError: CocoaError(.userCancelled), accountUIDs: ["account-1"])

		await XCTAssertThrowsAsyncError(try await coordinator.reauthenticate(expectedAccount, from: viewController, authenticator: authenticator)) { error in
			XCTAssertEqual(CocoaError(.userCancelled) as NSError, error as NSError)
		}

		XCTAssertTrue(authenticator.authenticateCalled)
		XCTAssertTrue(authenticator.deauthenticatedAccountUIDs.isEmpty)
		XCTAssertNil(navigationController.presentedViewController)
	}

	func testKeepsAccountOnFailedSignIn() async throws {
		let authenticator = CloudAuthenticatorMock(authenticateError: CloudProviderError.unauthorized, accountUIDs: ["account-1"])

		await XCTAssertThrowsAsyncError(try await coordinator.reauthenticate(expectedAccount, from: viewController, authenticator: authenticator)) { error in
			XCTAssertEqual(CloudProviderError.unauthorized as NSError, error as NSError)
		}

		XCTAssertTrue(authenticator.authenticateCalled)
		XCTAssertTrue(authenticator.deauthenticatedAccountUIDs.isEmpty)
		let alert = try presentedAlert()
		XCTAssertEqual(LocalizedString.getValue("common.alert.error.title"), alert.title)
	}

	// MARK: - Unsupported cloud provider

	/**
	 Signing in again mints a new identifier for these providers, so it must not run at all.
	 */
	func testRejectsProviderThatCannotKeepItsAccount() async {
		let s3Account = CloudProviderAccount(accountUID: "account-1", cloudProviderType: .s3(type: .custom))
		let authenticator = CloudAuthenticatorMock(reAuthAccount: s3Account, accountUIDs: ["account-1"])

		await XCTAssertThrowsAsyncError(try await coordinator.reauthenticate(s3Account, from: viewController, authenticator: authenticator)) { error in
			XCTAssertEqual(AccountReauthenticationError.unsupportedCloudProviderType as NSError, error as NSError)
		}

		XCTAssertFalse(authenticator.authenticateCalled)
		XCTAssertTrue(authenticator.deauthenticatedAccountUIDs.isEmpty)
		XCTAssertNil(navigationController.presentedViewController)
	}

	private func assertAccountMismatchAlert() throws {
		let alert = try presentedAlert()
		XCTAssertEqual(LocalizedString.getValue("common.alert.attention.title"), alert.title)
		XCTAssertEqual(String(format: LocalizedString.getValue("cloudProvider.error.unauthorized.reauth.accountMismatch"), CloudProviderType.dropbox.localizedString()), alert.message)
	}

	private func presentedAlert() throws -> UIAlertController {
		return try XCTUnwrap(navigationController.presentedViewController as? UIAlertController)
	}
}

private class ReauthenticatingCoordinatorMock: Coordinator, DefaultAccountReauthenticationBehavior {
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController

	init(navigationController: UINavigationController) {
		self.navigationController = navigationController
	}

	func start() {}
}

private class CloudAuthenticatorMock: CloudAuthenticator {
	private(set) var authenticateCalled = false
	private(set) var deauthenticatedAccountUIDs = [String]()
	private let reAuthAccount: CloudProviderAccount?
	private let authenticateError: Error?

	init(reAuthAccount: CloudProviderAccount, accountUIDs: [String]?) {
		self.reAuthAccount = reAuthAccount
		self.authenticateError = nil
		super.init(accountManager: CloudProviderAccountManagerMock(accountUIDs: accountUIDs))
	}

	init(authenticateError: Error, accountUIDs: [String]?) {
		self.reAuthAccount = nil
		self.authenticateError = authenticateError
		super.init(accountManager: CloudProviderAccountManagerMock(accountUIDs: accountUIDs))
	}

	override func authenticate(_ cloudProviderType: CloudProviderType, from viewController: UIViewController) async throws -> CloudProviderAccount {
		authenticateCalled = true
		if let authenticateError = authenticateError {
			throw authenticateError
		}
		guard let reAuthAccount = reAuthAccount else {
			throw MockError.notMocked
		}
		return reAuthAccount
	}

	override func deauthenticate(account: CloudProviderAccount) async throws -> Bool {
		deauthenticatedAccountUIDs.append(account.accountUID)
		return true
	}
}

private class CloudProviderAccountManagerMock: CloudProviderAccountManager {
	/// `nil` stands for a read that failed.
	private let accountUIDs: [String]?

	init(accountUIDs: [String]?) {
		self.accountUIDs = accountUIDs
	}

	func getAccount(for accountUID: String) throws -> CloudProviderAccount {
		throw MockError.notMocked
	}

	func getAllAccountUIDs() throws -> [String] {
		throw MockError.notMocked
	}

	func getAllAccountUIDs(for type: CloudProviderType) throws -> [String] {
		guard let accountUIDs = accountUIDs else {
			throw MockError.notMocked
		}
		return accountUIDs
	}

	func saveNewAccount(_ account: CloudProviderAccount) throws {}

	func moveAccount(with accountUID: String, to type: CloudProviderType) throws {
		throw MockError.notMocked
	}

	func removeAccount(with accountUID: String) throws {}
}
