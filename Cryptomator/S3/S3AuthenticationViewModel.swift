//
//  S3AuthenticationViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 30.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

enum S3Choice: Hashable {
	case listed(String)
	case other
}

class S3AuthenticationViewModel: ObservableObject {
	@Published var displayName = ""
	@Published var secretKey = ""
	@Published var accessKey = ""
	@Published var existingBucket = ""
	@Published var endpoint = "https://"
	@Published var region = ""
	@Published var server = ""
	@Published var accountID = ""
	@Published var choice: S3Choice?
	@Published var otherChoice = ""
	@Published var forcePathStyle: Bool
	@Published var loginState = S3LoginState.notLoggedIn

	lazy var saveDisabled: AnyPublisher<Bool, Never> = $displayName.combineLatest($accessKey, $secretKey, $existingBucket)
		.combineLatest($endpoint.combineLatest($region, $server, $accountID), $choice.combineLatest($otherChoice))
		.map { [type, composesEndpoint] credentialInput, endpointInput, choiceInput in
			let input = S3FormInput(displayName: credentialInput.0, accessKey: credentialInput.1, secretKey: credentialInput.2, existingBucket: credentialInput.3, endpoint: endpointInput.0, region: endpointInput.1, server: endpointInput.2, accountID: endpointInput.3, choice: choiceInput.0, otherChoice: choiceInput.1)
			return !input.isComplete(for: type, composesEndpoint: composesEndpoint)
		}.eraseToAnyPublisher()

	var title: String {
		type.displayName
	}

	var hint: String? {
		type.hintKey.map { LocalizedString.getValue($0) }
	}

	var showsServerField: Bool {
		composesEndpoint && type.requiresServer
	}

	var showsAccountIDField: Bool {
		composesEndpoint && type.requiresAccountID
	}

	var showsChoiceField: Bool {
		composesEndpoint && !type.choices.isEmpty
	}

	var showsOtherChoiceField: Bool {
		showsChoiceField && choice == .other
	}

	var showsEndpointFields: Bool {
		!composesEndpoint
	}

	var showsPathStyleSwitch: Bool {
		!composesEndpoint
	}

	var choices: [String] {
		showsChoiceField ? type.choices : []
	}

	var choiceLabel: String {
		LocalizedString.getValue(type.choiceIsEndpointName ? "s3Authentication.endpointName" : "s3Authentication.region")
	}

	var otherChoicePlaceholder: String {
		String(format: LocalizedString.getValue("s3Authentication.example"), type.choices.first ?? "")
	}

	var isReadyToSave: Bool {
		currentInput.isComplete(for: type, composesEndpoint: composesEndpoint)
	}

	var askAboutChangedVaults: ChangedVaultsQuestion = { _ in false }

	let type: S3Type
	let verifier: S3CredentialVerifierType
	let credentialManager: S3CredentialManagerType
	let credentialIdentifier: String
	private let mode: CredentialEditorMode
	private let accountManager: CloudProviderAccountManager
	private let cloudProviderUpdating: CloudProviderUpdating
	private let vaultManager: VaultManager

	/// Editing an account always edits its full endpoint and region, even for a preset.
	private var composesEndpoint: Bool {
		type != .custom && !mode.isEditing
	}

	private var currentInput: S3FormInput {
		S3FormInput(displayName: displayName, accessKey: accessKey, secretKey: secretKey, existingBucket: existingBucket, endpoint: endpoint, region: region, server: server, accountID: accountID, choice: choice, otherChoice: otherChoice)
	}

	private var requestedForcePathStyle: Bool? {
		if composesEndpoint {
			return type.forcesPathStyle ? true : nil
		}
		return forcePathStyle ? true : nil
	}

	convenience init(type: S3Type = .custom, displayName: String = "", credential: S3Credential? = nil, verifier: S3CredentialVerifierType = S3CredentialVerifier.shared, credentialManager: S3CredentialManagerType = S3CredentialManager.shared, accountManager: CloudProviderAccountManager = CloudProviderAccountDBManager.shared, cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared, vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(type: type, displayName: displayName, credential: credential, credentialIdentifier: credential?.identifier ?? UUID().uuidString, mode: credential != nil ? .editing : .adding, verifier: verifier, credentialManager: credentialManager, accountManager: accountManager, cloudProviderUpdating: cloudProviderUpdating, vaultManager: vaultManager)
	}

	/// Stores the entered credential under the UID of an account whose credential is missing, so its vaults stay.
	convenience init(repairingAccountWithUID accountUID: String, type: S3Type = .custom, displayName: String = "", verifier: S3CredentialVerifierType = S3CredentialVerifier.shared, credentialManager: S3CredentialManagerType = S3CredentialManager.shared, accountManager: CloudProviderAccountManager = CloudProviderAccountDBManager.shared, cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared, vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(type: type, displayName: displayName, credential: nil, credentialIdentifier: accountUID, mode: .repairing, verifier: verifier, credentialManager: credentialManager, accountManager: accountManager, cloudProviderUpdating: cloudProviderUpdating, vaultManager: vaultManager)
	}

	private init(type: S3Type, displayName: String, credential: S3Credential?, credentialIdentifier: String, mode: CredentialEditorMode, verifier: S3CredentialVerifierType, credentialManager: S3CredentialManagerType, accountManager: CloudProviderAccountManager, cloudProviderUpdating: CloudProviderUpdating, vaultManager: VaultManager) {
		self.type = type
		self.verifier = verifier
		self.credentialManager = credentialManager
		self.accountManager = accountManager
		self.cloudProviderUpdating = cloudProviderUpdating
		self.vaultManager = vaultManager
		self.displayName = displayName
		self.credentialIdentifier = credentialIdentifier
		self.mode = mode
		self.forcePathStyle = credential?.forcePathStyle == true
		if let credential = credential {
			self.secretKey = credential.secretKey
			self.accessKey = credential.accessKey
			self.existingBucket = credential.bucket
			self.endpoint = credential.url.absoluteString
			self.region = credential.region
		}
	}

	func saveS3CredentialIfReady() {
		if isReadyToSave {
			saveS3Credential()
		}
	}

	func saveS3Credential() {
		guard isReadyToSave else {
			loginState = .error(S3AuthenticationError.emptyField)
			return
		}
		let url: URL
		let credentialRegion: String
		if composesEndpoint {
			do {
				(url, credentialRegion) = try type.compose(server: server, accountID: accountID, choice: currentInput.choiceValue)
			} catch {
				loginState = .error(error)
				return
			}
		} else {
			guard let enteredURL = URL(string: endpoint),
			      let scheme = enteredURL.scheme?.lowercased(),
			      scheme == "http" || scheme == "https",
			      let host = enteredURL.host(percentEncoded: false), !host.isEmpty else {
				loginState = .error(S3AuthenticationError.invalidEndpoint)
				return
			}
			url = enteredURL
			credentialRegion = region
		}
		let credential = S3Credential(accessKey: accessKey,
		                              secretKey: secretKey,
		                              url: url,
		                              bucket: existingBucket,
		                              region: credentialRegion,
		                              forcePathStyle: requestedForcePathStyle,
		                              identifier: credentialIdentifier)
		loginState = .verifyingCredentials
		Task {
			do {
				let verifiedCredential = try await verifier.verifyCredential(credential)
				guard let savedCredential = try await credentialToSave(for: verifiedCredential) else {
					loginState = .notLoggedIn
					return
				}
				try credentialManager.save(credential: savedCredential, displayName: displayName)
				cloudProviderUpdating.providerShouldUpdate(with: savedCredential.identifier)
				loginState = .loggedIn(savedCredential)
			} catch {
				handleError(error, bucket: credential.bucket)
			}
		}
	}

	private func handleError(_ error: Error, bucket: String) {
		let convertedError: Error
		if error.isUnauthorizedError {
			convertedError = S3AuthenticationError.invalidCredentials
		} else if error.isNoInternetConnectionError {
			convertedError = S3AuthenticationError.serverUnreachable
		} else if case S3AuthenticatorError.bucketNotFound = error {
			convertedError = S3AuthenticationError.bucketNotFound(bucket)
		} else {
			convertedError = error
		}
		loginState = .error(convertedError)
	}

	/// Returns `nil` if the user doesn't want to save the login.
	private func credentialToSave(for verifiedCredential: S3Credential) async throws -> S3Credential? {
		switch mode {
		case .adding:
			return composesEndpoint ? try await reusingMatchingAccount(verifiedCredential) : verifiedCredential
		case .editing, .repairing:
			let isConfirmed = try await vaultManager.confirmLoginHoldsAccountVaults(accountUID: verifiedCredential.identifier, provider: S3CloudProvider(credential: verifiedCredential), ask: askAboutChangedVaults)
			return isConfirmed ? verifiedCredential : nil
		}
	}

	/// A login gets an account of its own if it finds other vaults than the matching account has, or if those may have changed, because in another network the same address can belong to another server.
	private func reusingMatchingAccount(_ credential: S3Credential) async throws -> S3Credential {
		let matchingIdentifier: String?
		do {
			matchingIdentifier = try matchingAccountIdentifier(for: credential)
		} catch {
			DDLogError("Looking up an S3 account that matches the login failed with error: \(error)")
			matchingIdentifier = nil
		}
		guard let matchingIdentifier else {
			return credential
		}
		let matchingCredential = S3Credential(accessKey: credential.accessKey,
		                                      secretKey: credential.secretKey,
		                                      url: credential.url,
		                                      bucket: credential.bucket,
		                                      region: credential.region,
		                                      forcePathStyle: credential.forcePathStyle,
		                                      identifier: matchingIdentifier)
		let holdsAccountVaults: Bool
		do {
			holdsAccountVaults = try await vaultManager.checkLoginHoldsAccountVaults(accountUID: matchingIdentifier, provider: S3CloudProvider(credential: matchingCredential)).isEmpty
		} catch CloudProviderAccountError.loginHoldsOtherVaults {
			holdsAccountVaults = false
		}
		guard holdsAccountVaults else {
			DDLogInfo("Kept the login of S3 account \(matchingIdentifier), because the entered one finds other or changed vaults")
			return credential
		}
		return matchingCredential
	}

	/**
	 Returns the identifier of the only plain or same-preset S3 account with the same endpoint, bucket, region and access key. Returns nil when several accounts match. It also returns nil when a candidate's credential can't be read, since that candidate might be the one that matches.
	 */
	private func matchingAccountIdentifier(for credential: S3Credential) throws -> String? {
		let candidateIdentifiers = try accountManager.getAllAccountUIDs(for: .s3(type: .custom)) + accountManager.getAllAccountUIDs(for: .s3(type: type))
		let normalizedEndpoint = credential.url.normalizedServerAddress
		var matchingIdentifiers = [String]()
		for identifier in candidateIdentifiers {
			guard let candidate = try? credentialManager.getCredential(with: identifier) else {
				DDLogInfo("Skipped matching the login to an existing S3 account, because the credential of account \(identifier) can't be read")
				return nil
			}
			if candidate.bucket == credential.bucket, candidate.region == credential.region, candidate.accessKey == credential.accessKey,
			   let normalizedEndpoint, candidate.url.normalizedServerAddress == normalizedEndpoint {
				matchingIdentifiers.append(identifier)
			}
		}
		return matchingIdentifiers.count == 1 ? matchingIdentifiers.first : nil
	}
}

private struct S3FormInput {
	let displayName: String
	let accessKey: String
	let secretKey: String
	let existingBucket: String
	let endpoint: String
	let region: String
	let server: String
	let accountID: String
	let choice: S3Choice?
	let otherChoice: String

	var choiceValue: String {
		switch choice {
		case let .listed(value):
			return value
		case .other:
			return otherChoice
		case nil:
			return ""
		}
	}

	func isComplete(for type: S3Type, composesEndpoint: Bool) -> Bool {
		guard !displayName.isEmpty, !accessKey.isEmpty, !secretKey.isEmpty, !existingBucket.isEmpty else {
			return false
		}
		guard composesEndpoint else {
			return !endpoint.isEmpty && !region.isEmpty
		}
		let hasServer = !type.requiresServer || !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		let hasAccountID = !type.requiresAccountID || !accountID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		let hasChoice = type.choices.isEmpty || !choiceValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		return hasServer && hasAccountID && hasChoice
	}
}

enum S3LoginState {
	case error(Error)
	case verifyingCredentials
	case loggedIn(S3Credential)
	case notLoggedIn
}

enum S3AuthenticationError: Error, Equatable {
	case emptyField
	case invalidEndpoint
	case invalidServerAddress
	case invalidAccountID
	case invalidRegion
	case invalidEndpointName
	case invalidCredentials
	case serverUnreachable
	case bucketNotFound(String)
}

extension S3AuthenticationError: LocalizedError {
	var errorDescription: String? {
		switch self {
		case .emptyField:
			return nil
		case .invalidEndpoint:
			return LocalizedString.getValue("s3Authentication.error.invalidEndpoint")
		case .invalidServerAddress:
			return LocalizedString.getValue("s3Authentication.error.invalidServerAddress")
		case .invalidAccountID:
			return LocalizedString.getValue("s3Authentication.error.invalidAccountID")
		case .invalidRegion:
			return LocalizedString.getValue("s3Authentication.error.invalidRegion")
		case .invalidEndpointName:
			return LocalizedString.getValue("s3Authentication.error.invalidEndpointName")
		case .invalidCredentials:
			return LocalizedString.getValue("s3Authentication.error.invalidCredentials")
		case .serverUnreachable:
			return LocalizedString.getValue("s3Authentication.error.serverUnreachable")
		case let .bucketNotFound(bucket):
			return String(format: LocalizedString.getValue("s3Authentication.error.bucketNotFound"), bucket)
		}
	}
}
