//
//  S3AuthenticationViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 30.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class S3AuthenticationViewModelTests: XCTestCase {
	var existingCredentialViewModel: S3AuthenticationViewModel!
	var viewModel: S3AuthenticationViewModel!
	var credentialManagerMock: S3CredentialManagerTypeMock!
	var credentialVerifierMock: S3CredentialVerifierTypeMock!
	var cloudProviderUpdatingMock: CloudProviderUpdatingMock!
	var vaultManagerMock: VaultManagerMock!
	private var accountManager: CloudProviderAccountDBManager!
	private var storedCredentials = [String: S3Credential]()
	let existingDisplayName = "Foo-1234"

	let defaultDisplayName = "Cryptomator S3"
	let defaultAccessKey = "My Access Key"
	let defaultSecretKey = "My Secret Key"
	let defaultExistingBucket = "cryptomator-test"
	let defaultEndpoint = "https://example.com"
	let defaultRegion = "custom-region"

	override func setUp() async throws {
		try await super.setUp()
		credentialManagerMock = S3CredentialManagerTypeMock()
		storedCredentials = [:]
		credentialManagerMock.getCredentialWithClosure = { [unowned self] identifier in
			storedCredentials[identifier]
		}
		credentialManagerMock.saveCredentialDisplayNameClosure = { [unowned self] credential, _ in
			storedCredentials[credential.identifier] = credential
		}
		let inMemoryDB = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(inMemoryDB)
		accountManager = withDependencies {
			$0.database = inMemoryDB
		} operation: {
			CloudProviderAccountDBManager()
		}
		credentialVerifierMock = S3CredentialVerifierTypeMock()
		credentialVerifierMock.verifyCredentialClosure = { $0 }
		cloudProviderUpdatingMock = CloudProviderUpdatingMock()
		vaultManagerMock = VaultManagerMock()
		viewModel = S3AuthenticationViewModel(verifier: credentialVerifierMock, credentialManager: credentialManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
		existingCredentialViewModel = S3AuthenticationViewModel(displayName: existingDisplayName, credential: .stub, verifier: credentialVerifierMock, credentialManager: credentialManagerMock, vaultManager: vaultManagerMock)
	}

	func testInitialStateDefaultViewModel() {
		XCTAssertEqual(.notLoggedIn, viewModel.loginState)
		XCTAssert(viewModel.displayName.isEmpty)
		XCTAssert(viewModel.accessKey.isEmpty)
		XCTAssert(viewModel.secretKey.isEmpty)
		XCTAssert(viewModel.existingBucket.isEmpty)
		XCTAssertEqual("https://", viewModel.endpoint)
		XCTAssert(viewModel.region.isEmpty)
	}

	func testInitialStateExistingCredentialViewModel() {
		XCTAssertEqual(.notLoggedIn, existingCredentialViewModel.loginState)
		let existingCredential = S3Credential.stub
		XCTAssertEqual(existingDisplayName, existingCredentialViewModel.displayName)
		XCTAssertEqual(existingCredential.accessKey, existingCredentialViewModel.accessKey)
		XCTAssertEqual(existingCredential.secretKey, existingCredentialViewModel.secretKey)
		XCTAssertEqual(existingCredential.bucket, existingCredentialViewModel.existingBucket)
		XCTAssertEqual(existingCredential.url.absoluteString, existingCredentialViewModel.endpoint)
		XCTAssertEqual(existingCredential.region, existingCredentialViewModel.region)
	}

	func testSaveIsDisabled() {
		let recorder = viewModel.saveDisabled.recordNext(7)
		viewModel.displayName = "Cryptomator S3"
		viewModel.accessKey = "My Access Key"
		viewModel.secretKey = "My Secret Key"
		viewModel.existingBucket = "cryptomator-test"
		viewModel.endpoint = "https://example.com"
		viewModel.region = "custom-region"
		XCTAssertEqual([true, true, true, true, true, true, false], recorder.getElements())
	}

	func testSaveS3Credential() throws {
		let recorder = viewModel.$loginState.recordNext(3)
		let verifiedRegion = "verified-region"
		credentialVerifierMock.verifyCredentialClosure = { credential in
			S3Credential(accessKey: credential.accessKey, secretKey: credential.secretKey, url: credential.url, bucket: credential.bucket, region: verifiedRegion, forcePathStyle: true, identifier: credential.identifier)
		}

		prepareViewModelWithDefaultValues()

		viewModel.saveS3Credential()

		wait(for: recorder)
		let stateChanges = recorder.getElements()
		XCTAssertEqual(3, stateChanges.count)
		XCTAssertEqual(0, stateChanges.firstIndex(of: .notLoggedIn))
		XCTAssertEqual(1, stateChanges.firstIndex(of: .verifyingCredentials))
		let finalState = stateChanges[2]
		XCTAssertEqual(viewModel.loginState, finalState)
		guard case let S3LoginState.loggedIn(credential) = finalState else {
			XCTFail("Unexpected final state: \(finalState)")
			return
		}
		XCTAssertEqual(defaultAccessKey, credential.accessKey)
		XCTAssertEqual(defaultSecretKey, credential.secretKey)
		XCTAssertEqual(defaultExistingBucket, credential.bucket)
		XCTAssertEqual(defaultEndpoint, credential.url.absoluteString)
		XCTAssertEqual(verifiedRegion, credential.region)
		XCTAssertEqual(true, credential.forcePathStyle)
		XCTAssertEqual(defaultRegion, credentialVerifierMock.verifyCredentialReceivedCredential?.region)

		XCTAssertEqual(1, credentialManagerMock.saveCredentialDisplayNameCallsCount)
		let receivedArguments = try XCTUnwrap(credentialManagerMock.saveCredentialDisplayNameReceivedArguments)
		XCTAssertEqual(credential, receivedArguments.credential)
		XCTAssertEqual([credential.identifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testSaveS3CredentialFailIfVerificationFails() {
		let recorder = viewModel.$loginState.recordNext(3)

		prepareViewModelWithDefaultValues()
		credentialVerifierMock.verifyCredentialThrowableError = CloudProviderError.unauthorized

		viewModel.saveS3Credential()

		wait(for: recorder)
		let stateChanges = recorder.getElements()
		let expectedStateChanges: [S3LoginState] = [.notLoggedIn, .verifyingCredentials, .error(S3AuthenticationError.invalidCredentials)]
		XCTAssertEqual(expectedStateChanges, stateChanges)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testSaveS3CredentialFailIfServerIsUnreachable() {
		let recorder = viewModel.$loginState.recordNext(3)

		prepareViewModelWithDefaultValues()
		credentialVerifierMock.verifyCredentialThrowableError = LocalizedCloudProviderError.noInternetConnection

		viewModel.saveS3Credential()

		wait(for: recorder)
		let expectedStateChanges: [S3LoginState] = [.notLoggedIn, .verifyingCredentials, .error(S3AuthenticationError.serverUnreachable)]
		XCTAssertEqual(expectedStateChanges, recorder.getElements())
	}

	func testSaveS3CredentialFailIfBucketDoesNotExist() throws {
		let recorder = viewModel.$loginState.recordNext(3)

		prepareViewModelWithDefaultValues()
		credentialVerifierMock.verifyCredentialThrowableError = S3AuthenticatorError.bucketNotFound

		viewModel.saveS3Credential()

		wait(for: recorder)
		let error = S3AuthenticationError.bucketNotFound(viewModel.existingBucket)
		XCTAssertEqual([.notLoggedIn, .verifyingCredentials, .error(error)], recorder.getElements())
		XCTAssert(try XCTUnwrap(error.errorDescription).contains(viewModel.existingBucket))
	}

	func testSaveS3CredentialFailIfEndpointIsNonValidURL() {
		let recorder = viewModel.$loginState.recordNext(2)

		prepareViewModelWithDefaultValues()
		viewModel.endpoint = "https://example invalid endpoint"

		viewModel.saveS3Credential()

		wait(for: recorder)
		let stateChanges = recorder.getElements()
		let expectedStateChanges: [S3LoginState] = [.notLoggedIn, .error(S3AuthenticationError.invalidEndpoint)]
		XCTAssertEqual(expectedStateChanges, stateChanges)
	}

	func testSaveS3CredentialFailIfEndpointHasNoSchemeOrHost() {
		let invalidEndpoints = ["hello", "8", "ftp://example.com", "://missing-scheme.com", "https://", "https://:443"]
		for invalidEndpoint in invalidEndpoints {
			let vm = S3AuthenticationViewModel(verifier: credentialVerifierMock, credentialManager: credentialManagerMock)
			vm.displayName = defaultDisplayName
			vm.accessKey = defaultAccessKey
			vm.secretKey = defaultSecretKey
			vm.existingBucket = defaultExistingBucket
			vm.endpoint = invalidEndpoint
			vm.region = defaultRegion

			let recorder = vm.$loginState.recordNext(2)

			vm.saveS3Credential()

			wait(for: recorder)
			let stateChanges = recorder.getElements()
			let expectedStateChanges: [S3LoginState] = [.notLoggedIn, .error(S3AuthenticationError.invalidEndpoint)]
			XCTAssertEqual(expectedStateChanges, stateChanges, "Expected invalidEndpoint error for: \(invalidEndpoint)")
		}
	}

	func testSaveS3CredentialForExistingCredential() {
		let recorder = existingCredentialViewModel.$loginState.recordNext(3)
		existingCredentialViewModel.saveS3Credential()

		wait(for: recorder)
		let stateChanges = recorder.getElements()
		let expectedStateChanges: [S3LoginState] = [.notLoggedIn, .verifyingCredentials, .loggedIn(.stub)]
		XCTAssertEqual(expectedStateChanges, stateChanges)
	}

	// MARK: - Path style

	func testPathStyleSwitchOfPlainForm() {
		for (switchIsOn, expectedForcePathStyle) in [(true, true), (false, nil)] as [(Bool, Bool?)] {
			let viewModel = makeViewModel(type: .custom)
			fillCredentialFields(of: viewModel)
			viewModel.endpoint = defaultEndpoint
			viewModel.region = defaultRegion
			viewModel.forcePathStyle = switchIsOn

			let finalState = save(viewModel)

			let receivedCredential = credentialVerifierMock.verifyCredentialReceivedCredential
			XCTAssertEqual(expectedForcePathStyle, receivedCredential?.forcePathStyle)
			XCTAssertEqual(receivedCredential.map { .loggedIn($0) }, finalState)
		}
	}

	func testEditingKeepsStoredPathStyle() throws {
		let storedCredential = try S3Credential(accessKey: "access-key-123", secretKey: "secret-key-345", url: XCTUnwrap(URL(string: "https://example.com")), bucket: "exampleBucket", region: "customRegion", forcePathStyle: true, identifier: "Foo-12345")
		let viewModel = makeViewModel(type: .hetzner, credential: storedCredential)
		XCTAssertTrue(viewModel.forcePathStyle)

		XCTAssertEqual(.loggedIn(storedCredential), save(viewModel))
		XCTAssertEqual(true, credentialVerifierMock.verifyCredentialReceivedCredential?.forcePathStyle)
	}

	// MARK: - Presets

	func testHetznerPresetLogin() throws {
		let viewModel = makeViewModel(type: .hetzner)
		fillCredentialFields(of: viewModel)
		viewModel.choice = .listed("fsn1")

		let finalState = save(viewModel)

		let receivedCredential = try XCTUnwrap(credentialVerifierMock.verifyCredentialReceivedCredential)
		XCTAssertEqual("https://fsn1.your-objectstorage.com", receivedCredential.url.absoluteString)
		XCTAssertEqual("fsn1", receivedCredential.region)
		XCTAssertNil(receivedCredential.forcePathStyle)
		XCTAssertEqual(viewModel.credentialIdentifier, receivedCredential.identifier)
		XCTAssertEqual(1, credentialManagerMock.saveCredentialDisplayNameCallsCount)
		XCTAssertEqual(.loggedIn(receivedCredential), finalState)
		XCTAssertEqual([viewModel.credentialIdentifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testMinIOPresetLoginForcesPathStyle() {
		let viewModel = makeViewModel(type: .minIO)
		fillCredentialFields(of: viewModel)
		viewModel.server = "http://127.0.0.1:9000"
		viewModel.choice = .listed("us-east-1")

		_ = save(viewModel)

		XCTAssertEqual("http://127.0.0.1:9000", credentialVerifierMock.verifyCredentialReceivedCredential?.url.absoluteString)
		XCTAssertEqual(true, credentialVerifierMock.verifyCredentialReceivedCredential?.forcePathStyle)
	}

	func testPresetInEditModeShowsFullEndpoint() {
		let viewModel = makeViewModel(type: .akamai, credential: .stub)

		XCTAssertEqual("Akamai Object Storage", viewModel.title)
		XCTAssertEqual(LocalizedString.getValue("s3Authentication.hint.akamai"), viewModel.hint)
		XCTAssertTrue(viewModel.showsEndpointFields)
		XCTAssertTrue(viewModel.showsPathStyleSwitch)
		XCTAssertFalse(viewModel.showsServerField)
		XCTAssertFalse(viewModel.showsAccountIDField)
		XCTAssertFalse(viewModel.showsChoiceField)
		XCTAssertEqual(S3Credential.stub.url.absoluteString, viewModel.endpoint)
		XCTAssertEqual(S3Credential.stub.region, viewModel.region)
	}

	func testPresetAddFormShowsOnlyItsFields() {
		let hetzner = makeViewModel(type: .hetzner)
		XCTAssertEqual("Hetzner Object Storage", hetzner.title)
		XCTAssertNil(hetzner.hint)
		XCTAssertEqual(["fsn1", "nbg1", "hel1"], hetzner.choices)
		XCTAssertEqual(LocalizedString.getValue("s3Authentication.region"), hetzner.choiceLabel)
		XCTAssertFalse(hetzner.showsEndpointFields)
		XCTAssertFalse(hetzner.showsPathStyleSwitch)
		XCTAssertFalse(hetzner.showsServerField)
		XCTAssertFalse(hetzner.showsAccountIDField)
		XCTAssertFalse(hetzner.showsOtherChoiceField)
		hetzner.choice = .other
		XCTAssertTrue(hetzner.showsOtherChoiceField)

		let akamai = makeViewModel(type: .akamai)
		XCTAssertEqual(LocalizedString.getValue("s3Authentication.endpointName"), akamai.choiceLabel)
		XCTAssertEqual(String(format: LocalizedString.getValue("s3Authentication.example"), "us-east-1"), akamai.otherChoicePlaceholder)

		let cloudflare = makeViewModel(type: .cloudflareR2)
		XCTAssertTrue(cloudflare.showsAccountIDField)
		XCTAssertFalse(cloudflare.showsChoiceField)

		let minIO = makeViewModel(type: .minIO)
		XCTAssertTrue(minIO.showsServerField)
		XCTAssertTrue(minIO.showsChoiceField)
	}

	func testSaveIsDisabledUntilPresetFieldsAreFilled() {
		let viewModel = makeViewModel(type: .hetzner)
		let recorder = viewModel.saveDisabled.recordNext(9)
		fillCredentialFields(of: viewModel)
		viewModel.choice = .other
		viewModel.otherChoice = " "
		viewModel.otherChoice = "fsn1"
		viewModel.choice = .listed("nbg1")
		XCTAssertEqual([true, true, true, true, true, true, true, false, false], recorder.getElements())

		let cloudflare = makeViewModel(type: .cloudflareR2)
		fillCredentialFields(of: cloudflare)
		XCTAssertFalse(cloudflare.isReadyToSave)
		cloudflare.accountID = "0123abcd"
		XCTAssertTrue(cloudflare.isReadyToSave)

		let minIO = makeViewModel(type: .minIO)
		fillCredentialFields(of: minIO)
		minIO.choice = .listed("us-east-1")
		XCTAssertFalse(minIO.isReadyToSave)
		minIO.server = "minio.example.org"
		XCTAssertTrue(minIO.isReadyToSave)
	}

	func testSubmittingSavesOnlyWhenReady() {
		let viewModel = makeViewModel(type: .hetzner)
		fillCredentialFields(of: viewModel)

		viewModel.saveS3CredentialIfReady()

		XCTAssertEqual(.notLoggedIn, viewModel.loginState)
		XCTAssertFalse(credentialVerifierMock.verifyCredentialCalled)

		viewModel.choice = .listed("fsn1")
		let recorder = viewModel.$loginState.recordNext(3)
		viewModel.saveS3CredentialIfReady()
		wait(for: recorder)

		XCTAssertTrue(credentialVerifierMock.verifyCredentialCalled)
		XCTAssertEqual(credentialVerifierMock.verifyCredentialReceivedCredential.map { .loggedIn($0) }, viewModel.loginState)
	}

	func testPresetLoginReportsCompositionError() {
		let viewModel = makeViewModel(type: .hetzner)
		fillCredentialFields(of: viewModel)
		viewModel.choice = .other
		viewModel.otherChoice = "a.b"
		let recorder = viewModel.$loginState.recordNext(2)

		viewModel.saveS3Credential()

		wait(for: recorder)
		XCTAssertEqual([.notLoggedIn, .error(S3AuthenticationError.invalidRegion)], recorder.getElements())
		XCTAssertFalse(credentialVerifierMock.verifyCredentialCalled)
	}

	// MARK: - Duplicate accounts

	func testPresetLoginReusesIdentifierOfMatchingPlainAccount() throws {
		for storedEndpoint in ["https://FSN1.your-objectstorage.com/", "HTTPS://fsn1.your-objectstorage.com", "https://fsn1.your-objectstorage.com:443"] {
			try storeAccount("plain-1", type: .custom, credential: storedHetznerCredential(identifier: "plain-1", endpoint: storedEndpoint))
			let viewModel = makeFilledHetznerViewModel()

			_ = save(viewModel)

			XCTAssertEqual("plain-1", savedIdentifier(), storedEndpoint)
			XCTAssertEqual("new-secret", storedCredentials["plain-1"]?.secretKey, storedEndpoint)
			XCTAssertEqual("https://fsn1.your-objectstorage.com", storedCredentials["plain-1"]?.url.absoluteString, storedEndpoint)
			XCTAssertEqual(["plain-1"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations.suffix(1), storedEndpoint)
			try accountManager.removeAccount(with: "plain-1")
		}
	}

	func testPresetLoginMatchesEndpointWithDefaultHTTPPort() throws {
		let storedCredential = try S3Credential(accessKey: defaultAccessKey, secretKey: "old-secret", url: XCTUnwrap(URL(string: "http://minio.example.org:80")), bucket: defaultExistingBucket, region: "us-east-1", identifier: "plain-1")
		try storeAccount("plain-1", type: .custom, credential: storedCredential)
		let viewModel = makeViewModel(type: .minIO)
		fillCredentialFields(of: viewModel)
		viewModel.server = "http://minio.example.org"
		viewModel.choice = .listed("us-east-1")

		_ = save(viewModel)

		XCTAssertEqual("plain-1", savedIdentifier())
	}

	func testPresetLoginUpdatesMatchingAccountOfSamePreset() throws {
		try storeAccount("hetzner-1", type: .hetzner, credential: storedHetznerCredential(identifier: "hetzner-1"))
		let viewModel = makeFilledHetznerViewModel()

		_ = save(viewModel)

		XCTAssertEqual("hetzner-1", savedIdentifier())
		XCTAssertEqual("new-secret", storedCredentials["hetzner-1"]?.secretKey)
	}

	func testPresetLoginAddsAccountWhenRegionBucketAccessKeyOrEndpointDiffers() throws {
		let differingCredentials = [
			storedHetznerCredential(identifier: "plain-1", region: "nbg1"),
			storedHetznerCredential(identifier: "plain-1", bucket: "other-bucket"),
			storedHetznerCredential(identifier: "plain-1", accessKey: "other-access-key"),
			storedHetznerCredential(identifier: "plain-1", endpoint: "https://nbg1.your-objectstorage.com")
		]
		for storedCredential in differingCredentials {
			try storeAccount("plain-1", type: .custom, credential: storedCredential)
			let viewModel = makeFilledHetznerViewModel()

			_ = save(viewModel)

			XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
			XCTAssertEqual(storedCredential, storedCredentials["plain-1"])
			try accountManager.removeAccount(with: "plain-1")
		}
	}

	func testPresetLoginAddsAccountWhenBasePathDiffers() throws {
		let storedCredential = try S3Credential(accessKey: defaultAccessKey, secretKey: "old-secret", url: XCTUnwrap(URL(string: "https://s3.example.org/tenant/a")), bucket: defaultExistingBucket, region: "us-east-1", identifier: "plain-1")
		try storeAccount("plain-1", type: .custom, credential: storedCredential)
		let viewModel = makeViewModel(type: .minIO)
		fillCredentialFields(of: viewModel)
		viewModel.server = "https://s3.example.org/tenant/b"
		viewModel.choice = .listed("us-east-1")

		_ = save(viewModel)

		XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
		XCTAssertEqual(storedCredential, storedCredentials["plain-1"])
	}

	func testPresetLoginAddsAccountWhenSeveralAccountsMatch() throws {
		let firstCredential = storedHetznerCredential(identifier: "plain-1")
		let secondCredential = storedHetznerCredential(identifier: "plain-2")
		try storeAccount("plain-1", type: .custom, credential: firstCredential)
		try storeAccount("plain-2", type: .custom, credential: secondCredential)
		let viewModel = makeFilledHetznerViewModel()

		_ = save(viewModel)

		XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
		XCTAssertEqual(firstCredential, storedCredentials["plain-1"])
		XCTAssertEqual(secondCredential, storedCredentials["plain-2"])
	}

	func testPresetLoginAddsAccountWhenCandidateCredentialIsUnreadable() throws {
		let readableCredential = storedHetznerCredential(identifier: "plain-1")
		try storeAccount("plain-1", type: .custom, credential: readableCredential)
		try accountManager.saveNewAccount(CloudProviderAccount(accountUID: "plain-2", cloudProviderType: .s3(type: .custom)))
		let viewModel = makeFilledHetznerViewModel()

		_ = save(viewModel)

		XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
		XCTAssertEqual(readableCredential, storedCredentials["plain-1"])
	}

	func testPresetLoginMatchesOnVerifiedCredential() throws {
		credentialVerifierMock.verifyCredentialClosure = { credential in
			S3Credential(accessKey: credential.accessKey, secretKey: credential.secretKey, url: URL(string: "https://s3.eu-west-1.amazonaws.com")!, bucket: credential.bucket, region: "eu-west-1", forcePathStyle: credential.forcePathStyle, identifier: credential.identifier)
		}
		let storedCredential = try S3Credential(accessKey: defaultAccessKey, secretKey: "old-secret", url: XCTUnwrap(URL(string: "https://s3.eu-west-1.amazonaws.com")), bucket: defaultExistingBucket, region: "eu-west-1", identifier: "plain-1")
		try storeAccount("plain-1", type: .custom, credential: storedCredential)
		let viewModel = makeViewModel(type: .amazonS3)
		fillCredentialFields(of: viewModel)
		viewModel.choice = .listed("us-east-1")

		_ = save(viewModel)

		XCTAssertEqual("https://s3.us-east-1.amazonaws.com", credentialVerifierMock.verifyCredentialReceivedCredential?.url.absoluteString)
		XCTAssertEqual("plain-1", savedIdentifier())
	}

	func testPresetLoginThatHoldsOtherVaultsAddsAccount() throws {
		let storedCredential = storedHetznerCredential(identifier: "hetzner-1")
		try storeAccount("hetzner-1", type: .hetzner, credential: storedCredential)
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderClosure = { _, _ in throw CloudProviderAccountError.loginHoldsOtherVaults }
		let viewModel = makeFilledHetznerViewModel()

		_ = save(viewModel)

		XCTAssertEqual(["hetzner-1"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
		XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
		XCTAssertEqual(storedCredential, storedCredentials["hetzner-1"])
		XCTAssertEqual([viewModel.credentialIdentifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testFailedVaultCheckOfPresetLoginSavesNothing() throws {
		try storeAccount("hetzner-1", type: .hetzner, credential: storedHetznerCredential(identifier: "hetzner-1"))
		for (checkError, shownError) in [(CloudProviderError.noInternetConnection, S3AuthenticationError.serverUnreachable), (CloudProviderAccountError.vaultsUnreadable, CloudProviderAccountError.vaultsUnreadable)] as [(Error, Error)] {
			vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderClosure = { _, _ in throw checkError }

			XCTAssertEqual(.error(shownError), save(makeFilledHetznerViewModel()))

			XCTAssertFalse(credentialManagerMock.saveCredentialDisplayNameCalled)
			XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
		}
	}

	func testEditedLoginThatHoldsOtherVaultsIsRefused() {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderClosure = { _, _ in throw CloudProviderAccountError.loginHoldsOtherVaults }

		XCTAssertEqual(.error(CloudProviderAccountError.loginHoldsOtherVaults), save(makeViewModel(type: .custom, credential: .stub)))

		XCTAssertEqual([S3Credential.stub.identifier], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
		XCTAssertFalse(credentialManagerMock.saveCredentialDisplayNameCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testPresetLoginWithChangedVaultsAddsAccountWithoutAQuestion() throws {
		let storedCredential = storedHetznerCredential(identifier: "hetzner-1")
		try storeAccount("hetzner-1", type: .hetzner, credential: storedCredential)
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work"]
		let viewModel = makeFilledHetznerViewModel()
		viewModel.askAboutChangedVaults = { _ in
			XCTFail("Asked although the login gets an account of its own")
			return true
		}

		_ = save(viewModel)

		XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
		XCTAssertEqual(storedCredential, storedCredentials["hetzner-1"])
		XCTAssertEqual([viewModel.credentialIdentifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testEditedAndRepairedLoginWithChangedVaultsIsSavedOnlyIfTheUserAgrees() {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue = ["Work", "Family"]
		for viewModel in [makeViewModel(type: .custom, credential: .stub), makeRepairViewModel(type: .custom)] {
			fillCredentialFields(of: viewModel)
			viewModel.endpoint = defaultEndpoint
			viewModel.region = defaultRegion
			credentialManagerMock.saveCredentialDisplayNameCallsCount = 0
			cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations = []
			for agrees in [false, true] {
				viewModel.askAboutChangedVaults = {
					XCTAssertEqual(["Work", "Family"], $0)
					return agrees
				}

				let finalState = save(viewModel)

				if agrees {
					XCTAssertEqual(storedCredentials[viewModel.credentialIdentifier].map { .loggedIn($0) }, finalState)
					XCTAssertEqual(1, credentialManagerMock.saveCredentialDisplayNameCallsCount)
					XCTAssertEqual([viewModel.credentialIdentifier], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
				} else {
					XCTAssertEqual(.notLoggedIn, finalState)
					XCTAssertEqual(defaultSecretKey, viewModel.secretKey)
					XCTAssertEqual(0, credentialManagerMock.saveCredentialDisplayNameCallsCount)
					XCTAssert(cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations.isEmpty)
				}
			}
		}
	}

	func testPresetLoginNeverReusesAccountOfAnotherPreset() throws {
		let storedCredential = storedHetznerCredential(identifier: "hetzner-1")
		try storeAccount("hetzner-1", type: .hetzner, credential: storedCredential)
		let viewModel = makeViewModel(type: .minIO)
		fillCredentialFields(of: viewModel)
		viewModel.server = "https://fsn1.your-objectstorage.com"
		viewModel.choice = .other
		viewModel.otherChoice = "fsn1"

		_ = save(viewModel)

		XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
		XCTAssertEqual(storedCredential, storedCredentials["hetzner-1"])
	}

	func testEditingPresetAccountNeverReusesMatchingAccount() throws {
		let plainCredential = storedHetznerCredential(identifier: "plain-1")
		try storeAccount("plain-1", type: .custom, credential: plainCredential)
		let editedCredential = storedHetznerCredential(identifier: "hetzner-1", accessKey: "old-access-key")
		try storeAccount("hetzner-1", type: .hetzner, credential: editedCredential)
		let viewModel = makeViewModel(type: .hetzner, credential: editedCredential)
		viewModel.accessKey = defaultAccessKey

		_ = save(viewModel)

		XCTAssertEqual("hetzner-1", savedIdentifier())
		XCTAssertEqual(plainCredential, storedCredentials["plain-1"])
	}

	func testPlainLoginNeverReusesMatchingAccount() throws {
		try storeAccount("plain-1", type: .custom, credential: storedHetznerCredential(identifier: "plain-1"))
		let viewModel = makeViewModel(type: .custom)
		fillCredentialFields(of: viewModel)
		viewModel.endpoint = "https://fsn1.your-objectstorage.com"
		viewModel.region = "fsn1"

		_ = save(viewModel)

		XCTAssertEqual(viewModel.credentialIdentifier, savedIdentifier())
		XCTAssertFalse(credentialManagerMock.getCredentialWithCalled)
	}

	// MARK: - Repair

	func testRepairPresetComposesEndpointAndKeepsAccountUID() throws {
		let plainCredential = storedHetznerCredential(identifier: "plain-1")
		try storeAccount("plain-1", type: .custom, credential: plainCredential)
		let viewModel = makeRepairViewModel(type: .hetzner)
		XCTAssertEqual(existingDisplayName, viewModel.displayName)
		XCTAssert(viewModel.showsChoiceField)
		XCTAssertFalse(viewModel.showsEndpointFields)
		viewModel.accessKey = defaultAccessKey
		viewModel.secretKey = "new-secret"
		viewModel.existingBucket = defaultExistingBucket
		viewModel.choice = .listed("fsn1")

		let finalState = save(viewModel)

		let verifiedCredential = try XCTUnwrap(credentialVerifierMock.verifyCredentialReceivedCredential)
		XCTAssertEqual("https://fsn1.your-objectstorage.com", verifiedCredential.url.absoluteString)
		XCTAssertEqual("repaired-account", verifiedCredential.identifier)
		XCTAssertEqual(.loggedIn(verifiedCredential), finalState)
		XCTAssertEqual("repaired-account", savedIdentifier())
		XCTAssertEqual(existingDisplayName, credentialManagerMock.saveCredentialDisplayNameReceivedArguments?.displayName)
		XCTAssertFalse(credentialManagerMock.getCredentialWithCalled)
		XCTAssertEqual(plainCredential, storedCredentials["plain-1"])
		XCTAssertEqual(["repaired-account"], vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.map(\.accountUID))
		XCTAssertEqual(["repaired-account"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations)
	}

	func testRepairCustomAccountShowsFullForm() {
		let viewModel = makeRepairViewModel(type: .custom)

		XCTAssertTrue(viewModel.showsEndpointFields)
		XCTAssertTrue(viewModel.showsPathStyleSwitch)
		XCTAssertEqual("https://", viewModel.endpoint)
		XCTAssert(viewModel.accessKey.isEmpty)
	}

	func testRepairRefusedByVaultCheckSavesNothing() {
		vaultManagerMock.checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError = CloudProviderAccountError.loginHoldsOtherVaults
		let viewModel = makeRepairViewModel(type: .custom)
		fillCredentialFields(of: viewModel)
		viewModel.endpoint = defaultEndpoint
		viewModel.region = defaultRegion

		let finalState = save(viewModel)

		XCTAssertEqual(.error(CloudProviderAccountError.loginHoldsOtherVaults), finalState)
		XCTAssertFalse(credentialManagerMock.saveCredentialDisplayNameCalled)
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	func testEditFormStartsRepairOrEdit() throws {
		let coordinator = ServerLoginCoordinator<S3Credential>(navigationController: UINavigationController()) { _ in UIViewController() }
		let repairForm = coordinator.makeEditForm(for: nil, ofAccountWithUID: "repaired-account", displayName: existingDisplayName, type: .hetzner)
		let repairViewController = try XCTUnwrap(repairForm as? S3AuthenticationViewController)
		XCTAssertIdentical(coordinator, repairViewController.coordinator)
		let repairViewModel = repairViewController.viewModel
		XCTAssertEqual("repaired-account", repairViewModel.credentialIdentifier)
		XCTAssertEqual(existingDisplayName, repairViewModel.displayName)
		XCTAssert(repairViewModel.accessKey.isEmpty)
		XCTAssert(repairViewModel.showsChoiceField)

		let editForm = coordinator.makeEditForm(for: .stub, ofAccountWithUID: S3Credential.stub.identifier, displayName: existingDisplayName, type: .hetzner)
		let editViewModel = try XCTUnwrap(editForm as? S3AuthenticationViewController).viewModel
		XCTAssertEqual(S3Credential.stub.identifier, editViewModel.credentialIdentifier)
		XCTAssertEqual(S3Credential.stub.accessKey, editViewModel.accessKey)
		XCTAssert(editViewModel.showsEndpointFields)
	}

	private func makeRepairViewModel(type: S3Type) -> S3AuthenticationViewModel {
		S3AuthenticationViewModel(repairingAccountWithUID: "repaired-account", type: type, displayName: existingDisplayName, verifier: credentialVerifierMock, credentialManager: credentialManagerMock, accountManager: accountManager, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
	}

	private func makeViewModel(type: S3Type, credential: S3Credential? = nil) -> S3AuthenticationViewModel {
		S3AuthenticationViewModel(type: type, displayName: credential == nil ? "" : existingDisplayName, credential: credential, verifier: credentialVerifierMock, credentialManager: credentialManagerMock, accountManager: accountManager, cloudProviderUpdating: cloudProviderUpdatingMock, vaultManager: vaultManagerMock)
	}

	private func makeFilledHetznerViewModel() -> S3AuthenticationViewModel {
		let viewModel = makeViewModel(type: .hetzner)
		fillCredentialFields(of: viewModel)
		viewModel.secretKey = "new-secret"
		viewModel.choice = .listed("fsn1")
		return viewModel
	}

	private func fillCredentialFields(of viewModel: S3AuthenticationViewModel) {
		viewModel.displayName = defaultDisplayName
		viewModel.accessKey = defaultAccessKey
		viewModel.secretKey = defaultSecretKey
		viewModel.existingBucket = defaultExistingBucket
	}

	private func storedHetznerCredential(identifier: String, endpoint: String = "https://fsn1.your-objectstorage.com", bucket: String? = nil, region: String = "fsn1", accessKey: String? = nil) -> S3Credential {
		S3Credential(accessKey: accessKey ?? defaultAccessKey, secretKey: "old-secret", url: URL(string: endpoint)!, bucket: bucket ?? defaultExistingBucket, region: region, identifier: identifier)
	}

	private func storeAccount(_ identifier: String, type: S3Type, credential: S3Credential) throws {
		try accountManager.saveNewAccount(CloudProviderAccount(accountUID: identifier, cloudProviderType: .s3(type: type)))
		storedCredentials[identifier] = credential
	}

	private func save(_ viewModel: S3AuthenticationViewModel) -> S3LoginState? {
		let recorder = viewModel.$loginState.recordNext(3)
		viewModel.saveS3Credential()
		wait(for: recorder)
		return recorder.getElements().last
	}

	private func savedIdentifier() -> String? {
		credentialManagerMock.saveCredentialDisplayNameReceivedArguments?.credential.identifier
	}

	private func prepareViewModelWithDefaultValues() {
		viewModel.displayName = defaultDisplayName
		viewModel.accessKey = defaultAccessKey
		viewModel.secretKey = defaultSecretKey
		viewModel.existingBucket = defaultExistingBucket
		viewModel.endpoint = defaultEndpoint
		viewModel.region = defaultRegion
	}
}

private extension S3Credential {
	static let stub = S3Credential(accessKey: "access-key-123", secretKey: "secret-key-345", url: URL(string: "https://example.com")!, bucket: "exampleBucket", region: "customRegion", identifier: "Foo-12345")
}

extension S3LoginState: @MainActor Equatable {
	public static func == (lhs: S3LoginState, rhs: S3LoginState) -> Bool {
		switch (lhs, rhs) {
		case (.notLoggedIn, .notLoggedIn):
			return true
		case (.verifyingCredentials, .verifyingCredentials):
			return true
		case let (.loggedIn(lhsCredential), .loggedIn(rhsCredential)):
			return lhsCredential == rhsCredential
		case let (.error(lhsError), .error(rhsError)):
			return lhsError as NSError == rhsError as NSError
		default:
			return false
		}
	}
}
