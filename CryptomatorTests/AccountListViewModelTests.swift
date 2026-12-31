//
//  AccountListViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 22.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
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
		let accountListViewModel = AccountListViewModelMock(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock, missingLoginCheck: .noneMissing)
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
		let accountListViewModel = AccountListViewModelMock(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock, missingLoginCheck: .noneMissing)
		try accountListViewModel.refreshItems()

		XCTAssertEqual(0, accountListViewModel.accountInfos[0].listPosition)
		XCTAssertEqual(1, accountListViewModel.accountInfos[1].listPosition)

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(1))

		XCTAssertEqual(1, accountListViewModel.accounts.count)
		XCTAssertEqual(1, accountListViewModel.accountInfos.count)

		// No renumber on delete: positions may have gaps and we don't update here
		XCTAssertEqual(0, dbManagerMock.updatedPositions.count)

		await fulfillment(of: [deauthenticated], timeout: 120.0)
		XCTAssertEqual("account1", cloudAuthenticatorMock.deauthenticatedAccounts[0].accountUID)
		XCTAssertEqual([.count(1)], cloudAuthenticatorMock.acceptedLosses)
	}

	func testFailedSignOutRestoresRow() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		cloudAuthenticatorMock.deauthenticateError = MockError.notMocked
		// S3 fetches nothing online after a database change.
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		let publishedRows = PublishedRows(of: accountListViewModel)
		let signOutFailed = XCTestExpectation()
		var signOutError: Error?
		let errorCancellable = accountListViewModel.signOutErrorPublisher.sink { error in
			signOutError = error
			signOutFailed.fulfill()
		}
		try accountListViewModel.refreshItems()

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))
		XCTAssertEqual(["account2"], accountListViewModel.accounts.map { $0.mainLabelText })

		await fulfillment(of: [signOutFailed], timeout: 120.0)
		XCTAssertEqual(.notMocked, signOutError as? MockError)
		XCTAssertEqual(["account1", "account2"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual([[], ["account1", "account2"]], publishedRows.mainLabelTexts)
		errorCancellable.cancel()
	}

	func testSignOutPublishesNothingItself() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		dbManagerMock.removeAccount("account2")
		let publishedRows = PublishedRows(of: accountListViewModel)
		dbManagerMock.onChange?([])
		let deauthenticated = XCTestExpectation()
		cloudAuthenticatorMock.onDeauthenticate = {
			// An S3 sign-out deletes the display name and the account one after the other.
			dbManagerMock.onChange?([])
			dbManagerMock.removeAccount("account1")
			dbManagerMock.onChange?([])
			deauthenticated.fulfill()
		}

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))

		await fulfillment(of: [deauthenticated], timeout: 120.0)
		XCTAssertEqual([[], ["account1"]], publishedRows.mainLabelTexts, "The table would show its message for an empty list twice")
	}

	func testFailedReadDuringSignOutPublishesNoSecondEmptyList() throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()))
		dbManagerMock.removeAccount("account2")
		let publishedRows = PublishedRows(of: accountListViewModel)
		dbManagerMock.onChange?([])

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))
		dbManagerMock.readError = MockError.notMocked
		dbManagerMock.onChange?([])
		dbManagerMock.readError = nil
		dbManagerMock.removeAccount("account1")
		dbManagerMock.onChange?([])

		XCTAssertEqual(1, publishedRows.errorCount)
		XCTAssertEqual([[], ["account1"]], publishedRows.mainLabelTexts)
	}

	func testEmptyAccountListIsPublishedAfterFailedFirstRead() {
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.removeAccount("account1")
		dbManagerMock.removeAccount("account2")
		dbManagerMock.readError = MockError.notMocked
		dbManagerMock.observesImmediately = true
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()))
		let publishedRows = PublishedRows(of: accountListViewModel)
		XCTAssertEqual(1, publishedRows.errorCount)
		XCTAssertEqual([], publishedRows.mainLabelTexts)

		dbManagerMock.readError = nil
		dbManagerMock.onChange?([])
		XCTAssertEqual([[]], publishedRows.mainLabelTexts)
	}

	func testAccountAddedDuringSignOutIsPublished() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		let publishedRows = PublishedRows(of: accountListViewModel)
		dbManagerMock.onChange?([])
		let deauthenticated = XCTestExpectation()
		cloudAuthenticatorMock.onDeauthenticate = {
			dbManagerMock.appendAccount("account3")
			dbManagerMock.onChange?([])
			deauthenticated.fulfill()
		}

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))

		await fulfillment(of: [deauthenticated], timeout: 120.0)
		XCTAssertEqual([[], ["account1", "account2"], ["account2", "account3"]], publishedRows.mainLabelTexts)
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

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))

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

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))
		XCTAssertEqual(["account2"], accountListViewModel.accounts.map { $0.mainLabelText })

		await fulfillment(of: [rowsRestored], timeout: 120.0)
		XCTAssertEqual(["account1"], cloudAuthenticatorMock.deauthenticatedAccounts.map { $0.accountUID })
		XCTAssertEqual(["account1", "account2"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual([[], ["account1", "account2"]], publishedAccounts)
		XCTAssert(signOutErrors.isEmpty)
		listCancellable.cancel()
		errorCancellable.cancel()
	}

	func testDatabaseChangePublishesFetchedUsernamesBeforeFetchError() async {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, accountUID in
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

	func testUnchangedAccountsKeepTheirFetchedUsernames() async throws {
		let dbManagerMock = DatabaseManagerMock()
		var fetchedAccountUIDs = [String]()
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			fetchedAccountUIDs.append(accountUID)
			return OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		let publishedRows = PublishedRows(of: accountListViewModel)
		dbManagerMock.onChange?([])
		try await waitUntil { publishedRows.mainLabelTexts.count == 3 }

		dbManagerMock.onChange?([])

		XCTAssertEqual(["fetched-account1", "fetched-account2"], accountListViewModel.accounts.map { $0.mainLabelText })
		XCTAssertEqual([[], ["(…)", "(…)"], ["fetched-account1", "fetched-account2"]], publishedRows.mainLabelTexts)
		XCTAssertEqual(["account1", "account2"], fetchedAccountUIDs.sorted())
	}

	func testMovedAccountsKeepTheirFetchedUsernames() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		try accountListViewModel.refreshItems()
		try await accountListViewModel.refreshOAuthItems()
		let publishedRows = PublishedRows(of: accountListViewModel)

		try accountListViewModel.moveRow(at: 0, to: 1)
		dbManagerMock.onChange?([])

		XCTAssertEqual([["fetched-account1", "fetched-account2"], ["fetched-account2", "fetched-account1"]], publishedRows.mainLabelTexts)
	}

	func testAddedAccountKeepsTheFetchedUsernamesOfTheOthers() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		try accountListViewModel.refreshItems()
		try await accountListViewModel.refreshOAuthItems()
		let publishedRows = PublishedRows(of: accountListViewModel)

		dbManagerMock.appendAccount("account3")
		dbManagerMock.onChange?([])

		XCTAssertEqual(["fetched-account1", "fetched-account2", "(…)"], publishedRows.mainLabelTexts.last)
	}

	func testDatabaseChangeRetriesFailedFetch() async throws {
		let dbManagerMock = DatabaseManagerMock()
		var isSignedIn = false
		var fetchCount = 0
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			fetchCount += 1
			guard isSignedIn else {
				throw MockError.notMocked
			}
			return OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		let publishedRows = PublishedRows(of: accountListViewModel)
		dbManagerMock.onChange?([])
		try await waitUntil { publishedRows.errorCount == 1 }

		isSignedIn = true
		dbManagerMock.onChange?([])

		try await waitUntil { accountListViewModel.accounts.map(\.mainLabelText) == ["fetched-account1", "fetched-account2"] }
		XCTAssertEqual([[], ["(…)", "(…)"], ["fetched-account1", "fetched-account2"]], publishedRows.mainLabelTexts)
		XCTAssertEqual(4, fetchCount)

		// After the retry has succeeded, only a changed list is fetched again.
		dbManagerMock.onChange?([])
		dbManagerMock.appendAccount("account3")
		dbManagerMock.onChange?([])
		try await waitUntil { accountListViewModel.accounts.last?.mainLabelText == "fetched-account3" }
		XCTAssertEqual(7, fetchCount)
	}

	func testFetchThatEndsAfterTheLastSignOutPublishesNothing() async throws {
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.removeAccount("account2")
		var fetchHasStarted = false
		var fetchMayEnd = false
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			fetchHasStarted = true
			while !fetchMayEnd {
				await Task.yield()
			}
			return OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		let publishedRows = PublishedRows(of: accountListViewModel)
		try accountListViewModel.refreshItems()
		let fetch = Task { try await accountListViewModel.refreshOAuthItems() }
		try await waitUntil { fetchHasStarted }

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))
		fetchMayEnd = true

		try await fetch.value
		XCTAssertEqual([[]], publishedRows.mainLabelTexts)
	}

	func testFetchThatEndsAfterASignOutKeepsTheNamesOfTheOthers() async throws {
		let dbManagerMock = DatabaseManagerMock()
		var fetchHasStarted = false
		var fetchMayEnd = false
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			fetchHasStarted = true
			while !fetchMayEnd {
				await Task.yield()
			}
			return OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		let publishedRows = PublishedRows(of: accountListViewModel)
		try accountListViewModel.refreshItems()
		let fetch = Task { try await accountListViewModel.refreshOAuthItems() }
		try await waitUntil { fetchHasStarted }

		try accountListViewModel.removeRow(at: 0, acceptedLoss: .count(0))
		fetchMayEnd = true

		try await fetch.value
		XCTAssertEqual([[], ["fetched-account2"]], publishedRows.mainLabelTexts)
	}

	func testOAuthUsernamesAreFetchedPerRow() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, accountUID in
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
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, accountUID in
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
		let accountListViewModel = AccountListViewModel(with: .pCloud, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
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
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), signInStatusManager: signInStatusManagerMock, missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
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

	func testChangedServerKeyTakesPrecedenceOverADeniedLogin() throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = true
		signInStatusManagerMock.isServerKeyChangedReturnValue = true
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), signInStatusManager: signInStatusManagerMock, missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in nil })

		try accountListViewModel.refreshItems()
		let warning = LocalizedString.getValue("vaultList.cell.serverKeyChanged")
		XCTAssertEqual([warning, warning], accountListViewModel.accounts.map { $0.warningText })
		XCTAssertEqual([true, true], accountListViewModel.accounts.map(\.isServerKeyChanged))

		signInStatusManagerMock.isServerKeyChangedReturnValue = false
		try accountListViewModel.refreshItems()
		XCTAssertEqual([false, false], accountListViewModel.accounts.map(\.isServerKeyChanged))
	}

	func testAccountAccessRecoveryRemovesSignInWarning() throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "account2" }
		// S3 fetches nothing online after the recovery.
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), signInStatusManager: signInStatusManagerMock)
		let publishedRows = PublishedRows(of: accountListViewModel)
		try accountListViewModel.refreshItems()
		XCTAssertNotNil(accountListViewModel.accounts[1].warningText)

		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { _ in false }
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "account2")
		XCTAssertEqual([nil, nil], accountListViewModel.accounts.map { $0.warningText })
		XCTAssertEqual([[], [nil, nil]], publishedRows.warningTexts)
	}

	func testAccountAccessRecoveryRemovesWarningOfOnlineRefresh() async throws {
		let warningText = LocalizedString.getValue("vaultList.cell.signInRequired")
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		let accountListViewModel = createBoxAccountListViewModel(signInStatusManager: signInStatusManagerMock)
		try accountListViewModel.refreshItems()
		let publishedRows = PublishedRows(of: accountListViewModel)

		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = true
		try await accountListViewModel.refreshOAuthItems()
		XCTAssertEqual([[], [warningText, warningText]], publishedRows.warningTexts)

		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "account1")
		XCTAssertEqual([[], [warningText, warningText], [nil, nil]], publishedRows.warningTexts)
	}

	func testChangedWarningKeepsTheFetchedUsername() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), signInStatusManager: signInStatusManagerMock, missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			nil
		}, fetchLoginInfo: { _, accountUID in
			OAuthLoginInfo(username: "fetched-\(accountUID)")
		})
		try accountListViewModel.refreshItems()
		try await accountListViewModel.refreshOAuthItems()

		// The File Provider extension marks an account without a notification.
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "account2" }
		NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

		XCTAssertEqual(["fetched-account1", "fetched-account2"], accountListViewModel.accounts.map(\.mainLabelText))
		XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map(\.warningText))
	}

	func testStoredUsernameThatIsAlreadyShownChangesNothing() async throws {
		var cachedUsername: String?
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			cachedUsername.map { OAuthLoginInfo(username: $0) }
		}, fetchLoginInfo: { _, _ in
			OAuthLoginInfo(username: "user")
		})
		try accountListViewModel.refreshItems()
		try await accountListViewModel.refreshOAuthItems()

		cachedUsername = "user"
		XCTAssertFalse(try accountListViewModel.refreshItems())
	}

	func testDatabaseChangeRemovesWarningOfOnlineRefresh() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		let accountListViewModel = createBoxAccountListViewModel(dbManager: dbManagerMock, signInStatusManager: signInStatusManagerMock)
		_ = accountListViewModel.startListenForChanges()
		try accountListViewModel.refreshItems()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = true
		try await accountListViewModel.refreshOAuthItems()
		XCTAssertFalse(accountListViewModel.accounts.map(\.warningText).contains(nil))

		// The File Provider extension removes the mark without a notification.
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		dbManagerMock.onChange?([])
		XCTAssertEqual([nil, nil], accountListViewModel.accounts.map(\.warningText))
	}

	func testDeniedAccountAccessShowsWarning() throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		let accountListViewModel = createBoxAccountListViewModel(signInStatusManager: signInStatusManagerMock)
		try accountListViewModel.refreshItems()

		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "account2" }
		NotificationCenter.default.post(name: .accountAccessWasDenied, object: "account2")
		XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map(\.warningText))
	}

	func testWarningThatChangesDuringAFetchIsUpToDate() async throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "account1" }
		var fetchedAccountUIDs = [String]()
		var fetchMayEnd = false
		let accountListViewModel = createBoxAccountListViewModel(signInStatusManager: signInStatusManagerMock, onFetch: { accountUID in
			fetchedAccountUIDs.append(accountUID)
			while accountUID == "account2", !fetchMayEnd {
				await Task.yield()
			}
		})
		try accountListViewModel.refreshItems()
		let fetch = Task { try await accountListViewModel.refreshOAuthItems() }
		try await waitUntil { fetchedAccountUIDs.count == 2 }

		// The File Provider extension changes the marks without a notification.
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "account2" }
		fetchMayEnd = true

		try await fetch.value
		XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map(\.warningText))
	}

	func testFetchForAnOutdatedLoginIsDiscarded() async throws {
		var cachedUsername = "old"
		var fetchHasStarted = false
		var fetchMayEnd = false
		let accountListViewModel = AccountListViewModel(with: .box, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: .noneMissing, cachedLoginInfo: { _, _ in
			OAuthLoginInfo(username: cachedUsername)
		}, fetchLoginInfo: { _, _ in
			fetchHasStarted = true
			while !fetchMayEnd {
				await Task.yield()
			}
			return OAuthLoginInfo(username: "fetched-old")
		})
		try accountListViewModel.refreshItems()
		let fetch = Task { try await accountListViewModel.refreshOAuthItems() }
		try await waitUntil { fetchHasStarted }

		cachedUsername = "new"
		XCTAssertTrue(try accountListViewModel.refreshItems())
		fetchMayEnd = true

		try await fetch.value
		XCTAssertEqual(["new", "new"], accountListViewModel.accounts.map(\.mainLabelText))
	}

	private func createBoxAccountListViewModel(dbManager: DatabaseManager = DatabaseManagerMock(), signInStatusManager: CloudAccountSignInStatusManager, onFetch: @escaping (String) async -> Void = { _ in }) -> AccountListViewModel {
		return AccountListViewModel(with: .box, dbManager: dbManager, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), signInStatusManager: signInStatusManager, missingLoginCheck: .noneMissing, cachedLoginInfo: { _, accountUID in
			OAuthLoginInfo(username: accountUID)
		}, fetchLoginInfo: { _, accountUID in
			await onFetch(accountUID)
			return OAuthLoginInfo(username: accountUID)
		})
	}

	func testSignOutThatFailsWhileTheHeaderFadesOutKeepsIt() async throws {
		let (viewController, _) = try await signOutOfLastAccount(signOutError: MockError.notMocked)
		try await waitUntil { viewController.tableView.numberOfRows(inSection: 0) == 1 && viewController.header.alpha == 1 }
		assertHeaderIsVisible(in: viewController)
	}

	func testAccountAddedAfterTheLastSignOutBringsBackTheHeader() async throws {
		let (viewController, dbManagerMock) = try await signOutOfLastAccount(signOutError: nil)
		try await waitUntil { viewController.tableView.backgroundView != nil }
		XCTAssert(viewController.header.isHidden)
		XCTAssertEqual(0, viewController.tableView.numberOfRows(inSection: 0))

		dbManagerMock.appendAccount("account3")
		dbManagerMock.onChange?([])
		try await waitUntil { viewController.tableView.backgroundView == nil }
		XCTAssertEqual(1, viewController.tableView.numberOfRows(inSection: 0))
		assertHeaderIsVisible(in: viewController)
	}

	private func assertHeaderIsVisible(in viewController: AccountListViewController, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertFalse(viewController.header.isHidden, file: file, line: line)
		XCTAssertEqual(1, viewController.header.alpha, file: file, line: line)
		XCTAssertNil(viewController.tableView.backgroundView, file: file, line: line)
	}

	/// The sign-out ends while the header fades out. Returns once the header has faded out.
	private func signOutOfLastAccount(signOutError: Error?) async throws -> (AccountListViewController, DatabaseManagerMock) {
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.removeAccount("account2")
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		cloudAuthenticatorMock.deauthenticateError = signOutError
		let accountListViewModel = AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock)
		let viewController = FadeRecordingAccountListViewController(with: accountListViewModel)
		cloudAuthenticatorMock.beforeDeauthenticate = { [weak viewController] in
			while viewController?.headerFadesOut == false {
				await Task.yield()
			}
		}
		let window = try showInWindow(viewController)
		// At the default test speed, the header would have faded out before the row is back.
		window.layer.speed = 1
		addTeardownBlock { @MainActor in
			window.isHidden = true
		}
		dbManagerMock.onChange?([])
		window.layoutIfNeeded()
		if signOutError == nil {
			dbManagerMock.removeAccount("account1")
		}

		try viewController.removeRow(at: IndexPath(row: 0, section: 0), acceptedLoss: .count(0))
		try await waitUntil { viewController.headerHasFadedOut }
		return (viewController, dbManagerMock)
	}

	func testSettingsOfferSignInOnlyWhereItRestoresAccess() throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 != "account1" }
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.appendAccount("account3", cloudProviderType: .s3(type: .custom))
		let accountListViewModel = createBoxAccountListViewModel(dbManager: dbManagerMock, signInStatusManager: signInStatusManagerMock)
		try accountListViewModel.refreshItems()
		let viewController = AccountListViewController(with: accountListViewModel)
		let navigationController = UINavigationController(rootViewController: viewController)
		let settingsCoordinator = SettingsCoordinator(navigationController: navigationController)
		viewController.coordinator = settingsCoordinator
		let window = try showInWindow(navigationController)
		defer { window.isHidden = true }

		XCTAssertNotNil(accountListViewModel.accounts[2].warningText)
		for row in [0, 2] {
			viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: row, section: 0))
			XCTAssertNil(navigationController.presentedViewController, "Row \(row)")
		}

		viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
		let alert = try XCTUnwrap(navigationController.presentedViewController as? UIAlertController)
		XCTAssertEqual(LocalizedString.getValue("cloudProvider.error.unauthorized.reauth.title"), alert.title)
	}

	func testSignOutKeepsItsAccountWhenTheListChangesBeforeTheConfirmation() async throws {
		try await assertSignOutKeepsItsAccount { viewController in
			let configuration = viewController.tableView(viewController.tableView, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0))
			let action = try XCTUnwrap(configuration?.actions.first)
			action.handler(action, viewController.view) { _ in }
		}
		try await assertSignOutKeepsItsAccount { viewController in
			let cell = try XCTUnwrap(viewController.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? AccountCell)
			viewController.showLogoutActionSheet(cell.accessoryButton)
			let actionSheet = try XCTUnwrap(viewController.presentedViewController as? UIAlertController)
			actionSheet.dismiss(animated: false)
			try await self.waitUntil { viewController.presentedViewController == nil }
			try XCTUnwrap(actionSheet.actions.first { $0.style == .destructive }).trigger()
		}
	}

	func testAccountIsOnlySignedOutAfterConfirmation() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		let viewController = AccountListViewController(with: AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock))
		let window = try showInWindow(viewController)
		defer { window.isHidden = true }
		dbManagerMock.onChange?([])
		window.layoutIfNeeded()
		let accountButton = try XCTUnwrap(viewController.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? AccountCell).accessoryButton
		func askForConfirmation() async throws {
			viewController.showLogoutActionSheet(accountButton)
			let actionSheet = try await dismissAlert(of: viewController)
			try XCTUnwrap(actionSheet.actions.first { $0.style == .destructive }).trigger()
		}

		// UIKit refuses the confirmation while the action sheet is open.
		viewController.showLogoutActionSheet(accountButton)
		try await waitForPresentedViewController(of: viewController)
		XCTAssert(accountButton.isSelected)
		try XCTUnwrap((viewController.presentedViewController as? UIAlertController)?.actions.first { $0.style == .destructive }).trigger()
		try await waitUntil { !accountButton.isSelected }
		try await dismissAlert(of: viewController)

		try await askForConfirmation()
		var alert = try await dismissAlert(of: viewController)
		try XCTUnwrap(alert.actions.first { $0.style == .cancel }).trigger()

		try await askForConfirmation()
		alert = try await dismissAlert(of: viewController)
		XCTAssertEqual([], cloudAuthenticatorMock.deauthenticatedAccounts.map(\.accountUID))
		try XCTUnwrap(alert.actions.first { $0.style == .destructive }).trigger()

		try await waitUntil { !cloudAuthenticatorMock.deauthenticatedAccounts.isEmpty }
		XCTAssertEqual(["account1"], cloudAuthenticatorMock.deauthenticatedAccounts.map(\.accountUID))
	}

	private func assertSignOutKeepsItsAccount(line: UInt = #line, askForConfirmation: (AccountListViewController) async throws -> Void) async throws {
		let dbManagerMock = DatabaseManagerMock()
		let cloudAuthenticatorMock = CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager())
		let viewController = AccountListViewController(with: AccountListViewModelMock(with: .s3(type: .custom), dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock))
		let window = try showInWindow(viewController)
		defer { window.isHidden = true }
		dbManagerMock.onChange?([])
		window.layoutIfNeeded()

		try await askForConfirmation(viewController)
		try await waitUntil { viewController.presentedViewController is UIAlertController }
		dbManagerMock.replaceAccounts(with: ["account0", "account1", "account2"])
		dbManagerMock.onChange?([])
		window.layoutIfNeeded()
		let alert = try XCTUnwrap(viewController.presentedViewController as? UIAlertController)
		try XCTUnwrap(alert.actions.first { $0.style == .destructive }).trigger()

		try await waitUntil { !cloudAuthenticatorMock.deauthenticatedAccounts.isEmpty }
		XCTAssertEqual(["account1"], cloudAuthenticatorMock.deauthenticatedAccounts.map(\.accountUID), line: line)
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
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock, missingLoginCheck: .noneMissing)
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
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock, missingLoginCheck: .noneMissing)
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
		let accountListViewModel = AccountListViewModel(with: .dropbox, dbManager: dbManagerMock, cloudAuthenticator: cloudAuthenticatorMock, missingLoginCheck: .noneMissing)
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
		let credentialManagerMock = ServerCredentialManagerMock<WebDAVCredential>()
		credentialManagerMock.getCredentialWithClosure = { accountUID in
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

	func testServerRowsReflectEachCredentialState() throws {
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.appendAccount("account3")
		let smbManagerMock = ServerCredentialManagerMock<SMBCredential>()
		smbManagerMock.getCredentialWithClosure = { accountUID in
			switch accountUID {
			case "account1":
				return SMBCredential(host: "nas.local", share: "Files", username: "user", password: "pass", identifier: accountUID)
			case "account2":
				return nil
			default:
				throw CryptomatorKeychainError.unhandledError(status: errSecInteractionNotAllowed)
			}
		}
		let accountListViewModel = AccountListViewModel(with: .smb, dbManager: dbManagerMock, cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), smbCredentialManager: smbManagerMock)
		_ = accountListViewModel.startListenForChanges()

		try accountListViewModel.refreshItems()
		assertRowsReflectEachCredentialState(accountListViewModel.accounts, readableMainLabelText: "nas.local")
		XCTAssertEqual("user • Files", accountListViewModel.accounts.first?.detailLabelText)

		smbManagerMock.getCredentialWithClosure = { SMBCredential(host: "fd00::25", port: 1445, share: "Media", username: "user", password: "pass", domain: "OFFICE", identifier: $0) }
		smbManagerMock.didUpdatePublisher.send(())
		XCTAssertEqual("[fd00::25]:1445", accountListViewModel.accounts.first?.mainLabelText)
		XCTAssertEqual("OFFICE\\user • Media", accountListViewModel.accounts.first?.detailLabelText)
	}

	func testSFTPRowShowsTheStartFolder() throws {
		let sftpManagerMock = ServerCredentialManagerMock<SFTPCredential>()
		sftpManagerMock.getCredentialWithClosure = { accountUID in
			SFTPCredential(host: "example.com", port: accountUID == "account1" ? 22 : 2222, username: "user", authentication: .password("pass"), basePath: accountUID == "account1" ? nil : CloudPath("/data"), hostKey: SFTPHostKey(data: Data()), identifier: accountUID)
		}
		let accountListViewModel = AccountListViewModel(with: .sftp, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), sftpCredentialManager: sftpManagerMock)
		try accountListViewModel.refreshItems()
		XCTAssertEqual(["example.com", "example.com:2222"], accountListViewModel.accounts.map(\.mainLabelText))
		XCTAssertEqual(["user", "user • /data"], accountListViewModel.accounts.map(\.detailLabelText))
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

	func testOAuthAccountWithMissingLoginAsksForSignInUntilItRecovers() throws {
		var signedInAccountUIDs = Set(["account1"])
		let missingLoginCheck = MissingLoginCheck(hasStoredLogin: { signedInAccountUIDs.contains($0.accountUID) })
		let accountListViewModel = AccountListViewModel(with: .googleDrive, dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: missingLoginCheck, cachedLoginInfo: { _, accountUID in
			signedInAccountUIDs.contains(accountUID) ? OAuthLoginInfo(username: "user") : nil
		})

		try accountListViewModel.refreshItems()
		XCTAssertEqual(["user", "(…)"], accountListViewModel.accounts.map(\.mainLabelText))
		XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map(\.warningText))
		XCTAssertEqual([false, false], accountListViewModel.accounts.map(\.isMissingCredential), "A row with a missing credential can't be tapped to sign in")

		signedInAccountUIDs.insert("account2")
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "account2")
		XCTAssertEqual(["user", "user"], accountListViewModel.accounts.map(\.mainLabelText))
		XCTAssertEqual([nil, nil], accountListViewModel.accounts.map(\.warningText))
	}

	func testMicrosoftGraphAccountWithMissingLoginAsksForSignIn() async throws {
		let accountListViewModel = createMicrosoftGraphAccountListViewModel(username: { credentialID in
			guard credentialID == "credential-account1" else {
				throw CloudProviderAccountError.credentialMissing
			}
			return "user"
		})
		let assertRows = {
			XCTAssertEqual(["user", "(…)"], accountListViewModel.accounts.map(\.mainLabelText))
			XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map(\.warningText))
			XCTAssertEqual([false, false], accountListViewModel.accounts.map(\.isMissingCredential), "A row with a missing credential can't be tapped to sign in")
		}

		try accountListViewModel.refreshItems()
		assertRows()

		try await accountListViewModel.refreshMicrosoftGraphItems()
		assertRows()
	}

	func testSharePointAccountsWithMissingLoginShowTheirSite() async throws {
		let microsoftGraphAccounts = ["account1", "account2"].map {
			MicrosoftGraphAccount(accountUID: $0, credentialID: "credential", driveID: "drive", siteURL: URL(string: "https://example.sharepoint.com/sites/\($0)"), type: .sharePoint)
		}
		let accountListViewModel = createMicrosoftGraphAccountListViewModel(accounts: microsoftGraphAccounts, username: { _ in throw CloudProviderAccountError.credentialMissing })
		let expectedDetailLabelTexts = ["example.sharepoint.com/sites/account1 • (…)", "example.sharepoint.com/sites/account2 • (…)"]

		try accountListViewModel.refreshItems()
		XCTAssertEqual(expectedDetailLabelTexts, accountListViewModel.accounts.map(\.detailLabelText))

		await XCTAssertThrowsAsyncError(try await accountListViewModel.refreshMicrosoftGraphItems())
		XCTAssertEqual(expectedDetailLabelTexts, accountListViewModel.accounts.map(\.detailLabelText))
	}

	func testUnreadableMicrosoftGraphLoginHidesNoMissingLogin() throws {
		let accountListViewModel = createMicrosoftGraphAccountListViewModel(username: { credentialID in
			throw credentialID == "credential-account1" ? MockError.notMocked : CloudProviderAccountError.credentialMissing
		})

		try accountListViewModel.refreshItems()

		XCTAssertEqual(["(…)", "(…)"], accountListViewModel.accounts.map(\.mainLabelText))
		XCTAssertEqual([nil, LocalizedString.getValue("vaultList.cell.signInRequired")], accountListViewModel.accounts.map(\.warningText))
	}

	func testMicrosoftGraphLoginUnreadableDuringOnlineRefreshKeepsTheRow() async throws {
		var isReadable = true
		let accountListViewModel = createMicrosoftGraphAccountListViewModel(username: { _ in
			guard isReadable else {
				throw MockError.notMocked
			}
			return "user"
		})
		try accountListViewModel.refreshItems()

		isReadable = false
		await XCTAssertThrowsAsyncError(try await accountListViewModel.refreshMicrosoftGraphItems())

		XCTAssertEqual(["user", "user"], accountListViewModel.accounts.map(\.mainLabelText))
	}

	func testAccountAccessRecoveryRereadsMissingMicrosoftGraphLogin() throws {
		var isSignedIn = false
		let accountListViewModel = createMicrosoftGraphAccountListViewModel(username: { _ in
			guard isSignedIn else {
				throw CloudProviderAccountError.credentialMissing
			}
			return "user"
		})
		try accountListViewModel.refreshItems()
		XCTAssertEqual(["(…)", "(…)"], accountListViewModel.accounts.map(\.mainLabelText))

		isSignedIn = true
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "account1")

		XCTAssertEqual(["user", "user"], accountListViewModel.accounts.map(\.mainLabelText))
		XCTAssertEqual([nil, nil], accountListViewModel.accounts.map(\.warningText))
	}

	private func createMicrosoftGraphAccountListViewModel(accounts: [MicrosoftGraphAccount] = ["account1", "account2"].map { MicrosoftGraphAccount(accountUID: $0, credentialID: "credential-\($0)", type: .oneDrive) }, username: @escaping @MainActor (String) throws -> String) -> AccountListViewModel {
		let accountManagerMock = MicrosoftGraphAccountManagerMock(accounts: accounts)
		let missingLoginCheck = MissingLoginCheck(microsoftGraphAccountManager: accountManagerMock, hasMicrosoftGraphLogin: { credentialID in
			do {
				_ = try username(credentialID)
				return true
			} catch CloudProviderAccountError.credentialMissing {
				return false
			}
		})
		return AccountListViewModel(with: .microsoftGraph(type: accounts[0].type), dbManager: DatabaseManagerMock(), cloudAuthenticator: CloudAuthenticatorMock(accountManager: CloudProviderAccountDBManager()), missingLoginCheck: missingLoginCheck, microsoftGraphAccountManager: accountManagerMock, microsoftGraphUsername: username)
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

/// Records what an account list publishes, starting with the value it published last. That is an empty list if it hasn't published any rows yet.
@MainActor
private class PublishedRows {
	private var rows = [[AccountCellContent]]()
	private(set) var errorCount = 0
	private var subscriber: AnyCancellable?

	var mainLabelTexts: [[String]] {
		rows.map { $0.map(\.mainLabelText) }
	}

	var warningTexts: [[String?]] {
		rows.map { $0.map(\.warningText) }
	}

	init(of accountListViewModel: AccountListViewModel) {
		self.subscriber = accountListViewModel.startListenForChanges().sink { [unowned self] result in
			switch result {
			case let .success(cells):
				rows.append(cells.compactMap { $0 as? AccountCellContent })
			case .failure:
				errorCount += 1
			}
		}
	}
}

private class FadeRecordingAccountListViewController: AccountListViewController {
	private(set) var headerFadesOut = false
	private(set) var headerHasFadedOut = false

	override func fadeOutHeader() async {
		headerFadesOut = true
		await super.fadeOutHeader()
		headerHasFadedOut = true
	}
}

private class DatabaseManagerMock: DatabaseManager {
	var updatedPositions = [AccountListPosition]()
	var readError: Error?
	/// The real `observeCloudProviderAccounts` delivers its first value before it returns.
	var observesImmediately = false
	private(set) var accounts = [AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: "account1", cloudProviderType: .dropbox),
	                                         accountListPosition: AccountListPosition(id: 0, position: 0, accountUID: "account1")),
	                             AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: "account2", cloudProviderType: .dropbox),
	                                         accountListPosition: AccountListPosition(id: 1, position: 1, accountUID: "account2"))]

	/// `.dropbox` stands for a type that the test didn't set, and becomes the type of the list.
	override func getAllAccounts(for cloudProviderType: CloudProviderType) throws -> [AccountInfo] {
		if let readError {
			throw readError
		}
		return accounts.map {
			guard $0.cloudProviderType == .dropbox else {
				return $0
			}
			return AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: $0.accountUID, cloudProviderType: cloudProviderType), accountListPosition: $0.accountListPosition)
		}
	}

	func appendAccount(_ accountUID: String, cloudProviderType: CloudProviderType = .dropbox) {
		accounts.append(AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: accountUID, cloudProviderType: cloudProviderType),
		                            accountListPosition: AccountListPosition(id: Int64(accounts.count), position: accounts.count, accountUID: accountUID)))
	}

	func replaceAccounts(with accountUIDs: [String]) {
		accounts = []
		accountUIDs.forEach { appendAccount($0) }
	}

	func removeAccount(_ accountUID: String) {
		accounts.removeAll { $0.accountUID == accountUID }
	}

	override func updateAccountListPositions(_ positions: [AccountListPosition]) throws {
		updatedPositions = positions
		accounts = positions.compactMap { position in accounts.first { $0.accountUID == position.accountUID } }
	}

	/// Never called, but held like the real observation holds it, so that a strong capture in it shows up as a leak.
	var onError: (@MainActor (Error) -> Void)?
	var onChange: (@MainActor ([CloudProviderAccount]) -> Void)?

	override func observeCloudProviderAccounts(onError: @escaping @MainActor (Error) -> Void, onChange: @escaping @MainActor ([CloudProviderAccount]) -> Void) -> DatabaseCancellable {
		self.onError = onError
		self.onChange = onChange
		if observesImmediately {
			onChange([])
		}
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
	private(set) var acceptedLosses = [UnsentFiles]()
	var deauthenticateError: Error?
	var keepsAccount = false
	var beforeDeauthenticate: (() async -> Void)?
	var onDeauthenticate: (() -> Void)?

	override func deauthenticate(account: CloudProviderAccount, acceptedLoss: UnsentFiles) async throws -> Bool {
		acceptedLosses.append(acceptedLoss)
		await beforeDeauthenticate?()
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
