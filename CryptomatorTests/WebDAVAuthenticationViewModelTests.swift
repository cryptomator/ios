//
//  WebDAVAuthenticationViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 28.08.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import os
import XCTest
@testable import Cryptomator
@testable import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore

@MainActor
class WebDAVAuthenticationViewModelTests: XCTestCase {
	var viewModel: WebDAVAuthenticationViewModel!
	var credentialManagerMock: WebDAVCredentialManagerMock!
	var validationHelperMock: TLSCertificateValidationHelpingMock!
	var cloudProviderUpdatingMock: CloudProviderUpdatingMock!
	let untrustedCertificate = TLSCertificate(data: WebDAVCredential.mockCertificate, isTrusted: false, fingerprint: UUID().uuidString)
	let trustedCertificate = TLSCertificate(data: Data(), isTrusted: true, fingerprint: UUID().uuidString)
	var verifiedCredentials: OSAllocatedUnfairLock<[WebDAVCredential]>!
	var verifyCredentialCallsCount: Int {
		verifiedCredentials.withLock { $0.count }
	}

	override func setUp() async throws {
		try await super.setUp()
		verifiedCredentials = OSAllocatedUnfairLock(initialState: [])
		credentialManagerMock = WebDAVCredentialManagerMock()
		validationHelperMock = TLSCertificateValidationHelpingMock()
		cloudProviderUpdatingMock = CloudProviderUpdatingMock()
		viewModel = WebDAVAuthenticationViewModel(credential: .mock, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock)
	}

	// MARK: - Initial state

	func testInitialState() {
		let viewModel = WebDAVAuthenticationViewModel(credentialManager: credentialManagerMock, validationHelper: validationHelperMock)
		let stateRecorder = viewModel.$state.recordNext(1)
		let saveButtonIsEnabledRecorder = viewModel.saveButtonIsEnabled.recordNext(1)
		wait(for: stateRecorder)
		wait(for: saveButtonIsEnabledRecorder)
		XCTAssertEqual([.initial], stateRecorder.getElements())
		XCTAssertEqual([false], saveButtonIsEnabledRecorder.getElements())
		XCTAssert(viewModel.username.isEmpty)
		XCTAssert(viewModel.password.isEmpty)
		XCTAssertEqual("https://", viewModel.url)
		XCTAssertFalse(viewModel.showAllowInsecureConnectionAlert)
		XCTAssertFalse(viewModel.showUntrustedCertificateError)
	}

	func testInitialStateWithCredential() {
		let stateRecorder = viewModel.$state.recordNext(1)
		let saveButtonIsEnabledRecorder = viewModel.saveButtonIsEnabled.recordNext(1)
		wait(for: stateRecorder)
		wait(for: saveButtonIsEnabledRecorder)
		XCTAssertEqual([.initial], stateRecorder.getElements())
		XCTAssertEqual([true], saveButtonIsEnabledRecorder.getElements())
		XCTAssertEqual("user", viewModel.username)
		XCTAssertEqual("pass", viewModel.password)
		XCTAssertEqual("https://example.com", viewModel.url)
		XCTAssertFalse(viewModel.showAllowInsecureConnectionAlert)
		XCTAssertFalse(viewModel.showUntrustedCertificateError)
	}

	// MARK: - Save account

	func testSaveAccount() throws {
		let viewModel = WebDAVAuthenticationViewModel(credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		let stateRecorder = viewModel.$state.recordNext(3)
		let saveButtonIsEnabledRecorder = viewModel.saveButtonIsEnabled.recordNext(4)
		viewModel.username = "user"
		viewModel.password = "pass"
		viewModel.url = "https://example.com"
		viewModel.saveAccount()

		wait(for: stateRecorder)
		wait(for: saveButtonIsEnabledRecorder)
		XCTAssertEqual([.initial, .authenticating, .authenticated(.mock)], stateRecorder.getElements())
		XCTAssertEqual([false, false, true, true], saveButtonIsEnabledRecorder.getElements())

		XCTAssertEqual(1, verifyCredentialCallsCount)
		let verifiedCredential = try XCTUnwrap(verifiedCredentials.withLock { $0.first })
		XCTAssert(verifiedCredential.isEqual(.mock))
		XCTAssertEqual(1, validationHelperMock.validateUrlCallsCount)
		XCTAssertEqual(1, credentialManagerMock.saveCredentialToKeychainCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialToKeychainReceivedCredential)
		XCTAssert(savedCredential.isEqual(.mock))
		XCTAssertEqual([savedCredential.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testUpdateAccount() throws {
		let expectedUpdatedCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "updatedPassword", allowedCertificate: nil)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.username = "user"
		viewModel.password = "updatedPassword"
		viewModel.url = "https://example.com"
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .authenticating, .authenticated(expectedUpdatedCredential)], stateRecorder.getElements())

		XCTAssertEqual(1, verifyCredentialCallsCount)
		XCTAssertEqual(1, validationHelperMock.validateUrlCallsCount)
		XCTAssertEqual(1, credentialManagerMock.saveCredentialToKeychainCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialToKeychainReceivedCredential)
		XCTAssert(savedCredential.isEqual(expectedUpdatedCredential))
		// Additional check identifier for equality
		XCTAssertEqual(WebDAVCredential.mock.identifier, savedCredential.identifier)
		XCTAssertEqual([savedCredential.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testUpdateAccountMatchingAnotherCredentialRecoversTheSavedAccount() {
		let otherIdentifier = UUID().uuidString
		credentialManagerMock.saveCredentialToKeychainClosure = { credential in
			if credential.identifier != otherIdentifier {
				throw WebDAVAuthenticatorKeychainError.credentialDuplicate(existingIdentifier: otherIdentifier)
			}
		}
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.username = "user"
		viewModel.password = "updatedPassword"
		viewModel.url = "https://example.com"
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([otherIdentifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	// MARK: - Untrusted Certificate

	func testSaveAccountWithUntrustedCertificate() throws {
		validationHelperMock.validateUrlReturnValue = untrustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.username = "user"
		viewModel.password = "pass"
		viewModel.url = "https://example.com"
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual(try [.initial, .authenticating, .untrustedCertificate(certificate: untrustedCertificate, url: XCTUnwrap(URL(string: "https://example.com")))], stateRecorder.getElements())

		XCTAssertEqual(0, verifyCredentialCallsCount)
		XCTAssertEqual(1, validationHelperMock.validateUrlCallsCount)
		XCTAssertFalse(credentialManagerMock.saveCredentialToKeychainCalled)
		XCTAssert(viewModel.showUntrustedCertificateError)
	}

	func testDismissUntrustedCertificateAlert() throws {
		// simulate untrusted certificate flow
		try testSaveAccountWithUntrustedCertificate()

		// simulate dismiss alert
		let stateRecorder = viewModel.$state.recordNext(2)
		viewModel.showUntrustedCertificateError = false
		wait(for: stateRecorder)
		XCTAssertEqual(try [.untrustedCertificate(certificate: untrustedCertificate, url: XCTUnwrap(URL(string: "https://example.com"))), .initial], stateRecorder.getElements())
	}

	func testSaveAccountWithAllowedUntrustedCertificate() throws {
		// simulate untrusted certificate flow
		try testSaveAccountWithUntrustedCertificate()

		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithCertificate()
		wait(for: stateRecorder)
		let expectedStates: [WebDAVAuthenticationViewModel.State] = try [.untrustedCertificate(certificate: untrustedCertificate, url: XCTUnwrap(URL(string: "https://example.com"))),
		                                                                 .authenticating,
		                                                                 .authenticated(.mockWithAllowedCertificate)]
		XCTAssertEqual(expectedStates, stateRecorder.getElements())
	}

	// MARK: - Insecure Connection

	func testSaveAccountWithInsecureConnection() {
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		let stateRecorder = viewModel.$state.recordNext(2)
		viewModel.username = "user"
		viewModel.password = "pass"
		viewModel.url = "http://example.com"
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .insecureConnectionNotAllowed], stateRecorder.getElements())

		XCTAssertEqual(0, verifyCredentialCallsCount)
		XCTAssertFalse(validationHelperMock.validateUrlCalled)
		XCTAssertFalse(credentialManagerMock.saveCredentialToKeychainCalled)
		XCTAssert(viewModel.showAllowInsecureConnectionAlert)
	}

	func testDismissInsecureConnectionAlert() {
		// simulate insecure connection flow
		testSaveAccountWithInsecureConnection()

		// simulate dismiss alert
		let stateRecorder = viewModel.$state.recordNext(2)
		viewModel.showAllowInsecureConnectionAlert = false
		wait(for: stateRecorder)
		XCTAssertEqual([.insecureConnectionNotAllowed, .initial], stateRecorder.getElements())
	}

	func testSaveAccountWithAllowedInsecureConnection() throws {
		// simulate insecure connection flow
		testSaveAccountWithInsecureConnection()

		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithInsecureConnection()
		wait(for: stateRecorder)
		let expectedStates: [WebDAVAuthenticationViewModel.State] = [.insecureConnectionNotAllowed,
		                                                             .authenticating,
		                                                             .authenticated(.mockWithInsecureConnection)]
		XCTAssertEqual(expectedStates, stateRecorder.getElements())

		XCTAssertEqual(1, verifyCredentialCallsCount)
		XCTAssertFalse(validationHelperMock.validateUrlCalled)
		XCTAssertEqual(1, credentialManagerMock.saveCredentialToKeychainCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialToKeychainReceivedCredential)
		XCTAssert(savedCredential.isEqual(.mockWithInsecureConnection))
	}

	func testSaveAccountWithTransformedURL() throws {
		// simulate insecure connection flow
		testSaveAccountWithInsecureConnection()

		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithTransformedURL()
		wait(for: stateRecorder)
		let expectedStates: [WebDAVAuthenticationViewModel.State] = [.insecureConnectionNotAllowed,
		                                                             .authenticating,
		                                                             .authenticated(.mock)]
		XCTAssertEqual(expectedStates, stateRecorder.getElements())

		XCTAssertEqual(1, verifyCredentialCallsCount)
		XCTAssertEqual(1, validationHelperMock.validateUrlCallsCount)
		XCTAssertEqual(1, credentialManagerMock.saveCredentialToKeychainCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialToKeychainReceivedCredential)
		XCTAssert(savedCredential.isEqual(.mock))
	}

	private func makeCountingVerifyCredential() -> @Sendable (WebDAVCredential) async throws -> Void {
		let verifiedCredentials = verifiedCredentials!
		return { credential in
			verifiedCredentials.withLock { $0.append(credential) }
		}
	}
}

private extension WebDAVCredential {
	static let mockCertificate = Data("Certificate".utf8)
	static let mock = WebDAVCredential(baseURL: URL(string: "https://example.com")!, username: "user", password: "pass", allowedCertificate: nil)
	static let mockWithAllowedCertificate = WebDAVCredential(baseURL: URL(string: "https://example.com")!, username: "user", password: "pass", allowedCertificate: mockCertificate)
	static let mockWithInsecureConnection = WebDAVCredential(baseURL: URL(string: "http://example.com")!, username: "user", password: "pass", allowedCertificate: nil)
}

extension WebDAVAuthenticationViewModel.State: @MainActor Equatable {
	public static func == (lhs: WebDAVAuthenticationViewModel.State, rhs: WebDAVAuthenticationViewModel.State) -> Bool {
		switch (lhs, rhs) {
		case (.initial, .initial):
			return true
		case (.authenticating, .authenticating):
			return true
		case let (.untrustedCertificate(lhsCertificate, lhsURL), .untrustedCertificate(certificate: rhsCertificate, url: rhsURL)):
			return lhsCertificate == rhsCertificate && lhsURL == rhsURL
		case (.insecureConnectionNotAllowed, .insecureConnectionNotAllowed):
			return true
		case let (.error(lhsError), .error(rhsError)):
			return lhsError as NSError == rhsError as NSError
		case let (.authenticated(lhsCredential), .authenticated(rhsCredential)):
			return lhsCredential.isEqual(rhsCredential)
		default:
			return false
		}
	}
}

extension TLSCertificate: Equatable {
	public static func == (lhs: TLSCertificate, rhs: TLSCertificate) -> Bool {
		return lhs.isTrusted == rhs.isTrusted && lhs.data == rhs.data && lhs.fingerprint == rhs.fingerprint
	}
}

private extension WebDAVCredential {
	func isEqual(_ object: WebDAVCredential) -> Bool {
		return baseURL == object.baseURL && username == object.username && password == object.password && allowedCertificate == object.allowedCertificate
	}
}
