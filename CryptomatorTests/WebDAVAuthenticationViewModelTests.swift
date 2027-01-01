//
//  WebDAVAuthenticationViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 28.08.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import os
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore

@MainActor
class WebDAVAuthenticationViewModelTests: XCTestCase {
	var viewModel: WebDAVAuthenticationViewModel!
	var credentialManagerMock: ServerCredentialManagerMock<WebDAVCredential>!
	var validationHelperMock: TLSCertificateValidationHelpingMock!
	var cloudProviderUpdatingMock: CloudProviderUpdatingMock!
	var vaultManagerMock: VaultManagerMock!
	let untrustedCertificate = TLSCertificate(data: WebDAVCredential.mockCertificate, isTrusted: false, fingerprint: UUID().uuidString)
	let trustedCertificate = TLSCertificate(data: Data(), isTrusted: true, fingerprint: UUID().uuidString)
	var verifiedCredentials: OSAllocatedUnfairLock<[WebDAVCredential]>!
	var verifyCredentialCallsCount: Int {
		verifiedCredentials.withLock { $0.count }
	}

	override func setUp() async throws {
		try await super.setUp()
		verifiedCredentials = OSAllocatedUnfairLock(initialState: [])
		credentialManagerMock = ServerCredentialManagerMock<WebDAVCredential>()
		validationHelperMock = TLSCertificateValidationHelpingMock()
		cloudProviderUpdatingMock = CloudProviderUpdatingMock()
		vaultManagerMock = VaultManagerMock()
		viewModel = WebDAVAuthenticationViewModel(credential: .mock, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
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
		let viewModel = WebDAVAuthenticationViewModel(credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		let expectedCredential = WebDAVCredential.mock.withIdentifier(viewModel.identifier)
		let stateRecorder = viewModel.$state.recordNext(3)
		let saveButtonIsEnabledRecorder = viewModel.saveButtonIsEnabled.recordNext(4)
		viewModel.username = "user"
		viewModel.password = "pass"
		viewModel.url = "https://example.com"
		viewModel.saveAccount()

		wait(for: stateRecorder)
		wait(for: saveButtonIsEnabledRecorder)
		XCTAssertEqual([.initial, .authenticating, .authenticated(expectedCredential)], stateRecorder.getElements())
		XCTAssertEqual([false, false, true, true], saveButtonIsEnabledRecorder.getElements())

		XCTAssertEqual(1, verifyCredentialCallsCount)
		let verifiedCredential = try XCTUnwrap(verifiedCredentials.withLock { $0.first })
		XCTAssertEqual(expectedCredential, verifiedCredential)
		XCTAssertEqual(1, validationHelperMock.validateUrlCallsCount)
		XCTAssertEqual(1, credentialManagerMock.saveCredentialCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialReceivedCredential)
		XCTAssertEqual(expectedCredential, savedCredential)
		XCTAssertEqual([savedCredential.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testUpdateAccount() throws {
		let expectedUpdatedCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "updatedPassword", allowedCertificate: nil, identifier: WebDAVCredential.mock.identifier)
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
		XCTAssertEqual(1, credentialManagerMock.saveCredentialCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialReceivedCredential)
		XCTAssertEqual(expectedUpdatedCredential, savedCredential)
		XCTAssertEqual([savedCredential.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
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
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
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
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssert(viewModel.showAllowInsecureConnectionAlert)
	}

	func testUppercaseHTTPSchemeAsksForInsecureConnection() {
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		viewModel.username = "user"
		viewModel.password = "pass"
		viewModel.url = "HTTP://example.com"
		let stateRecorder = viewModel.$state.recordNext(2)
		viewModel.saveAccount()
		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .insecureConnectionNotAllowed], stateRecorder.getElements())

		let allowedStateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithInsecureConnection()
		wait(for: allowedStateRecorder)
		XCTAssertEqual(1, verifyCredentialCallsCount)
		XCTAssertFalse(validationHelperMock.validateUrlCalled)
		XCTAssertEqual("http://example.com", credentialManagerMock.saveCredentialReceivedCredential?.baseURL.absoluteString)
	}

	func testAddingAccountDropsURLQueryAndFragment() {
		for suffix in ["?x=/", "#/", "?x=1#/"] {
			assertAddingAccountDrops(suffix)
		}
	}

	private func assertAddingAccountDrops(_ urlSuffix: String) {
		let viewModel = makePresetViewModel(type: .custom)
		viewModel.username = "user"
		viewModel.password = "pass"
		viewModel.url = "https://example.com/dav/user" + urlSuffix
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: stateRecorder)

		XCTAssertEqual("https://example.com/dav/user", verifiedCredentials.withLock { $0.last?.baseURL.absoluteString }, urlSuffix)
		XCTAssertEqual("https://example.com/dav/user", credentialManagerMock.saveCredentialReceivedCredential?.baseURL.absoluteString, urlSuffix)
	}

	func testEditingAccountKeepsStoredURLFragment() throws {
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com/dav/user#/")), username: "user", password: "pass", allowedCertificate: nil)
		let viewModel = WebDAVAuthenticationViewModel(credential: credential, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		viewModel.password = "new-pass"
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: stateRecorder)

		XCTAssertEqual("https://example.com/dav/user#/", credentialManagerMock.saveCredentialReceivedCredential?.baseURL.absoluteString)
	}

	func testEditingUppercaseHTTPAccountKeepsInsecureConnectionAllowed() throws {
		let credential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "HTTP://example.com")), username: "user", password: "pass", allowedCertificate: nil)
		let viewModel = WebDAVAuthenticationViewModel(credential: credential, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: stateRecorder)
		guard case .authenticated = stateRecorder.getElements().last else {
			return XCTFail("Expected an authenticated state")
		}
		XCTAssertFalse(validationHelperMock.validateUrlCalled)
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
		XCTAssertEqual(1, credentialManagerMock.saveCredentialCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialReceivedCredential)
		XCTAssertEqual(.mockWithInsecureConnection, savedCredential)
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
		XCTAssertEqual(1, credentialManagerMock.saveCredentialCallsCount)
		let savedCredential = try XCTUnwrap(credentialManagerMock.saveCredentialReceivedCredential)
		XCTAssertEqual(.mock, savedCredential)
	}

	// MARK: - Presets

	func testPresetFormsComposeURL() throws {
		let expectedURLs: [WebDAVType: String] = [
			.koofr: "https://app.koofr.net/dav/Koofr",
			.nextcloud: "https://cloud.example.org/remote.php/webdav",
			.openCloud: "https://cloud.example.org/remote.php/dav/spaces/space%201",
			.oneAndOne: "https://webdav.office.1und1.de"
		]
		let fillIns: [WebDAVType: (WebDAVAuthenticationViewModel) -> Void] = [
			.koofr: { _ in },
			.nextcloud: { $0.server = "cloud.example.org" },
			.openCloud: { $0.server = "cloud.example.org"; $0.spaceID = "space 1" },
			.oneAndOne: { $0.variant = .oneAndOneWebhosting }
		]
		for (type, expectedURL) in expectedURLs {
			let fillIn = try XCTUnwrap(fillIns[type])
			verifiedCredentials.withLock { $0.removeAll() }
			let viewModel = makePresetViewModel(type: type)
			fillIn(viewModel)
			viewModel.username = "user"
			viewModel.password = "pass"
			let stateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccount()
			wait(for: stateRecorder)

			let verifiedCredential = try XCTUnwrap(verifiedCredentials.withLock { $0.first }, "\(type)")
			XCTAssertEqual(expectedURL, verifiedCredential.baseURL.absoluteString, "\(type)")
			XCTAssertEqual([.initial, .authenticating, .authenticated(verifiedCredential)], stateRecorder.getElements(), "\(type)")
		}
	}

	func testPresetFormShowsItsFields() {
		let koofr = makePresetViewModel(type: .koofr)
		XCTAssertEqual("Koofr", koofr.title)
		XCTAssertEqual(LocalizedString.getValue("webDAVAuthentication.hint.koofr"), koofr.hint)
		XCTAssertFalse(koofr.showsServerField || koofr.showsSpaceIDField || koofr.showsURLField)
		XCTAssert(koofr.variants.isEmpty)

		let openCloud = makePresetViewModel(type: .openCloud)
		XCTAssert(openCloud.showsServerField && openCloud.showsSpaceIDField)
		XCTAssertFalse(openCloud.showsURLField)

		XCTAssertEqual([.oneAndOneDSL, .oneAndOneWebhosting], makePresetViewModel(type: .oneAndOne).variants)
		XCTAssertNil(makePresetViewModel(type: .gmx).hint)
	}

	func testPresetSaveButtonRequiresPresetFields() {
		let viewModel = makePresetViewModel(type: .openCloud)
		var saveButtonIsEnabled: Bool?
		let cancellable = viewModel.saveButtonIsEnabled.sink { saveButtonIsEnabled = $0 }
		defer {
			cancellable.cancel()
		}
		viewModel.username = "user"
		viewModel.password = "pass"
		XCTAssertEqual(false, saveButtonIsEnabled)
		viewModel.server = "cloud.example.org"
		XCTAssertEqual(false, saveButtonIsEnabled)
		viewModel.spaceID = "  "
		XCTAssertEqual(false, saveButtonIsEnabled)
		viewModel.spaceID = "space"
		XCTAssertEqual(true, saveButtonIsEnabled)

		let oneAndOne = makePresetViewModel(type: .oneAndOne)
		let oneAndOneCancellable = oneAndOne.saveButtonIsEnabled.sink { saveButtonIsEnabled = $0 }
		defer {
			oneAndOneCancellable.cancel()
		}
		oneAndOne.username = "user"
		oneAndOne.password = "pass"
		XCTAssertEqual(false, saveButtonIsEnabled)
		oneAndOne.variant = .oneAndOneDSL
		XCTAssertEqual(true, saveButtonIsEnabled)
	}

	func testPresetHTTPServerAsksForInsecureConnection() throws {
		let viewModel = makePresetViewModel(type: .nextcloud)
		viewModel.server = "http://cloud.example.org:8080"
		viewModel.username = "user"
		viewModel.password = "pass"
		let stateRecorder = viewModel.$state.recordNext(2)
		viewModel.saveAccount()
		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .insecureConnectionNotAllowed], stateRecorder.getElements())
		XCTAssertEqual(0, verifyCredentialCallsCount)

		let transformedStateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithTransformedURL()
		wait(for: transformedStateRecorder)
		XCTAssertEqual("https://cloud.example.org:8080", viewModel.server)
		let verifiedCredential = try XCTUnwrap(verifiedCredentials.withLock { $0.first })
		XCTAssertEqual("https://cloud.example.org:8080/remote.php/webdav", verifiedCredential.baseURL.absoluteString)
	}

	func testChangingPresetEndpointValidatesCertificateAgain() {
		struct EndpointChange {
			let type: WebDAVType
			let enterEndpoint: (WebDAVAuthenticationViewModel) -> Void
			let changeEndpoint: (WebDAVAuthenticationViewModel) -> Void
		}
		let endpointChanges = [
			EndpointChange(type: .nextcloud, enterEndpoint: { $0.server = "cloud.example.org" }, changeEndpoint: { $0.server = "other.example.org" }),
			EndpointChange(type: .openCloud, enterEndpoint: { $0.server = "cloud.example.org"; $0.spaceID = "space" }, changeEndpoint: { $0.spaceID = "other-space" }),
			EndpointChange(type: .oneAndOne, enterEndpoint: { $0.variant = .oneAndOneDSL }, changeEndpoint: { $0.variant = .oneAndOneWebhosting })
		]
		for endpointChange in endpointChanges {
			validationHelperMock = TLSCertificateValidationHelpingMock()
			let viewModel = makePresetViewModel(type: endpointChange.type)
			validationHelperMock.validateUrlReturnValue = untrustedCertificate
			endpointChange.enterEndpoint(viewModel)
			viewModel.username = "user"
			viewModel.password = "pass"
			let untrustedStateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccount()
			wait(for: untrustedStateRecorder)

			let allowedStateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccountWithCertificate()
			wait(for: allowedStateRecorder)
			XCTAssertEqual(1, validationHelperMock.validateUrlCallsCount, "\(endpointChange.type)")

			validationHelperMock.validateUrlReturnValue = trustedCertificate
			endpointChange.changeEndpoint(viewModel)
			let changedStateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccount()
			wait(for: changedStateRecorder)
			XCTAssertEqual(2, validationHelperMock.validateUrlCallsCount, "\(endpointChange.type)")
			XCTAssertNil(verifiedCredentials.withLock { $0.last }?.allowedCertificate, "\(endpointChange.type)")
		}
	}

	func testPresetEditModeKeepsFullURL() throws {
		let viewModel = WebDAVAuthenticationViewModel(credential: .mock, type: .nextcloud, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		XCTAssertEqual("Nextcloud", viewModel.title)
		XCTAssertNotNil(viewModel.hint)
		XCTAssert(viewModel.showsURLField)
		XCTAssertFalse(viewModel.showsServerField)

		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: stateRecorder)
		let verifiedCredential = try XCTUnwrap(verifiedCredentials.withLock { $0.first })
		XCTAssertEqual("https://example.com", verifiedCredential.baseURL.absoluteString)
	}

	// MARK: - Duplicates

	func testUpdateAccountToAnotherAccountsCredentialIsRefused() {
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		credentialManagerMock.identifierOfOtherAccountWithSameLoginAsReturnValue = "account-b"
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.url = "https://other.example.com"
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .authenticating, .error(WebDAVAuthenticationError.credentialBelongsToAnotherAccount)], stateRecorder.getElements())
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testUpdatedAccountIsSavedOnlyIfTheLoginHoldsItsVaults() {
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		viewModel.url = "https://other.example.com"
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderClosure = { _, _ in throw CloudProviderAccountError.loginHoldsOtherVaults }
		let refusedRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: refusedRecorder)
		XCTAssertEqual([.initial, .authenticating, .error(CloudProviderAccountError.loginHoldsOtherVaults)], refusedRecorder.getElements())
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)

		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderClosure = nil
		viewModel.askAboutChangedVaults = { _ in
			XCTFail("Asked although no vault changed")
			return false
		}
		let savedRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: savedRecorder)
		XCTAssertEqual(["https://other.example.com"], credentialManagerMock.saveCredentialReceivedInvocations.map(\.baseURL.absoluteString))
		XCTAssertEqual([WebDAVCredential.mock.identifier, WebDAVCredential.mock.identifier], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
	}

	func testAddedLoginOfAnExistingAccountIsRefusedIfItHoldsOtherVaults() {
		let viewModel = makePresetViewModel(type: .custom)
		credentialManagerMock.saveCredentialClosure = { _ in
			throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: "account-b")
		}
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError = CloudProviderAccountError.loginHoldsOtherVaults
		viewModel.url = "https://example.com"
		viewModel.username = "user"
		viewModel.password = "pass"
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .authenticating, .error(CloudProviderAccountError.loginHoldsOtherVaults)], stateRecorder.getElements())
		XCTAssertEqual([viewModel.identifier], credentialManagerMock.saveCredentialReceivedInvocations.map(\.identifier), "The stored login of the existing account must stay")
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testLoginWithChangedVaultsIsSavedOnlyIfTheUserAgrees() {
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		viewModel.password = "new"
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work", "Family"]
		var questions = [[String]]()
		for agrees in [false, true] {
			viewModel.askAboutChangedVaults = {
				questions.append($0)
				return agrees
			}
			let stateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccount()
			wait(for: stateRecorder)

			if agrees {
				XCTAssertEqual(viewModel.state, credentialManagerMock.saveCredentialReceivedCredential.map { .authenticated($0) })
				XCTAssertEqual(["new"], credentialManagerMock.saveCredentialReceivedInvocations.map(\.password))
				XCTAssertEqual([WebDAVCredential.mock.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
			} else {
				XCTAssertEqual(.initial, viewModel.state)
				XCTAssertEqual("new", viewModel.password)
				XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
				XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
			}
		}
		XCTAssertEqual([["Work", "Family"], ["Work", "Family"]], questions)
	}

	func testAddedLoginOfAnExistingAccountWithChangedVaultsIsSavedOnlyIfTheUserAgrees() {
		credentialManagerMock.saveCredentialClosure = { credential in
			if credential.identifier != "account-b" {
				throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: "account-b")
			}
		}
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work"]
		for agrees in [false, true] {
			let viewModel = makePresetViewModel(type: .custom)
			viewModel.url = "https://example.com"
			viewModel.username = "user"
			viewModel.password = "pass"
			viewModel.askAboutChangedVaults = { _ in agrees }
			let stateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccount()
			wait(for: stateRecorder)

			let savedIdentifiers = credentialManagerMock.saveCredentialReceivedInvocations.map(\.identifier)
			XCTAssertEqual(agrees ? 1 : 0, savedIdentifiers.count { $0 == "account-b" })
			XCTAssertEqual(agrees ? ["account-b"] : [], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
		}
	}

	func testSaveAccountReusesIdentifierOfExistingCredential() throws {
		let viewModel = makePresetViewModel(type: .custom)
		credentialManagerMock.saveCredentialClosure = { credential in
			if credential.identifier != "account-b" {
				throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: "account-b")
			}
		}
		viewModel.url = "https://example.com"
		viewModel.username = "user"
		viewModel.password = "pass"
		validationHelperMock.validateUrlReturnValue = untrustedCertificate
		let certificateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: certificateRecorder)
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithCertificate()

		wait(for: stateRecorder)
		let expectedCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "pass", allowedCertificate: WebDAVCredential.mockCertificate, identifier: "account-b")
		XCTAssertEqual(.authenticated(expectedCredential), stateRecorder.getElements().last)
		XCTAssertEqual(expectedCredential, credentialManagerMock.saveCredentialReceivedInvocations.last)
		XCTAssertEqual(["account-b"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
		XCTAssertEqual(["account-b"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	// MARK: - Repair

	func testRepairPresetComposesURLAndKeepsAccountUID() throws {
		let viewModel = makeRepairViewModel(type: .nextcloud)
		XCTAssert(viewModel.showsServerField)
		XCTAssertFalse(viewModel.showsURLField)
		viewModel.server = "cloud.example.org"
		viewModel.username = "user"
		viewModel.password = "pass"
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()

		wait(for: stateRecorder)
		let verifiedCredential = try XCTUnwrap(verifiedCredentials.withLock { $0.first })
		XCTAssertEqual("https://cloud.example.org/remote.php/webdav", verifiedCredential.baseURL.absoluteString)
		XCTAssertEqual([.initial, .authenticating, .authenticated(verifiedCredential)], stateRecorder.getElements())
		XCTAssertEqual(["repaired-account"], credentialManagerMock.saveCredentialReceivedInvocations.map(\.identifier))
		XCTAssertEqual(["repaired-account"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
		XCTAssertEqual(["repaired-account"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testRepairWithAnotherAccountsLoginIsRefusedBeforeVaultCheck() {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError = CloudProviderAccountError.loginHoldsOtherVaults
		credentialManagerMock.identifierOfOtherAccountWithSameLoginAsReturnValue = "account-b"
		let viewModel = makeFilledRepairViewModel()
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .authenticating, .error(WebDAVAuthenticationError.credentialBelongsToAnotherAccount)], stateRecorder.getElements())
		XCTAssertFalse(vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderCalled)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testRepairChecksOtherAccountsWithoutURLFragment() {
		credentialManagerMock.identifierOfOtherAccountWithSameLoginAsClosure = { $0.baseURL.absoluteString == "https://example.com/dav/user" ? "account-b" : nil }
		let viewModel = makeFilledRepairViewModel()
		viewModel.url = "https://example.com/dav/user#/"
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .authenticating, .error(WebDAVAuthenticationError.credentialBelongsToAnotherAccount)], stateRecorder.getElements())
		XCTAssertFalse(vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderCalled)
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
	}

	func testRepairRefusedByVaultCheckSavesNothing() {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError = CloudProviderAccountError.loginHoldsOtherVaults
		let viewModel = makeFilledRepairViewModel()
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()

		wait(for: stateRecorder)
		XCTAssertEqual([.initial, .authenticating, .error(CloudProviderAccountError.loginHoldsOtherVaults)], stateRecorder.getElements())
		XCTAssertFalse(credentialManagerMock.saveCredentialCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testEditFormStartsRepairOrEdit() throws {
		let coordinator = ServerLoginCoordinator<WebDAVCredential>(navigationController: UINavigationController()) { _ in UIViewController() }
		let repairForm = coordinator.makeEditForm(for: nil, ofAccountWithUID: "repaired-account", type: .nextcloud)
		let repairViewController = try XCTUnwrap(repairForm as? WebDAVAuthenticationViewController)
		XCTAssertIdentical(coordinator, repairViewController.coordinator)
		let repairViewModel = repairViewController.viewModel
		XCTAssertEqual("repaired-account", repairViewModel.identifier)
		XCTAssert(repairViewModel.username.isEmpty)
		XCTAssert(repairViewModel.password.isEmpty)
		XCTAssert(repairViewModel.showsServerField)

		let editForm = coordinator.makeEditForm(for: .mock, ofAccountWithUID: WebDAVCredential.mock.identifier, type: .nextcloud)
		let editViewModel = try XCTUnwrap(editForm as? WebDAVAuthenticationViewController).viewModel
		XCTAssertEqual(WebDAVCredential.mock.identifier, editViewModel.identifier)
		XCTAssertEqual("user", editViewModel.username)
		XCTAssertEqual("https://example.com", editViewModel.url)
		XCTAssert(editViewModel.showsURLField)
	}

	// MARK: - Wrong WebDAV path

	func testWrongPathSuggestsDetectedBase() throws {
		for (detectedBase, expectedSuggestion) in [("https://example.com/nextcloud", "https://example.com/nextcloud/remote.php/webdav"), ("https://example.com", "https://example.com/remote.php/webdav"), ("https://example.com/apps/team", "https://example.com/apps/team/remote.php/webdav")] {
			verifiedCredentials.withLock { $0.removeAll() }
			let viewModel = try makeWrongPathViewModel(detectedServer: (XCTUnwrap(URL(string: detectedBase)), .nextcloud), failingURLs: ["https://example.com/nextcloud"])
			let stateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccount()
			wait(for: stateRecorder)
			let suggestedURL = try XCTUnwrap(URL(string: expectedSuggestion))
			XCTAssertEqual(.wrongWebDAVPath(suggestedURL: suggestedURL, productName: "Nextcloud"), stateRecorder.getElements().last)

			let retryStateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccountWithSuggestedURL()
			wait(for: retryStateRecorder)
			XCTAssertEqual(suggestedURL, verifiedCredentials.withLock { $0.last }?.baseURL)
			guard case .authenticated = retryStateRecorder.getElements().last else {
				return XCTFail("Expected an authenticated state")
			}
		}
	}

	func testWrongPathRetryFailingAgainShowsError() throws {
		let detectedServer = try (XCTUnwrap(URL(string: "https://example.com")), WebDAVType.ownCloud)
		let viewModel = makeWrongPathViewModel(detectedServer: detectedServer, failingURLs: ["https://example.com/nextcloud", "https://example.com/remote.php/webdav"])
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: stateRecorder)

		let retryStateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithSuggestedURL()
		wait(for: retryStateRecorder)
		XCTAssertEqual(.error(WebDAVError.httpError(statusCode: 405)), retryStateRecorder.getElements().last)
		XCTAssertEqual(1, detectServerProductCallsCount)

		let nextStateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: nextStateRecorder)
		XCTAssertEqual(2, detectServerProductCallsCount)
	}

	func testWrongPathKeepsAcceptedCertificate() throws {
		let detectedServer = try (XCTUnwrap(URL(string: "https://example.com")), WebDAVType.nextcloud)
		let viewModel = makeWrongPathViewModel(detectedServer: detectedServer, failingURLs: ["https://example.com/nextcloud"])
		validationHelperMock.validateUrlReturnValue = untrustedCertificate
		let untrustedStateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: untrustedStateRecorder)

		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithCertificate()
		wait(for: stateRecorder)
		XCTAssertEqual([WebDAVCredential.mockCertificate], detectServerProductCertificates.withLock { $0 })

		let retryStateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccountWithSuggestedURL()
		wait(for: retryStateRecorder)
		guard case let .authenticated(savedCredential) = retryStateRecorder.getElements().last else {
			return XCTFail("Expected an authenticated state")
		}
		XCTAssertEqual("https://example.com/remote.php/webdav", savedCredential.baseURL.absoluteString)
		XCTAssertEqual(WebDAVCredential.mockCertificate, savedCredential.allowedCertificate)
		XCTAssertEqual(1, validationHelperMock.validateUrlCallsCount)
	}

	func testWrongPathOnSuggestedURLShowsNotWebDAVFolder() throws {
		let detectedServer = try (XCTUnwrap(URL(string: "https://example.com")), WebDAVType.nextcloud)
		for (enteredURL, failedURL) in [("https://example.com/remote.php/webdav/", "https://example.com/remote.php/webdav/"), ("HTTPS://example.com/remote.php/webdav", "https://example.com/remote.php/webdav")] {
			let viewModel = makeWrongPathViewModel(detectedServer: detectedServer, failingURLs: [failedURL])
			viewModel.url = enteredURL
			let stateRecorder = viewModel.$state.recordNext(3)
			viewModel.saveAccount()
			wait(for: stateRecorder)
			XCTAssertEqual(.error(WebDAVAuthenticationError.notWebDAVFolder), stateRecorder.getElements().last, failedURL)
		}
	}

	func testWrongPathWithoutDetectedProductShowsNotWebDAVFolder() {
		let viewModel = makeWrongPathViewModel(detectedServer: nil, failingURLs: ["https://example.com/nextcloud"])
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: stateRecorder)
		XCTAssertEqual(.error(WebDAVAuthenticationError.notWebDAVFolder), stateRecorder.getElements().last)
		XCTAssertEqual(1, detectServerProductCallsCount)
	}

	func testPresetNeverDetectsWrongPath() throws {
		let detectedServer = try (XCTUnwrap(URL(string: "https://cloud.example.org")), WebDAVType.nextcloud)
		let viewModel = makeWrongPathViewModel(type: .nextcloud, detectedServer: detectedServer, failingURLs: ["https://cloud.example.org/remote.php/webdav"])
		viewModel.server = "cloud.example.org"
		let stateRecorder = viewModel.$state.recordNext(3)
		viewModel.saveAccount()
		wait(for: stateRecorder)
		XCTAssertEqual(.error(WebDAVError.httpError(statusCode: 405)), stateRecorder.getElements().last)
		XCTAssertEqual(0, detectServerProductCallsCount)
	}

	private var detectServerProductCertificates = OSAllocatedUnfairLock<[Data?]>(initialState: [])
	private var detectServerProductCallsCount: Int {
		detectServerProductCertificates.withLock { $0.count }
	}

	private func makePresetViewModel(type: WebDAVType) -> WebDAVAuthenticationViewModel {
		let viewModel = WebDAVAuthenticationViewModel(type: type, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		return viewModel
	}

	private func makeRepairViewModel(type: WebDAVType) -> WebDAVAuthenticationViewModel {
		let viewModel = WebDAVAuthenticationViewModel(repairingAccountWithUID: "repaired-account", type: type, credentialManager: credentialManagerMock, validationHelper: validationHelperMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		validationHelperMock.validateUrlReturnValue = trustedCertificate
		viewModel.verifyCredential = makeCountingVerifyCredential()
		return viewModel
	}

	private func makeFilledRepairViewModel() -> WebDAVAuthenticationViewModel {
		let viewModel = makeRepairViewModel(type: .custom)
		viewModel.url = "https://example.com"
		viewModel.username = "user"
		viewModel.password = "pass"
		return viewModel
	}

	private func makeWrongPathViewModel(type: WebDAVType = .custom, detectedServer: (URL, WebDAVType)?, failingURLs: [String]) -> WebDAVAuthenticationViewModel {
		let viewModel = makePresetViewModel(type: type)
		let verifiedCredentials = verifiedCredentials!
		viewModel.verifyCredential = { credential in
			verifiedCredentials.withLock { $0.append(credential) }
			if failingURLs.contains(credential.baseURL.absoluteString) {
				throw WebDAVError.httpError(statusCode: 405)
			}
		}
		let detectServerProductCertificates = detectServerProductCertificates
		viewModel.detectServerProduct = { _, allowedCertificate in
			detectServerProductCertificates.withLock { $0.append(allowedCertificate) }
			return detectedServer.map { (base: $0.0, type: $0.1) }
		}
		viewModel.url = "https://example.com/nextcloud"
		viewModel.username = "user"
		viewModel.password = "pass"
		return viewModel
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
	static let mockWithAllowedCertificate = WebDAVCredential(baseURL: URL(string: "https://example.com")!, username: "user", password: "pass", allowedCertificate: mockCertificate, identifier: mock.identifier)
	static let mockWithInsecureConnection = WebDAVCredential(baseURL: URL(string: "http://example.com")!, username: "user", password: "pass", allowedCertificate: nil, identifier: mock.identifier)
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
		case let (.wrongWebDAVPath(lhsURL, lhsProductName), .wrongWebDAVPath(rhsURL, rhsProductName)):
			return lhsURL == rhsURL && lhsProductName == rhsProductName
		case let (.error(lhsError), .error(rhsError)):
			return lhsError as NSError == rhsError as NSError
		case let (.authenticated(lhsCredential), .authenticated(rhsCredential)):
			return lhsCredential == rhsCredential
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
