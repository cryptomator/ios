//
//  SFTPAuthenticationViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class SFTPAuthenticationViewModelTests: XCTestCase {
	private var verifierMock: SFTPCredentialVerifierTypeMock!
	private var credentialManagerMock: ServerCredentialManagerMock<SFTPCredential>!
	private var cloudProviderUpdatingMock: CloudProviderUpdatingMock!
	private var vaultManagerMock: VaultManagerMock!
	private let knownKey = SFTPHostKey(data: Data("known".utf8))
	private let presentedKey = SFTPHostKey(data: Data("key".utf8))

	override func setUp() async throws {
		try await super.setUp()
		verifierMock = SFTPCredentialVerifierTypeMock()
		credentialManagerMock = ServerCredentialManagerMock()
		cloudProviderUpdatingMock = CloudProviderUpdatingMock()
		vaultManagerMock = VaultManagerMock()
	}

	func testLoginIsSentOnlyOnceTheKeyIsTrusted() async throws {
		let viewModel = makeViewModel()
		fill(viewModel, server: "sftp://nas.local:2222")
		viewModel.startFolder = " ~/Vaults/ "
		viewModel.logIn()

		let (question, answer) = try await waitForQuestion(of: viewModel)
		XCTAssertEqual(presentedKey, question.presentedKey)
		XCTAssertNil(question.knownKey)
		XCTAssert(verifierMock.verifyCredentialReceivedInvocations.isEmpty, "Sent the login to an unknown server")

		answer(true)
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(SFTPCredential(host: "nas.local", port: 2222, username: "user", authentication: .password("pass"), basePath: CloudPath("Vaults"), hostKey: presentedKey, identifier: viewModel.credentialIdentifier), credential)
		XCTAssertEqual([credential], verifierMock.verifyCredentialReceivedInvocations)
		XCTAssertEqual([credential], credentialManagerMock.saveCredentialReceivedInvocations)
		XCTAssertEqual([credential.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testDeclinedKeySendsNothing() async throws {
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.logIn()
		let (_, answer) = try await waitForQuestion(of: viewModel)

		answer(false)

		try await waitForState(of: viewModel) { if case .notLoggedIn = $0 { true } else { false } }
		XCTAssert(verifierMock.verifyCredentialReceivedInvocations.isEmpty)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
	}

	func testRejectedPrivateKeyIsNotCalledAWrongPassword() async throws {
		verifierMock.verifyCredentialClosure = { _ in throw CloudProviderError.unauthorized }
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.method = .privateKey
		viewModel.createPrivateKey()
		viewModel.logIn()
		try await waitForQuestion(of: viewModel).answer(true)
		try await assertError(ServerAuthenticationError.privateKeyRejected, in: viewModel)
	}

	func testTrustedKeyIsKeptUntilTheServerChanges() async throws {
		verifierMock.verifyCredentialClosure = { _ in throw CloudProviderError.unauthorized }
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.logIn()
		try await waitForQuestion(of: viewModel).answer(true)
		try await assertError(ServerAuthenticationError.invalidCredentials, in: viewModel)

		viewModel.logIn()
		try await assertError(ServerAuthenticationError.invalidCredentials, in: viewModel)
		XCTAssertEqual(1, verifierMock.fetchHostKeyReceivedInvocations.count)

		viewModel.server = "nas.local:2222"
		viewModel.logIn()
		_ = try await waitForQuestion(of: viewModel).answer(false)
		XCTAssertEqual([22, 2222], verifierMock.fetchHostKeyReceivedInvocations.map(\.port))
	}

	func testStartFolders() {
		for (text, expectedPath) in [("", nil), ("~", nil), ("~/", nil), ("~/a", "a"), ("a/b", "a/b"), ("/srv/a/", "/srv/a"), ("/", "/")] {
			XCTAssertEqual(expectedPath, SFTPLogin(server: "nas.local", username: "user", authentication: .password("pass"), startFolder: text)?.startFolder?.path, text)
		}
	}

	func testLoginIsOnlyPossibleWithTheSecretOfTheChosenMethod() {
		let viewModel = makeViewModel()
		var isDisabled = false
		let subscription = viewModel.saveDisabled.sink { isDisabled = $0 }
		defer { subscription.cancel() }
		XCTAssert(isDisabled)
		fill(viewModel)
		XCTAssertFalse(isDisabled)
		viewModel.method = .privateKey
		XCTAssert(isDisabled)
		viewModel.createPrivateKey()
		XCTAssertFalse(isDisabled)
		viewModel.removePrivateKey()
		XCTAssert(isDisabled)
		XCTAssertNil(viewModel.publicKey)
	}

	// MARK: - Private Key

	func testCreatedKeyShowsItsPublicPartAndAnotherOneHidesIt() async throws {
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.method = .privateKey
		viewModel.createPrivateKey()
		XCTAssert(viewModel.privateKey.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"))
		XCTAssertEqual(true, viewModel.publicKey?.hasPrefix("ssh-ed25519 "))

		viewModel.removePrivateKey()
		viewModel.pastePrivateKey("pasted")
		XCTAssertNil(viewModel.publicKey)
		viewModel.passphrase = "phrase"
		viewModel.logIn()
		try await waitForQuestion(of: viewModel).answer(true)
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(.privateKey("pasted", passphrase: "phrase"), credential.authentication)
	}

	func testChosenFileIsReadUpToItsLimit() async throws {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: url) }
		let viewModel = makeViewModel()
		try Data("file".utf8).write(to: url)
		await viewModel.importPrivateKey(.success(url))
		XCTAssertEqual("file", viewModel.privateKey)

		await viewModel.importPrivateKey(.failure(CocoaError(.userCancelled)))
		guard case .notLoggedIn = viewModel.loginState else {
			return XCTFail("Reported a cancelled choice")
		}
		for content in [Data(repeating: 0x41, count: 64 * 1024 + 1), Data([0xFF, 0xFE]), Data()] {
			try content.write(to: url)
			await viewModel.importPrivateKey(.success(url))
			try await assertError(SFTPError.privateKeyUnreadable, in: viewModel)
			XCTAssertEqual("file", viewModel.privateKey)
			viewModel.loginState = .notLoggedIn
		}
	}

	private struct KeyChoice {
		let name: String
		/// `nil` for the key that it created.
		let expectedKey: String?
		let choose: (SFTPAuthenticationViewModel) async -> Void
	}

	/// Reading a file that isn't downloaded yet can take a while.
	func testOnlyTheLatestChoiceOfAKeyCounts() async throws {
		let otherURL = try makeFile("other file")
		let choices = [
			KeyChoice(name: "created", expectedKey: nil) { $0.createPrivateKey() },
			KeyChoice(name: "created and removed", expectedKey: "") { $0.createPrivateKey(); $0.removePrivateKey() },
			KeyChoice(name: "another file", expectedKey: "other file") { await $0.importPrivateKey(.success(otherURL)) },
			KeyChoice(name: "rejected paste", expectedKey: "") { $0.pastePrivateKey(""); $0.loginState = .notLoggedIn },
			KeyChoice(name: "failed picker", expectedKey: "") { await $0.importPrivateKey(.failure(MockError.notMocked)); $0.loginState = .notLoggedIn },
			KeyChoice(name: "cancelled", expectedKey: "file") { await $0.importPrivateKey(.failure(CocoaError(.userCancelled))) }
		]
		for choice in choices {
			for isReadable in [true, false] where isReadable || choice.name != "cancelled" {
				let url = try makeFile(isReadable ? "file" : "")
				let viewModel = makeViewModel()
				let release = try await holdReading(of: url)
				let hasStarted = XCTestExpectation(description: "The import runs")
				let importTask = Task {
					hasStarted.fulfill()
					await viewModel.importPrivateKey(.success(url))
				}
				await fulfillment(of: [hasStarted], timeout: 120)

				await choice.choose(viewModel)
				let chosenKey = viewModel.privateKey
				release()
				await importTask.value

				XCTAssertEqual(choice.expectedKey ?? chosenKey, viewModel.privateKey, choice.name)
				if case .error = viewModel.loginState {
					XCTFail("Reported the failure of an outdated choice: \(choice.name)")
				}
			}
		}
	}

	private func makeFile(_ content: String) throws -> URL {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try Data(content.utf8).write(to: url)
		addTeardownBlock { try? FileManager.default.removeItem(at: url) }
		return url
	}

	/// Returns once a coordinated write blocks every coordinated read of the file. The returned closure ends it.
	private func holdReading(of url: URL) async throws -> () -> Void {
		let released = DispatchSemaphore(value: 0)
		let isHeld = XCTestExpectation(description: "The file is held")
		DispatchQueue.global().async {
			NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: nil) { _ in
				isHeld.fulfill()
				released.wait()
			}
		}
		await fulfillment(of: [isHeld], timeout: 120)
		return { released.signal() }
	}

	func testSecretsAreRemovedWhileTheFormIsHidden() {
		let viewModel = makeViewModel()
		viewModel.password = "secret"
		viewModel.pastePrivateKey("key")
		viewModel.passphrase = "phrase"
		let viewController = SFTPAuthenticationViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()
		viewController.beginAppearanceTransition(true, animated: false)
		viewController.endAppearanceTransition()

		viewController.beginAppearanceTransition(false, animated: true)
		XCTAssertEqual(["", "key", ""], [viewModel.password, viewModel.privateKey, viewModel.passphrase], "Without its key, the row of the passphrase disappears before it is empty")

		// A cancelled swipe brings the form back.
		viewController.beginAppearanceTransition(true, animated: true)
		viewController.endAppearanceTransition()
		XCTAssertEqual(["secret", "key", "phrase"], [viewModel.password, viewModel.privateKey, viewModel.passphrase])
	}

	func testFormAsksAboutChangedVaults() async throws {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work"]
		let viewModel = makeEditViewModel()

		try await assertAsksAboutChangedVaults(SFTPAuthenticationViewController(viewModel: viewModel),
		                                       logIn: viewModel.logIn,
		                                       isLoggingIn: { if case .authenticating = viewModel.loginState { true } else { false } },
		                                       savedLoginsCount: { credentialManagerMock.saveCredentialReceivedInvocations.count })
	}

	// MARK: - Editing

	func testEditingUsesTheStoredKeyAndChecksTheVaults() async throws {
		let viewModel = makeEditViewModel()
		XCTAssertEqual("nas.local", viewModel.server)
		XCTAssertEqual("/srv", viewModel.startFolder)
		viewModel.password = "new"

		viewModel.logIn()

		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(SFTPCredential(host: "nas.local", username: "user", authentication: .password("new"), basePath: CloudPath("/srv"), hostKey: knownKey, identifier: "account-1"), credential)
		XCTAssert(verifierMock.fetchHostKeyReceivedInvocations.isEmpty)
		XCTAssertEqual(["account-1"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
	}

	func testEditingAsksForAChangedKey() async throws {
		refuseKnownKey()
		for isTrusted in [false, true] {
			let viewModel = makeEditViewModel()
			viewModel.logIn()
			let (question, answer) = try await waitForQuestion(of: viewModel)
			XCTAssertEqual(knownKey, question.knownKey)
			XCTAssertEqual(presentedKey, question.presentedKey)
			XCTAssertEqual([knownKey], verifierMock.verifyCredentialReceivedInvocations.map(\.hostKey), "Sent the login to a server with another key")
			answer(isTrusted)
			if isTrusted {
				let credential = try await waitForLogin(of: viewModel)
				XCTAssertEqual(presentedKey, credential.hostKey)
				XCTAssertEqual([credential], credentialManagerMock.saveCredentialReceivedInvocations)
			} else {
				try await waitForState(of: viewModel) { if case .notLoggedIn = $0 { true } else { false } }
				XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
				XCTAssertEqual([knownKey], verifierMock.verifyCredentialReceivedInvocations.map(\.hostKey))
			}
			verifierMock.verifyCredentialReceivedInvocations = []
		}
	}

	func testKeyOfAnAccountIsKnownWhateverTheFormShowedBefore() async throws {
		let storedCredential = SFTPCredential(host: "NAS.local", username: "other", authentication: .password("pass"), hostKey: knownKey, identifier: "account-1")
		credentialManagerMock.getAllCredentialsReturnValue = [storedCredential]
		refuseKnownKey()
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.logIn()
		var (question, answer) = try await waitForQuestion(of: viewModel)
		XCTAssertEqual(knownKey, question.knownKey, "Showed a changed key as a new server")
		answer(false)
		try await waitForState(of: viewModel) { if case .notLoggedIn = $0 { true } else { false } }

		// Another address in between doesn't make the server a new one.
		let editViewModel = makeEditViewModel()
		editViewModel.server = "other.local"
		editViewModel.logIn()
		(question, answer) = try await waitForQuestion(of: editViewModel)
		XCTAssertNil(question.knownKey)
		answer(true)
		_ = try await waitForLogin(of: editViewModel)
		editViewModel.server = "nas.local"
		editViewModel.logIn()
		(question, answer) = try await waitForQuestion(of: editViewModel)
		XCTAssertEqual(knownKey, question.knownKey)
		answer(false)

		// The same key needs no question.
		verifierMock.fetchHostKeyReturnValue = knownKey
		verifierMock.verifyCredentialClosure = nil
		let sameKeyViewModel = makeViewModel()
		fill(sameKeyViewModel)
		sameKeyViewModel.logIn()
		let credential = try await waitForLogin(of: sameKeyViewModel)
		XCTAssertEqual(knownKey, credential.hostKey)
	}

	private func refuseKnownKey() {
		verifierMock.verifyCredentialClosure = { [knownKey] in
			if $0.hostKey == knownKey {
				throw SFTPError.hostKeyMismatch
			}
		}
	}

	private func makeStoredCredential(hostKey: SFTPHostKey) -> SFTPCredential {
		return SFTPCredential(host: "nas.local", username: "other", authentication: .password("pass"), hostKey: hostKey, identifier: UUID().uuidString)
	}

	/// Without a known key, a server presents the type that both sides like best.
	func testServerThatAlsoGotAKeyOfAnotherTypeNeedsNoQuestion() async throws {
		credentialManagerMock.getAllCredentialsReturnValue = [makeStoredCredential(hostKey: knownKey)]
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.logIn()
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(knownKey, credential.hostKey)
		XCTAssertEqual([knownKey], verifierMock.verifyCredentialReceivedInvocations.map(\.hostKey))
	}

	/// The new key can have been trusted for only one of the accounts so far.
	func testKeyOfAnyAccountOnTheServerIsKnown() async throws {
		credentialManagerMock.getAllCredentialsReturnValue = [makeStoredCredential(hostKey: knownKey), makeStoredCredential(hostKey: presentedKey)]
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.logIn()
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(presentedKey, credential.hostKey)
	}

	func testUnreadableAccountsStopTheLogin() async throws {
		credentialManagerMock.getAllCredentialsThrowableError = MockError.notMocked
		let viewModel = makeViewModel()
		fill(viewModel)
		viewModel.logIn()
		try await assertError(MockError.notMocked, in: viewModel)
		XCTAssert(verifierMock.verifyCredentialReceivedInvocations.isEmpty)
	}

	func testRepairStartsEmptyAndKeepsTheAccount() async throws {
		let viewModel = SFTPAuthenticationViewModel(repairingAccountWithUID: "account-1", verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		XCTAssert(viewModel.server.isEmpty)
		fill(viewModel)
		viewModel.logIn()
		let (question, answer) = try await waitForQuestion(of: viewModel)
		XCTAssertNil(question.knownKey)
		XCTAssert(verifierMock.verifyCredentialReceivedInvocations.isEmpty)
		answer(true)
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual("account-1", credential.identifier)
		XCTAssertEqual(["account-1"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
	}

	func testLoginOfAnExistingAccountUpdatesIt() async throws {
		credentialManagerMock.saveCredentialClosure = { credential in
			if credential.identifier != "account-1" {
				throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: "account-1")
			}
		}
		let viewModel = makeViewModel()
		fill(viewModel, server: "nas.local:2222")
		viewModel.startFolder = "/srv"
		viewModel.logIn()
		try await waitForQuestion(of: viewModel).answer(true)
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(SFTPCredential(host: "nas.local", port: 2222, username: "user", authentication: .password("pass"), basePath: CloudPath("/srv"), hostKey: presentedKey, identifier: "account-1"), credential)
		XCTAssertEqual(credential, credentialManagerMock.saveCredentialReceivedInvocations.last)
		XCTAssertEqual(["account-1"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
		XCTAssertEqual(["account-1"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
	}

	func testLoginWithChangedVaultsIsSavedOnlyIfTheUserAgrees() async throws {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work", "Family"]
		let viewModel = makeEditViewModel()
		viewModel.password = "new"
		var questions = [[String]]()
		viewModel.askAboutChangedVaults = {
			questions.append($0)
			return false
		}
		viewModel.logIn()
		try await waitForState(of: viewModel) { if case .notLoggedIn = $0 { true } else { false } }
		XCTAssertEqual([["Work", "Family"]], questions)
		XCTAssertEqual("new", viewModel.password)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)

		viewModel.askAboutChangedVaults = { _ in true }
		viewModel.logIn()
		let credential = try await waitForLogin(of: viewModel)
		XCTAssertEqual(.password("new"), credential.authentication)
		XCTAssertEqual([credential], credentialManagerMock.saveCredentialReceivedInvocations)
		XCTAssertEqual(["account-1"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	// MARK: - Server Key Check

	func testServerKeyCheck() async throws {
		let credential = SFTPCredential(host: "nas.local", port: 2222, username: "user", authentication: .password("pass"), basePath: CloudPath("/srv"), hostKey: knownKey, identifier: "account-1")
		var questions = [ServerKeyQuestion]()
		func run(isTrusted: Bool) async throws -> ServerKeyCheck.Outcome {
			return try await ServerKeyCheck(verifier: verifierMock, ask: {
				questions.append($0)
				return isTrusted
			}).run(for: credential)
		}

		verifierMock.fetchHostKeyReturnValue = knownKey
		var outcome = try await run(isTrusted: true)
		XCTAssertEqual(.keyIsUnchanged, outcome)
		XCTAssert(questions.isEmpty)

		// The server only got another key besides, whether or not it accepts the login.
		verifierMock.fetchHostKeyReturnValue = presentedKey
		for error in [nil, CloudProviderError.unauthorized, SFTPError.basePathNotFound] as [Error?] {
			verifierMock.verifyCredentialClosure = { _ in try error.map { throw $0 } }
			outcome = try await run(isTrusted: true)
			XCTAssertEqual(.keyIsUnchanged, outcome)
			XCTAssert(questions.isEmpty)
		}

		refuseKnownKey()
		outcome = try await run(isTrusted: false)
		XCTAssertEqual(.declined, outcome)
		outcome = try await run(isTrusted: true)
		XCTAssertEqual(.trusted(SFTPCredential(host: "nas.local", port: 2222, username: "user", authentication: .password("pass"), basePath: CloudPath("/srv"), hostKey: presentedKey, identifier: "account-1")), outcome)
		XCTAssertEqual([knownKey, knownKey], questions.map(\.knownKey))
		XCTAssert(verifierMock.verifyCredentialReceivedInvocations.allSatisfy { $0.hostKey == knownKey }, "Sent the login to a server whose key isn't trusted yet")
	}

	func testQuestionShowsTheFingerprints() {
		let newServer = UIAlertController(ServerKeyQuestion(presentedKey: presentedKey)) { _ in }
		XCTAssertEqual(true, newServer.message?.replacingOccurrences(of: "\u{200B}", with: "").contains(presentedKey.fingerprint))
		let changedKey = UIAlertController(ServerKeyQuestion(presentedKey: presentedKey, knownKey: knownKey)) { _ in }
		let message = changedKey.message?.replacingOccurrences(of: "\u{200B}", with: "")
		XCTAssertEqual(true, message?.contains(presentedKey.fingerprint))
		XCTAssertEqual(true, message?.contains(knownKey.fingerprint))
		XCTAssertEqual(.destructive, changedKey.actions.last?.style)
	}

	// MARK: - Helpers

	private func makeViewModel() -> SFTPAuthenticationViewModel {
		return SFTPAuthenticationViewModel(verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
	}

	private func makeEditViewModel() -> SFTPAuthenticationViewModel {
		let credential = SFTPCredential(host: "nas.local", username: "user", authentication: .password("old"), basePath: CloudPath("/srv"), hostKey: knownKey, identifier: "account-1")
		return SFTPAuthenticationViewModel(credential: credential, verifier: verifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
	}

	private func fill(_ viewModel: SFTPAuthenticationViewModel, server: String = "nas.local") {
		viewModel.server = server
		viewModel.username = "user"
		viewModel.password = "pass"
	}

	private func waitForState(of viewModel: SFTPAuthenticationViewModel, line: UInt = #line, _ condition: (SFTPLoginState) -> Bool) async throws {
		try await waitUntil(description: "Unexpected state: \(viewModel.loginState)", pollInterval: .milliseconds(2), { condition(viewModel.loginState) }, line: line)
	}

	private func waitForQuestion(of viewModel: SFTPAuthenticationViewModel, line: UInt = #line) async throws -> (question: ServerKeyQuestion, answer: (Bool) -> Void) {
		try await waitForState(of: viewModel, line: line) { if case .askingForTrust = $0 { true } else { false } }
		guard case let .askingForTrust(question, answer) = viewModel.loginState else {
			throw MockError.notMocked
		}
		return (question, answer)
	}

	private func waitForLogin(of viewModel: SFTPAuthenticationViewModel, line: UInt = #line) async throws -> SFTPCredential {
		try await waitForState(of: viewModel, line: line) { if case .loggedIn = $0 { true } else { false } }
		guard case let .loggedIn(credential) = viewModel.loginState else {
			throw MockError.notMocked
		}
		return credential
	}

	private func assertError(_ expectedError: Error, in viewModel: SFTPAuthenticationViewModel, line: UInt = #line) async throws {
		try await waitForState(of: viewModel, line: line) { if case .error = $0 { true } else { false } }
		if case let .error(error) = viewModel.loginState {
			XCTAssertEqual(expectedError as NSError, error as NSError, line: line)
		}
	}
}
