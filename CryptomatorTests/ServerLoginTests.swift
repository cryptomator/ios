//
//  ServerLoginTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

/// What the screens of SMB and SFTP accounts do besides their forms.
@MainActor
class ServerLoginTests: XCTestCase {
	private let knownKey = SFTPHostKey(data: Data("known".utf8))
	private let presentedKey = SFTPHostKey(data: Data("key".utf8))
	private var verifierMock: SFTPCredentialVerifierTypeMock!
	private var credentialManagerMock: ServerCredentialManagerMock<SFTPCredential>!
	private var cloudProviderUpdatingMock: CloudProviderUpdatingMock!
	private var coordinator: CheckingCoordinator!
	private var window: UIWindow!

	private var credential: SFTPCredential {
		SFTPCredential(host: "nas.local", username: "user", authentication: .password("pass"), hostKey: knownKey, identifier: "account-1")
	}

	override func setUp() async throws {
		try await super.setUp()
		verifierMock = SFTPCredentialVerifierTypeMock()
		credentialManagerMock = ServerCredentialManagerMock()
		credentialManagerMock.getCredentialWithReturnValue = credential
		cloudProviderUpdatingMock = CloudProviderUpdatingMock()
		coordinator = CheckingCoordinator()
		window = try showInWindow(coordinator.navigationController)
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		coordinator = nil
		try await super.tearDown()
	}

	// MARK: - Server Key Check

	private func presentAnotherKey() {
		verifierMock.fetchHostKeyReturnValue = presentedKey
		verifierMock.verifyCredentialClosure = { _ in throw SFTPError.hostKeyMismatch }
	}

	private func checkServerKey() {
		coordinator.checkServerKey(ofAccountWithUID: "account-1", verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock)
	}

	func testTrustedKeyIsSavedBeforeTheVaultsAreLocked() async throws {
		presentAnotherKey()
		cloudProviderUpdatingMock.providerShouldUpdateWithClosure = { [credentialManagerMock] _ in
			XCTAssertEqual(true, credentialManagerMock?.saveCredentialCalled)
		}
		checkServerKey()
		let alert = try await dismissAlert(of: coordinator.navigationController)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)

		try XCTUnwrap(alert.actions.last).trigger()

		try await waitUntil { cloudProviderUpdatingMock.providerShouldUpdateWithCalled }
		XCTAssertEqual([credential.withHostKey(presentedKey)], credentialManagerMock.saveCredentialReceivedInvocations)
		XCTAssertEqual(["account-1"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
		XCTAssertEqual([credential], verifierMock.verifyCredentialReceivedInvocations)
	}

	func testDeclinedKeyChangesNothing() async throws {
		presentAnotherKey()
		checkServerKey()
		let alert = try await dismissAlert(of: coordinator.navigationController)

		try XCTUnwrap(alert.actions.first).trigger()
		// The answer continues the check on the main actor.
		for _ in 0 ..< 10 {
			await Task.yield()
		}

		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	/// A vault that was busy when the user trusted the key keeps its provider with the old one.
	func testUnchangedKeyAlsoLocksTheVaults() async throws {
		verifierMock.fetchHostKeyReturnValue = knownKey
		checkServerKey()
		try await waitUntil { cloudProviderUpdatingMock.providerShouldUpdateWithCalled }
		XCTAssertEqual(["account-1"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		try await waitUntil { coordinator.navigationController.presentedViewController == nil }
	}

	func testFailedCheckNamesItsReason() async throws {
		for (credential, error, expectedError) in [(credential as SFTPCredential?, CloudProviderError.noInternetConnection as Error, ServerAuthenticationError.serverUnreachable as Error), (nil, MockError.notMocked, CloudProviderAccountError.credentialMissing)] {
			credentialManagerMock.getCredentialWithReturnValue = credential
			verifierMock.fetchHostKeyThrowableError = error
			checkServerKey()
			let alert = try await dismissAlert(of: coordinator.navigationController)
			XCTAssertEqual(expectedError.localizedDescription, alert.message)
		}
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	// MARK: - Login Sheet

	func testSwipingAwayTheSheetReleasesItsCoordinator() throws {
		let parentCoordinator = SettingsCoordinator(navigationController: UINavigationController())
		let sftpLogin = ServerLoginCoordinator<SFTPCredential>(navigationController: UINavigationController()) { [credential] in $0.makeEditForm(for: credential, ofAccountWithUID: "account-1") }
		let smbLogin = ServerLoginCoordinator<SMBCredential>(navigationController: UINavigationController()) { $0.makeEditForm(for: nil, ofAccountWithUID: "account-1") }
		sftpLogin.parentCoordinator = parentCoordinator
		smbLogin.parentCoordinator = parentCoordinator
		for child in [sftpLogin, smbLogin] as [any Coordinator] {
			parentCoordinator.childCoordinators = [child]
			child.start()
			XCTAssertNotNil(child.navigationController.topViewController)

			try swipeAway(child.navigationController)

			XCTAssert(parentCoordinator.childCoordinators.isEmpty)
		}
		XCTAssertEqual("nas.local", (sftpLogin.navigationController.topViewController as? SFTPAuthenticationViewController)?.viewModel.server)
	}

	func testEditFormKeepsTheAccountOfAMissingLogin() throws {
		let smbCredential = SMBCredential(host: "nas.local", share: "Files", username: "user", password: "pass", identifier: "account-1")
		for isMissing in [false, true] {
			let sftpForm = ServerLoginCoordinator<SFTPCredential>(navigationController: UINavigationController()) { _ in UIViewController() }.makeEditForm(for: isMissing ? nil : credential, ofAccountWithUID: "account-1")
			let sftpViewModel = try XCTUnwrap(sftpForm as? SFTPAuthenticationViewController).viewModel
			let smbForm = ServerLoginCoordinator<SMBCredential>(navigationController: UINavigationController()) { _ in UIViewController() }.makeEditForm(for: isMissing ? nil : smbCredential, ofAccountWithUID: "account-1")
			let smbViewModel = try XCTUnwrap(smbForm as? SMBAuthenticationViewController).viewModel
			XCTAssertEqual(["account-1", "account-1"], [sftpViewModel.credentialIdentifier, smbViewModel.credentialIdentifier])
			XCTAssertEqual(isMissing ? ["", ""] : ["nas.local", "nas.local"], [sftpViewModel.server, smbViewModel.server])
		}
	}

	func testLoginSheetClosesAndReleasesItsCoordinator() async throws {
		for isCancelled in [true, false] {
			weak var releasedCoordinator: ServerLoginCoordinator<SFTPCredential>?
			let login = Task {
				try await ServerLoginCoordinator<SFTPCredential>.logIn(from: coordinator.navigationController) {
					releasedCoordinator = $0
					return $0.makeForm(with: SFTPAuthenticationViewModel())
				}
			}
			try await waitForPresentedViewController(of: coordinator.navigationController)
			XCTAssertNotNil(releasedCoordinator)
			if isCancelled {
				let form = try XCTUnwrap((coordinator.navigationController.presentedViewController as? UINavigationController)?.topViewController)
				let cancelButton = try XCTUnwrap(form.navigationItem.leftBarButtonItem)
				try UIApplication.shared.sendAction(XCTUnwrap(cancelButton.action), to: cancelButton.target, from: cancelButton, for: nil)
				await XCTAssertThrowsAsyncError(try await login.value) { XCTAssertEqual(.userCancelled, ($0 as? CocoaError)?.code) }
			} else {
				releasedCoordinator?.authenticated(with: credential)
				let loggedInCredential = try await login.value
				XCTAssertEqual(credential, loggedInCredential)
			}
			try await waitUntil(description: "the sheet is closed") { coordinator.navigationController.presentedViewController == nil }
			try await waitUntil(description: "the coordinator is released") { releasedCoordinator == nil }
		}
	}

	func testFinishedLoginIsForgottenByItsParent() async throws {
		let parentCoordinator = SettingsCoordinator(navigationController: UINavigationController())
		let child = ServerLoginCoordinator<SFTPCredential>(navigationController: UINavigationController()) { $0.makeForm(with: SFTPAuthenticationViewModel()) }
		child.parentCoordinator = parentCoordinator
		parentCoordinator.childCoordinators = [child]
		child.start()

		child.authenticated(with: credential)

		XCTAssert(parentCoordinator.childCoordinators.isEmpty)
		let loggedInCredential = try await child.pendingLogin.value
		XCTAssertEqual(credential, loggedInCredential)
	}
}

private class CheckingCoordinator: Coordinator, DefaultServerKeyCheckBehavior {
	var childCoordinators = [Coordinator]()
	var navigationController = UINavigationController(rootViewController: UIViewController())

	func start() {}
}
