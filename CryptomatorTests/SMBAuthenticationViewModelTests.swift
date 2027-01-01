//
//  SMBAuthenticationViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class SMBAuthenticationViewModelTests: XCTestCase {
	private var verifierMock: SMBCredentialVerifierTypeMock!
	private var credentialManagerMock: ServerCredentialManagerMock<SMBCredential>!
	private var cloudProviderUpdatingMock: CloudProviderUpdatingMock!
	private var vaultManagerMock: VaultManagerMock!
	private let storedCredential = SMBCredential(host: "nas.local", port: 1445, share: "Files", username: "user", password: "old", domain: "OFFICE", identifier: "account-1")

	override func setUp() async throws {
		try await super.setUp()
		verifierMock = SMBCredentialVerifierTypeMock()
		credentialManagerMock = ServerCredentialManagerMock()
		cloudProviderUpdatingMock = CloudProviderUpdatingMock()
		vaultManagerMock = VaultManagerMock()
	}

	func testLoginListsTheSharesAndSavesTheChosenOne() async throws {
		verifierMock.listSharesForReturnValue = ["Media", "Files"]
		let viewModel = makeViewModel()
		fill(viewModel, server: "smb://nas.local:1445/Ignored", username: "OFFICE\\user")

		let shareList = try await logIn(viewModel)
		XCTAssertEqual(["Files", "Media"], shareList.shares)
		XCTAssertNil(shareList.selectedShare)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		// The form empties its password while the list is shown.
		viewModel.password = ""

		let credential = try await choose("Media", in: shareList)

		XCTAssertEqual(SMBCredential(host: "nas.local", port: 1445, share: "Media", username: "user", password: "pass", domain: "OFFICE", identifier: viewModel.credentialIdentifier), credential)
		XCTAssertEqual([credential], verifierMock.verifyCredentialReceivedInvocations)
		XCTAssertEqual([credential], credentialManagerMock.saveCredentialReceivedInvocations)
		XCTAssertEqual([credential.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testUsualPortAndMissingDomain() async throws {
		let viewModel = makeViewModel()
		fill(viewModel, server: "nas.local", username: "user")
		_ = try await logIn(viewModel)
		XCTAssertEqual(445, verifierMock.listSharesForReceivedInvocations.first?.port)
		XCTAssertEqual("user", verifierMock.listSharesForReceivedInvocations.first?.username)
		XCTAssertNil(verifierMock.listSharesForReceivedInvocations.first?.domain)
	}

	func testRefusedListStillLetsTheUserTypeAShare() async throws {
		for error in [SMBError.status(0xC000_0022), .unexpectedResponse] {
			verifierMock.listSharesForThrowableError = error
			let viewModel = makeViewModel()
			fill(viewModel)
			let shareList = try await logIn(viewModel)
			XCTAssert(shareList.shares.isEmpty)
			let credential = try await choose("Hidden", in: shareList)
			XCTAssertEqual("Hidden", credential.share)
		}
	}

	func testLoginErrorsNameTheirReason() async throws {
		let expectedErrors: [(Error, Error)] = [
			(CloudProviderError.unauthorized, ServerAuthenticationError.smbLoginRejected),
			(CloudProviderError.noInternetConnection, ServerAuthenticationError.serverUnreachable),
			(SMBAuthenticatorError.localNetworkAccessDenied, SMBAuthenticatorError.localNetworkAccessDenied),
			(SMBAuthenticatorError.unsupportedProtocolVersion, SMBAuthenticatorError.unsupportedProtocolVersion),
			(SMBError.signatureMismatch, SMBError.signatureMismatch),
			(SMBError.insecureNegotiation, SMBError.insecureNegotiation),
			(SMBError.encryptionUnavailable, SMBError.encryptionUnavailable),
			(SMBError.guestSession, SMBError.guestSession)
		]
		for (error, expectedError) in expectedErrors {
			verifierMock.listSharesForThrowableError = error
			let viewModel = makeViewModel()
			fill(viewModel)
			viewModel.logIn()
			try await assertError(expectedError, in: viewModel)
			XCTAssertNotNil((expectedError as? LocalizedError)?.errorDescription, "\(error)")
		}
	}

	func testRefusedShareIsNotSaved() async throws {
		let viewModel = makeViewModel()
		fill(viewModel)
		let shareList = try await logIn(viewModel)
		for (error, expectedError) in [(SMBAuthenticatorError.shareAccessDenied as Error, SMBAuthenticatorError.shareAccessDenied as Error), (CloudProviderError.noInternetConnection, ServerAuthenticationError.serverUnreachable), (SMBError.signatureMismatch, SMBError.signatureMismatch), (SMBError.insecureNegotiation, SMBError.insecureNegotiation), (SMBError.encryptionUnavailable, SMBError.encryptionUnavailable), (SMBError.guestSession, SMBError.guestSession)] {
			verifierMock.verifyCredentialThrowableError = error
			await XCTAssertThrowsAsyncError(try await choose("Files", in: shareList)) { XCTAssertEqual(expectedError as NSError, $0 as NSError) }
		}
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testInvalidServerAddressIsRefused() async throws {
		let viewModel = makeViewModel()
		fill(viewModel, server: "https://nas.local")
		viewModel.logIn()
		try await assertError(ServerAuthenticationError.invalidServerAddress, in: viewModel)
		XCTAssert(verifierMock.listSharesForReceivedInvocations.isEmpty)
	}

	func testLoginOfAnExistingAccountUpdatesIt() async throws {
		credentialManagerMock.saveCredentialClosure = { credential in
			if credential.identifier != "account-1" {
				throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: "account-1")
			}
		}
		let viewModel = makeViewModel()
		fill(viewModel, server: "nas.local:1445", username: "OFFICE\\user")
		let credential = try await choose("Files", in: logIn(viewModel))
		XCTAssertEqual(SMBCredential(host: "nas.local", port: 1445, share: "Files", username: "user", password: "pass", domain: "OFFICE", identifier: "account-1"), credential)
		XCTAssertEqual(credential, credentialManagerMock.saveCredentialReceivedInvocations.last)
		XCTAssertEqual(["account-1"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
		XCTAssertEqual(["account-1"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
	}

	/// In another network, the same address can belong to another server.
	func testLoginThatFindsOtherVaultsDoesNotReplaceTheOneOfAnAccount() async throws {
		credentialManagerMock.saveCredentialClosure = { credential in
			if credential.identifier != "account-1" {
				throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: "account-1")
			}
		}
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError = CloudProviderAccountError.loginHoldsOtherVaults
		let viewModel = makeViewModel()
		fill(viewModel)
		let shareList = try await logIn(viewModel)
		await XCTAssertThrowsAsyncError(try await choose("Files", in: shareList)) { XCTAssertEqual(CloudProviderAccountError.loginHoldsOtherVaults as NSError, $0 as NSError) }
		XCTAssertFalse(credentialManagerMock.saveCredentialReceivedInvocations.contains { $0.identifier == "account-1" })
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testAddedAndRepairedLoginWithChangedVaultsAskFromTheShareList() async throws {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work", "Family"]
		credentialManagerMock.saveCredentialClosure = { credential in
			if credential.identifier != "account-1" {
				throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: "account-1")
			}
		}
		for viewModel in [makeViewModel(), makeRepairViewModel()] {
			credentialManagerMock.saveCredentialReceivedInvocations = []
			cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations = []
			fill(viewModel)
			let shareList = try await logIn(viewModel)
			for agrees in [false, true] {
				var questions = [[String]]()
				let credential = try await choose("Files", in: shareList) {
					questions.append($0)
					return agrees
				}
				XCTAssertEqual([["Work", "Family"]], questions)
				XCTAssertEqual(agrees ? "account-1" : nil, credential?.identifier)
				XCTAssertEqual(agrees ? 1 : 0, credentialManagerMock.saveCredentialReceivedInvocations.count { $0.identifier == "account-1" })
				XCTAssertEqual(agrees ? ["account-1"] : [], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
			}
		}
	}

	func testFormIsReleasedAfterItShowedTheShares() async throws {
		weak var releasedViewModel: SMBAuthenticationViewModel?
		for isEditing in [false, true] {
			try await showSharesAndClose(isEditing: isEditing) { releasedViewModel = $0 }
			XCTAssertNil(releasedViewModel, "Kept the login, editing: \(isEditing)")
		}
	}

	private func showSharesAndClose(isEditing: Bool, _ remember: (SMBAuthenticationViewModel) -> Void) async throws {
		let viewModel = isEditing ? makeEditViewModel() : makeViewModel()
		fill(viewModel)
		viewModel.showShares()
		_ = try await waitForShareList(of: viewModel)
		remember(viewModel)
	}

	func testLoginIsOnlyPossibleWithEveryField() {
		let viewModel = makeViewModel()
		let recorder = viewModel.saveDisabled.recordNext(5)
		viewModel.server = " "
		viewModel.username = "user"
		viewModel.password = "pass"
		viewModel.server = "nas.local"
		XCTAssertEqual([true, true, true, true, false], recorder.getElements())
	}

	// MARK: - Editing

	func testEditingKeepsTheShareAndChecksTheVaults() async throws {
		let viewModel = makeEditViewModel()
		XCTAssertEqual("nas.local:1445", viewModel.server)
		XCTAssertEqual("OFFICE\\user", viewModel.username)
		XCTAssertEqual("Files", viewModel.share)
		viewModel.password = "new"

		viewModel.logIn()

		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(SMBCredential(host: "nas.local", port: 1445, share: "Files", username: "user", password: "new", domain: "OFFICE", identifier: "account-1"), credential)
		XCTAssertEqual([credential], credentialManagerMock.saveCredentialReceivedInvocations)
		XCTAssertEqual(["account-1"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
		XCTAssert(verifierMock.listSharesForReceivedInvocations.isEmpty)
	}

	func testChoosingAnotherShareWhileEditingSavesNothingYet() async throws {
		verifierMock.listSharesForReturnValue = ["Files", "Media"]
		let viewModel = makeEditViewModel()
		viewModel.showShares()
		let shareList = try await waitForShareList(of: viewModel)
		XCTAssertEqual("Files", shareList.selectedShare)
		guard case let .selection(select) = shareList.purpose else {
			return XCTFail("Would sign in at once")
		}
		select("Media")
		XCTAssertEqual("Media", viewModel.share)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
	}

	func testEditingRefusesOtherVaultsAndTheLoginOfAnotherAccount() async throws {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError = CloudProviderAccountError.loginHoldsOtherVaults
		var viewModel = makeEditViewModel()
		viewModel.logIn()
		try await assertError(CloudProviderAccountError.loginHoldsOtherVaults, in: viewModel)

		credentialManagerMock.identifierOfOtherAccountWithSameLoginAsReturnValue = "account-2"
		viewModel = makeEditViewModel()
		viewModel.logIn()
		try await assertError(ServerAuthenticationError.credentialBelongsToAnotherAccount, in: viewModel)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testEditedLoginWithChangedVaultsIsSavedOnlyIfTheUserAgrees() async throws {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work"]
		let viewModel = makeEditViewModel()
		viewModel.password = "new"
		var questions = [[String]]()
		viewModel.askAboutChangedVaults = {
			questions.append($0)
			return false
		}
		viewModel.logIn()
		try await waitForResult(of: viewModel)
		guard case .notLoggedIn = viewModel.loginState else {
			return XCTFail("Unexpected state: \(viewModel.loginState)")
		}
		XCTAssertEqual([["Work"]], questions)
		XCTAssertEqual("new", viewModel.password)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)

		viewModel.askAboutChangedVaults = { _ in true }
		viewModel.logIn()
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual([credential], credentialManagerMock.saveCredentialReceivedInvocations)
		XCTAssertEqual(["account-1"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testRepairStartsEmptyAndKeepsTheAccount() async throws {
		let viewModel = makeRepairViewModel()
		XCTAssert(viewModel.server.isEmpty)
		XCTAssertFalse(viewModel.showsShare)
		fill(viewModel)
		let credential = try await choose("Files", in: logIn(viewModel))
		XCTAssertEqual("account-1", credential.identifier)
		XCTAssertEqual(["account-1"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
	}

	// MARK: - Screens

	func testPasswordIsRemovedWhileTheFormIsHidden() {
		let viewModel = makeViewModel()
		viewModel.password = "secret"
		let viewController = SMBAuthenticationViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()
		viewController.beginAppearanceTransition(true, animated: false)
		viewController.endAppearanceTransition()

		viewController.beginAppearanceTransition(false, animated: true)
		XCTAssert(viewModel.password.isEmpty)

		// A cancelled swipe brings the form back.
		viewController.beginAppearanceTransition(true, animated: true)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.password)
	}

	func testFormAsksAboutChangedVaults() async throws {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work"]
		let viewModel = makeEditViewModel()

		try await assertAsksAboutChangedVaults(SMBAuthenticationViewController(viewModel: viewModel),
		                                       logIn: viewModel.logIn,
		                                       isLoggingIn: { if case .authenticating = viewModel.loginState { true } else { false } },
		                                       savedLoginsCount: { credentialManagerMock.saveCredentialReceivedInvocations.count })
	}

	func testTypedShareIsChosen() async throws {
		var chosenShares = [String]()
		let viewController = SMBShareListViewController(viewModel: SMBShareListViewModel(shares: ["Files"], selectedShare: nil, purpose: .selection { chosenShares.append($0) }))
		let window = try showInWindow(viewController)
		defer { window.isHidden = true }
		XCTAssertEqual(2, viewController.tableView.numberOfRows(inSection: 0))

		for enteredShare in [" ", " Hidden "] {
			viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
			(viewController.presentedViewController as? UIAlertController)?.textFields?.first?.text = enteredShare
			let alert = try await dismissAlert(of: viewController)
			try XCTUnwrap(alert.preferredAction).trigger()
		}
		viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))

		XCTAssertEqual(["Hidden", "Files"], chosenShares)
	}

	func testShareListAsksInsteadOfShowingProgress() async throws {
		var answers = [Bool]()
		var showsProgressAfterAnswer = [Bool]()
		weak var shareListViewController: UIViewController?
		let viewController = SMBShareListViewController(viewModel: SMBShareListViewModel(shares: ["Files"], selectedShare: nil, purpose: .login { [storedCredential] _, askAboutChangedVaults in
			let isConfirmed = await askAboutChangedVaults(["Work", "Family"])
			answers.append(isConfirmed)
			showsProgressAfterAnswer.append(shareListViewController?.presentedViewController != nil)
			return isConfirmed ? storedCredential : nil
		}))
		shareListViewController = viewController
		let window = try showInWindow(viewController)
		defer { window.isHidden = true }

		for (index, button) in ([nil, .cancel, .default] as [UIAlertAction.Style?]).enumerated() {
			viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
			// Without a tap, only the release of the alert ends the question.
			do {
				let alert = try await dismissAlert(of: viewController)
				let message = try XCTUnwrap(alert.message)
				XCTAssert(message.contains("\"Work\"") && message.contains("\"Family\""), message)
				if let button {
					try alert.tapButton(button)
				}
			}
			try await waitUntil { answers.count == index + 1 }
			try await waitUntil { viewController.presentedViewController == nil }
		}
		XCTAssertEqual([false, false, true], answers)
		XCTAssertEqual([false, false, true], showsProgressAfterAnswer)
	}

	// MARK: - Helpers

	private func makeViewModel() -> SMBAuthenticationViewModel {
		return SMBAuthenticationViewModel(verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
	}

	private func makeEditViewModel() -> SMBAuthenticationViewModel {
		return SMBAuthenticationViewModel(credential: storedCredential, verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
	}

	private func makeRepairViewModel() -> SMBAuthenticationViewModel {
		return SMBAuthenticationViewModel(repairingAccountWithUID: "account-1", verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
	}

	private func fill(_ viewModel: SMBAuthenticationViewModel, server: String = "nas.local", username: String = "user") {
		viewModel.server = server
		viewModel.username = username
		viewModel.password = "pass"
	}

	private func logIn(_ viewModel: SMBAuthenticationViewModel) async throws -> SMBShareListViewModel {
		viewModel.logIn()
		return try await waitForShareList(of: viewModel)
	}

	private func choose(_ share: String, in shareList: SMBShareListViewModel) async throws -> SMBCredential {
		let credential = try await choose(share, in: shareList) { _ in
			XCTFail("Asked although no vault changed")
			return false
		}
		return try XCTUnwrap(credential)
	}

	private func choose(_ share: String, in shareList: SMBShareListViewModel, askAboutChangedVaults: ChangedVaultsQuestion) async throws -> SMBCredential? {
		guard case let .login(logIn) = shareList.purpose else {
			throw MockError.notMocked
		}
		return try await logIn(share, askAboutChangedVaults)
	}

	private func waitForShareList(of viewModel: SMBAuthenticationViewModel) async throws -> SMBShareListViewModel {
		try await waitForResult(of: viewModel)
		guard case let .choosingShare(shareList) = viewModel.loginState else {
			XCTFail("Unexpected state: \(viewModel.loginState)")
			throw MockError.notMocked
		}
		return shareList
	}

	private func waitForLogin(of viewModel: SMBAuthenticationViewModel) async throws -> SMBCredential {
		try await waitForResult(of: viewModel)
		guard case let .loggedIn(credential) = viewModel.loginState else {
			XCTFail("Unexpected state: \(viewModel.loginState)")
			throw MockError.notMocked
		}
		return credential
	}

	private func assertError(_ expectedError: Error, in viewModel: SMBAuthenticationViewModel, file: StaticString = #filePath, line: UInt = #line) async throws {
		try await waitForResult(of: viewModel)
		guard case let .error(error) = viewModel.loginState else {
			return XCTFail("Unexpected state: \(viewModel.loginState)", file: file, line: line)
		}
		XCTAssertEqual(expectedError as NSError, error as NSError, file: file, line: line)
	}

	private func waitForResult(of viewModel: SMBAuthenticationViewModel) async throws {
		try await waitUntil {
			if case .authenticating = viewModel.loginState {
				return false
			}
			return true
		}
	}
}
