//
//  AccountListViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 22.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class AccountListViewModelTests: XCTestCase {
	func testMoveRow() throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountManager = CloudProviderAccountDBManager()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: accountManager)
		let accountListViewModel = AccountListViewModelMock(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		try accountListViewModel.refreshItems()

		XCTAssertEqual(0, accountListViewModel.accountInfos[0].listPosition)
		XCTAssertEqual(1, accountListViewModel.accountInfos[1].listPosition)

		try accountListViewModel.moveRow(at: 0, to: 1)
		XCTAssertEqual("account2", accountListViewModel.accountInfos[0].accountUID)
		XCTAssertEqual(0, accountListViewModel.accountInfos[0].listPosition)
		XCTAssertEqual("account1", accountListViewModel.accountInfos[1].accountUID)
		XCTAssertEqual(1, accountListViewModel.accountInfos[1].listPosition)

		XCTAssertEqual("account2", accountListViewModel.accounts[0].mainLabelText)
		XCTAssertEqual("account1", accountListViewModel.accounts[1].mainLabelText)

		XCTAssertEqual("account2", dbManagerMock.updatedPositions[0].accountUID)
		XCTAssertEqual(0, dbManagerMock.updatedPositions[0].position)
		XCTAssertEqual("account1", dbManagerMock.updatedPositions[1].accountUID)
		XCTAssertEqual(1, dbManagerMock.updatedPositions[1].position)
	}

	func testRemoveRow() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountManager = CloudProviderAccountDBManager()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: accountManager)
		let deauthenticated = XCTestExpectation()
		cloudAuthenticatorMock.onDeauthenticate = { deauthenticated.fulfill() }
		let accountListViewModel = AccountListViewModelMock(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		try accountListViewModel.refreshItems()

		XCTAssertEqual(0, accountListViewModel.accountInfos[0].listPosition)
		XCTAssertEqual(1, accountListViewModel.accountInfos[1].listPosition)

		try accountListViewModel.removeRow(at: 0)

		XCTAssertEqual(1, accountListViewModel.accounts.count)
		XCTAssertEqual(1, accountListViewModel.accountInfos.count)

		// No renumber on delete: positions may have gaps and we don't update here
		XCTAssertEqual(0, dbManagerMock.updatedPositions.count)

		await fulfillment(of: [deauthenticated], timeout: 120.0)
		XCTAssertEqual("account1", cloudAuthenticatorMock.deauthenticatedAccounts[0].accountUID)
	}

	func testFailedSignOutRestoresRow() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		cloudAuthenticatorMock.deauthenticateError = MockError.notMocked
		// S3 fetches nothing online after a database change.
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		var publishedAccounts = [[String]]()
		let listCancellable = accountListViewModel.startListenForChanges().sink { result in
			if case let .success(cells) = result {
				publishedAccounts.append(cells.compactMap { ($0 as? AccountCellContent)?.mainLabelText })
			}
		}
		let signOutFailed = XCTestExpectation()
		var signOutError: Error?
		let errorCancellable = accountListViewModel.signOutErrorPublisher.sink { error in
			signOutError = error
			signOutFailed.fulfill()
		}
		try accountListViewModel.refreshItems()

		try accountListViewModel.removeRow(at: 0)
		XCTAssertEqual(["account2"], accountListViewModel.accounts.map { $0.mainLabelText })

		await fulfillment(of: [signOutFailed], timeout: 120.0)
		XCTAssertEqual(.notMocked, signOutError as? MockError)
		XCTAssertEqual(["account1", "account2"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual([[], ["account1", "account2"]], publishedAccounts)

		// The next database change is published again, so the flag that hides the removal's own change was reset.
		dbManagerMock.onChange?([])
		XCTAssertEqual(3, publishedAccounts.count)
		listCancellable.cancel()
		errorCancellable.cancel()
	}

	func testS3AccountWithMissingCredentialStaysListed() throws {
		try assertAccountWithMissingCredentialStaysListed(cloudProviderType: .s3(type: .custom))
	}

	func testWebDAVAccountWithMissingCredentialStaysListed() throws {
		try assertAccountWithMissingCredentialStaysListed(cloudProviderType: .webDAV(type: .custom))
	}

	func testDatabaseChangeDuringSignOutKeepsRowRemoved() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		// S3 fetches nothing online after a database change.
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		_ = accountListViewModel.startListenForChanges()
		try accountListViewModel.refreshItems()
		let deauthenticated = XCTestExpectation()
		cloudAuthenticatorMock.onDeauthenticate = {
			// A database change arrives while the database still holds the signing-out account.
			dbManagerMock.onChange?([])
			deauthenticated.fulfill()
		}

		try accountListViewModel.removeRow(at: 0)

		await fulfillment(of: [deauthenticated], timeout: 120.0)
		XCTAssertEqual(["account2"], accountListViewModel.accountInfos.map { $0.accountUID })
		XCTAssertEqual(["account2"], accountListViewModel.accounts.map { $0.mainLabelText })

		// Once the sign-out has ended, a database change shows whatever the database holds again.
		dbManagerMock.onChange?([])
		XCTAssertEqual(["account1", "account2"], accountListViewModel.accountInfos.map { $0.accountUID })
	}

	func testKeptAccountRestoresRow() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		cloudAuthenticatorMock.keepsAccount = true
		// S3 fetches nothing online after a database change.
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		let rowsRestored = XCTestExpectation()
		var publishedAccounts = [[String]]()
		let listCancellable = accountListViewModel.startListenForChanges().sink { result in
			if case let .success(cells) = result {
				publishedAccounts.append(cells.compactMap { ($0 as? AccountCellContent)?.mainLabelText })
				if publishedAccounts.count == 2 {
					rowsRestored.fulfill()
				}
			}
		}
		var signOutErrors = [Error]()
		let errorCancellable = accountListViewModel.signOutErrorPublisher.sink { error in
			signOutErrors.append(error)
		}
		try accountListViewModel.refreshItems()

		try accountListViewModel.removeRow(at: 0)
		XCTAssertEqual(["account2"], accountListViewModel.accounts.map { $0.mainLabelText })

		await fulfillment(of: [rowsRestored], timeout: 120.0)
		XCTAssertEqual(["account1"], cloudAuthenticatorMock.deauthenticatedAccounts.map { $0.accountUID })
		XCTAssertEqual(["account1", "account2"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual([[], ["account1", "account2"]], publishedAccounts)
		XCTAssert(signOutErrors.isEmpty)

		// The next database change is published again, so the flag that hides the removal's own change was reset.
		dbManagerMock.onChange?([])
		XCTAssertEqual(3, publishedAccounts.count)
		listCancellable.cancel()
		errorCancellable.cancel()
	}

	func testDatabaseChangePublishesFetchedUsernamesBeforeFetchError() async {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), cachedLoginInfo: { _, accountUID in
			accountUID == "account1" ? OAuthLoginInfo(username: "cached-account1") : nil
		}, fetchLoginInfo: { _, accountUID in
			guard accountUID == "account2" else {
				throw MockError.notMocked
			}
			return OAuthLoginInfo(username: "fetched-account2")
		})
		let fetchFailed = XCTestExpectation()
		var publishedAccounts = [[String]?]()
		var publishedError: Error?
		let listCancellable = accountListViewModel.startListenForChanges().sink { result in
			switch result {
			case let .success(cells):
				publishedAccounts.append(cells.compactMap { ($0 as? AccountCellContent)?.mainLabelText })
			case let .failure(error):
				publishedAccounts.append(nil)
				publishedError = error
				fetchFailed.fulfill()
			}
		}

		dbManagerMock.onChange?([])

		await fulfillment(of: [fetchFailed], timeout: 120.0)
		XCTAssertEqual([[], ["cached-account1", "(…)"], ["cached-account1", "fetched-account2"], nil], publishedAccounts)
		XCTAssertEqual(.notMocked, publishedError as? MockError)
		listCancellable.cancel()
	}

	func testOAuthUsernamesAreFetchedPerRow() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), cachedLoginInfo: { _, accountUID in
			accountUID == "account1" ? OAuthLoginInfo(username: "cached-account1") : nil
		}, fetchLoginInfo: { _, accountUID in
			guard accountUID == "account2" else {
				throw MockError.notMocked
			}
			return OAuthLoginInfo(username: "fetched-account2")
		})
		try accountListViewModel.refreshItems()
		XCTAssertEqual(["cached-account1", "(…)"], accountListViewModel.accounts.map { $0.mainLabelText })

		await XCTAssertThrowsAsyncError(try await accountListViewModel.refreshOAuthItems()) { error in
			XCTAssertEqual(.notMocked, error as? MockError)
		}
		XCTAssertEqual(["cached-account1", "fetched-account2"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual(2, accountListViewModel.accountInfos.count)
	}

	func testTeamNameIsShownBelowUsernameBeforeAndAfterFetch() async throws {
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), cachedLoginInfo: { _, accountUID in
			OAuthLoginInfo(username: "alice@example.com", teamName: accountUID == "account1" ? "Cached Team" : nil)
		}, fetchLoginInfo: { _, accountUID in
			OAuthLoginInfo(username: "alice@example.com", teamName: accountUID == "account1" ? "Fetched Team" : nil)
		})
		try accountListViewModel.refreshItems()
		XCTAssertEqual(["alice@example.com", "alice@example.com"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual(["Cached Team", nil], accountListViewModel.accounts.map { $0.detailLabelText })

		try await accountListViewModel.refreshOAuthItems()
		XCTAssertEqual(["Fetched Team", nil], accountListViewModel.accounts.map { $0.detailLabelText })
	}

	func testUnreadableCachedUsernameShowsPlaceholder() throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModel(with: .pCloud, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), cachedLoginInfo: { _, _ in
			throw MockError.notMocked
		}, fetchLoginInfo: { _, _ in
			throw MockError.notMocked
		})
		try accountListViewModel.refreshItems()
		XCTAssertEqual(["(…)", "(…)"], accountListViewModel.accounts.map { $0.mainLabelText })
	}

	func testSignInRequiredAccountShowsWarningBeforeAndAfterFetch() async throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "account2" }
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), signInStatusManager: signInStatusManagerMock, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		try accountListViewModel.refreshItems()
		XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map { $0.warningText })

		try await accountListViewModel.refreshOAuthItems()
		XCTAssertEqual(["fetched-account1", "fetched-account2"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map { $0.warningText })
	}

	func testAccountAccessRecoveryRemovesSignInWarning() throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "account2" }
		let accountListViewModel = AccountListViewModelMock(with: .dropbox, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), signInStatusManager: signInStatusManagerMock)
		var publishedWarningTexts = [[String?]]()
		let listCancellable = accountListViewModel.startListenForChanges().sink { result in
			if case let .success(cells) = result {
				publishedWarningTexts.append(cells.compactMap { $0 as? AccountCellContent }.map { $0.warningText })
			}
		}
		try accountListViewModel.refreshItems()

		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { _ in false }
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "account2")
		XCTAssertEqual([nil, nil], accountListViewModel.accounts.map { $0.warningText })
		XCTAssertEqual([[], [nil, nil]], publishedWarningTexts)
		listCancellable.cancel()
	}

	func testClosedAccountListIsReleased() async throws {
		let dbManagerMock = DatabaseManagerMock()
		var accountListViewModel: AccountListViewModel? = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock)
		var viewController: AccountListViewController? = try AccountListViewController(with: XCTUnwrap(accountListViewModel))
		weak let releasedViewModel = accountListViewModel
		weak let releasedViewController = viewController
		let window = try showInWindow(XCTUnwrap(viewController))
		defer { window.isHidden = true }
		dbManagerMock.onChange?([])
		window.layoutIfNeeded()
		XCTAssertNotNil(viewController?.tableView.cellForRow(at: IndexPath(row: 0, section: 0)))

		window.rootViewController = nil
		viewController = nil
		accountListViewModel = nil

		try await waitUntil { releasedViewController == nil && releasedViewModel == nil }
	}

	func testWebDAVAccountCellContent() throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountManager = CloudProviderAccountDBManager()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: accountManager)
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		let baseURL = try XCTUnwrap(URL(string: "https://www.example.com"))
		let webDAVCredential = WebDAVCredential(baseURL: baseURL, username: "Alice", password: "Bob", allowedCertificate: nil)
		let accountCellContent = accountListViewModel.createAccountCellContent(for: webDAVCredential)
		XCTAssertEqual("www.example.com", accountCellContent.mainLabelText)
		XCTAssertEqual("Alice", accountCellContent.detailLabelText)
	}

	func testWebDAVAccountCellContentWithPathInDetailLabel() throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountManager = CloudProviderAccountDBManager()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: accountManager)
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		let baseURL = try XCTUnwrap(URL(string: "https://www.example.com/path"))
		let webDAVCredential = WebDAVCredential(baseURL: baseURL, username: "Alice", password: "Bob", allowedCertificate: nil)
		let accountCellContent = accountListViewModel.createAccountCellContent(for: webDAVCredential)
		XCTAssertEqual("www.example.com", accountCellContent.mainLabelText)
		XCTAssertEqual("Alice • /path", accountCellContent.detailLabelText)
	}

	func testWebDAVAccountCellContentWithUnknownHost() throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountManager = CloudProviderAccountDBManager()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: accountManager)
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		let baseURL = try XCTUnwrap(URL(string: "www"))
		let webDAVCredential = WebDAVCredential(baseURL: baseURL, username: "Alice", password: "Bob", allowedCertificate: nil)
		let accountCellContent = accountListViewModel.createAccountCellContent(for: webDAVCredential)
		XCTAssertEqual("<unknown-host>", accountCellContent.mainLabelText)
		XCTAssertEqual("Alice • www", accountCellContent.detailLabelText)
	}

	func testAccountCellContentShowsNonDefaultSchemeAndPort() throws {
		let accountListViewModel = AccountListViewModel(with: .webDAV(type: .custom), dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()))
		let expectedMainLabelTexts = [
			"https://www.example.com:443": "www.example.com",
			"https://www.example.com:8443": "www.example.com:8443",
			"http://www.example.com": "http://www.example.com",
			"http://www.example.com:80": "http://www.example.com",
			"HTTP://www.example.com:8080": "http://www.example.com:8080",
			"http://[::1]:8080": "http://[::1]:8080"
		]
		for (url, expectedMainLabelText) in expectedMainLabelTexts {
			let webDAVCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: url)), username: "Alice", password: "Bob", allowedCertificate: nil)
			XCTAssertEqual(expectedMainLabelText, accountListViewModel.createAccountCellContent(for: webDAVCredential).mainLabelText, url)
			let s3Credential = try S3Credential(accessKey: "access-key", secretKey: "secret-key", url: XCTUnwrap(URL(string: url)), bucket: "bucket", region: "region")
			XCTAssertEqual("\(expectedMainLabelText) • bucket", accountListViewModel.createAccountCellContent(for: s3Credential, displayName: "Display Name").detailLabelText, url)
		}
	}

	func testWebDAVRowsReflectEachCredentialState() throws {
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.appendAccount("account3")
		let credentialManagerMock = WebDAVCredentialManagerMock()
		credentialManagerMock.getCredentialFromKeychainWithClosure = { accountUID in
			switch accountUID {
			case "account1":
				return WebDAVCredential(baseURL: URL(string: "https://example.com")!, username: "user", password: "pass", allowedCertificate: nil, identifier: accountUID)
			case "account2":
				return nil
			default:
				throw CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)
			}
		}
		let accountListViewModel = AccountListViewModel(with: .webDAV(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), webDAVCredentialManager: credentialManagerMock)

		try accountListViewModel.refreshItems()

		assertRowsReflectEachCredentialState(accountListViewModel.accounts, readableMainLabelText: "example.com")
	}

	func testS3RowsReflectEachCredentialState() throws {
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.appendAccount("account3")
		let credentialManagerMock = S3CredentialManagerTypeMock()
		credentialManagerMock.getCredentialWithClosure = { accountUID in
			switch accountUID {
			case "account1":
				return S3Credential(accessKey: "access", secretKey: "secret", url: URL(string: "https://example.com")!, bucket: "bucket", region: "region", identifier: accountUID)
			case "account2":
				return nil
			default:
				throw CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)
			}
		}
		credentialManagerMock.getDisplayNameForReturnValue = "Display Name"
		let accountListViewModel = AccountListViewModel(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), s3CredentialManager: credentialManagerMock)

		try accountListViewModel.refreshItems()

		assertRowsReflectEachCredentialState(accountListViewModel.accounts, readableMainLabelText: "Display Name")
	}

	func testSavedS3CredentialRereadsRows() throws {
		let credentialManagerMock = S3CredentialManagerTypeMock()
		credentialManagerMock.getDisplayNameForReturnValue = "Display Name"
		let accountListViewModel = AccountListViewModel(with: .s3(type: .custom), dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), s3CredentialManager: credentialManagerMock)
		try accountListViewModel.refreshItems()
		XCTAssertEqual([true, true], accountListViewModel.accounts.map(\.isMissingCredential))

		credentialManagerMock.getCredentialWithClosure = { accountUID in
			S3Credential(accessKey: "access", secretKey: "secret", url: URL(string: "https://example.com")!, bucket: "bucket", region: "region", identifier: accountUID)
		}
		NotificationCenter.default.post(name: .s3CredentialDidSave, object: "account1")

		XCTAssertEqual([false, false], accountListViewModel.accounts.map(\.isMissingCredential))
		XCTAssertEqual(["Display Name", "Display Name"], accountListViewModel.accounts.map(\.mainLabelText))
	}

	private func assertRowsReflectEachCredentialState(_ accounts: [AccountCellContent], readableMainLabelText: String, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual([readableMainLabelText, LocalizedString.getValue("accountList.missingCredential"), "(…)"], accounts.map(\.mainLabelText), file: file, line: line)
		XCTAssertEqual([false, true, false], accounts.map(\.isMissingCredential), file: file, line: line)
	}

	private func assertAccountWithMissingCredentialStaysListed(cloudProviderType: CloudProviderType) throws {
		// No S3 or WebDAV credential is stored under these account UIDs.
		let accountListViewModel = AccountListViewModel(with: cloudProviderType, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()))
		try accountListViewModel.refreshItems()

		XCTAssertEqual(["account1", "account2"], accountListViewModel.accountInfos.map { $0.accountUID })
		XCTAssertEqual([true, true], accountListViewModel.accounts.map { $0.isMissingCredential })
	}
}

private class DatabaseManagerMock: DatabaseManager {
	var updatedPositions = [AccountListPosition]()
	private(set) var accounts = [AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: "account1", cloudProviderType: .dropbox),
	                                         accountListPosition: AccountListPosition(id: 0, position: 0, accountUID: "account1")),
	                             AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: "account2", cloudProviderType: .dropbox),
	                                         accountListPosition: AccountListPosition(id: 1, position: 1, accountUID: "account2"))]

	override func getAllAccounts(for: CloudProviderType) throws -> [AccountInfo] {
		return accounts
	}

	func appendAccount(_ accountUID: String) {
		accounts.append(AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: accountUID, cloudProviderType: .dropbox),
		                            accountListPosition: AccountListPosition(id: Int64(accounts.count), position: accounts.count, accountUID: accountUID)))
	}

	override func updateAccountListPositions(_ positions: [AccountListPosition]) throws {
		updatedPositions = positions
	}

	/// Never called, but held like the real observation holds it, so that a strong capture in it shows up as a leak.
	var onError: (@MainActor (Error) -> Void)?
	var onChange: (@MainActor ([CloudProviderAccount]) -> Void)?

	override func observeCloudProviderAccounts(onError: @escaping @MainActor (Error) -> Void, onChange: @escaping @MainActor ([CloudProviderAccount]) -> Void) -> DatabaseCancellable {
		self.onError = onError
		self.onChange = onChange
		return AnyDatabaseCancellable {}
	}
}

private class AccountListViewModelMock: AccountListViewModel {
	override func createAccountCellContent(from accountInfo: AccountInfo) throws -> AccountCellContent {
		return AccountCellContent(mainLabelText: accountInfo.accountUID, detailLabelText: nil)
	}
}

private class CloudAuthenticatorMock: CloudAuthenticator {
	var deauthenticatedAccounts = [CloudProviderAccount]()
	var deauthenticateError: Error?
	var keepsAccount = false
	var onDeauthenticate: (() -> Void)?

	override func deauthenticate(account: CloudProviderAccount) async throws -> Bool {
		defer {
			onDeauthenticate?()
		}
		if let deauthenticateError = deauthenticateError {
			throw deauthenticateError
		}
		deauthenticatedAccounts.append(account)
		return !keepsAccount
	}
}
