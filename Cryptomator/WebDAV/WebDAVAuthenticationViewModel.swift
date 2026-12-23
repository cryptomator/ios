//
//  WebDAVAuthenticationViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 07.04.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

enum WebDAVAuthenticationError: Error {
	case invalidInput
	case untrustedCertificate(certificate: TLSCertificate, url: URL)
	case httpConnection
	case invalidServerAddress
	case invalidSpaceID
	case credentialBelongsToAnotherAccount
	case notWebDAVFolder
}

extension WebDAVAuthenticationError: LocalizedError {
	var errorDescription: String? {
		switch self {
		case .invalidInput, .untrustedCertificate, .httpConnection:
			return nil
		case .invalidServerAddress:
			return LocalizedString.getValue("webDAVAuthentication.error.invalidServerAddress")
		case .invalidSpaceID:
			return LocalizedString.getValue("webDAVAuthentication.error.invalidSpaceID")
		case .credentialBelongsToAnotherAccount:
			return LocalizedString.getValue("webDAVAuthentication.error.credentialBelongsToAnotherAccount")
		case .notWebDAVFolder:
			return LocalizedString.getValue("webDAVAuthentication.error.notWebDAVFolder")
		}
	}
}

class WebDAVAuthenticationViewModel: ObservableObject {
	@Published var url: String {
		willSet {
			if url != newValue {
				allowedCertificate = nil
			}
		}
	}

	@Published var server = "" {
		willSet {
			if server != newValue {
				allowedCertificate = nil
			}
		}
	}

	@Published var spaceID = "" {
		willSet {
			if spaceID != newValue {
				allowedCertificate = nil
			}
		}
	}

	@Published var variant: WebDAVVariant? {
		willSet {
			if variant != newValue {
				allowedCertificate = nil
			}
		}
	}

	@Published var username: String
	@Published var password: String
	@Published var state: State = .initial

	lazy var saveButtonIsEnabled: AnyPublisher<Bool, Never> = $url.combineLatest($username, $password).combineLatest($server, $spaceID, $variant).map { [type, composesURL] credentialInput, server, spaceID, variant in
		let (url, username, password) = credentialInput
		let hasEndpoint: Bool
		if composesURL {
			let hasServer = !type.requiresServer || !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			let hasSpaceID = !type.requiresSpaceID || !spaceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			let hasVariant = type.variants.isEmpty || variant != nil
			hasEndpoint = hasServer && hasSpaceID && hasVariant
		} else {
			hasEndpoint = URL(string: url) != nil
		}
		return hasEndpoint && !username.isEmpty && !password.isEmpty
	}.eraseToAnyPublisher()

	var showUntrustedCertificateError: Bool {
		get {
			switch state {
			case .untrustedCertificate:
				return true
			default:
				return false
			}
		}
		set {
			if !newValue {
				state = .initial
			}
		}
	}

	var showAllowInsecureConnectionAlert: Bool {
		get {
			if case State.insecureConnectionNotAllowed = state {
				return true
			} else {
				return false
			}
		}
		set {
			if !newValue {
				state = .initial
			}
		}
	}

	var title: String {
		type.displayName
	}

	var hint: String? {
		type.hintKey.map { LocalizedString.getValue($0) }
	}

	var showsServerField: Bool {
		composesURL && type.requiresServer
	}

	var showsSpaceIDField: Bool {
		composesURL && type.requiresSpaceID
	}

	var showsURLField: Bool {
		!composesURL
	}

	var variants: [WebDAVVariant] {
		composesURL ? type.variants : []
	}

	var verifyCredential: @Sendable (WebDAVCredential) async throws -> Void = WebDAVAuthenticator.verifyCredential(_:)
	var detectServerProduct: @Sendable (URL, Data?) async -> (base: URL, type: WebDAVType)? = { await WebDAVServerProductDetector().detect(at: $0, allowedCertificate: $1) }

	let type: WebDAVType
	private var allowedCertificate: Data?
	private var allowHTTPConnection: Bool

	private let mode: CredentialEditorMode
	private let credentialManager: WebDAVCredentialManaging
	private let validationHelper: TLSCertificateValidationHelping
	let identifier: String
	private let cloudProviderUpdating: CloudProviderUpdating

	/// Editing an account always edits its full URL, even for a preset.
	private var composesURL: Bool {
		type != .custom && !mode.isEditing
	}

	convenience init(type: WebDAVType = .custom,
	                 credentialManager: WebDAVCredentialManaging = WebDAVCredentialManager.shared,
	                 validationHelper: TLSCertificateValidationHelping = TLSCertificateValidationHelper(),
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared) {
		self.init(type: type,
		          mode: .adding,
		          url: "https://",
		          username: "",
		          password: "",
		          allowedCertificate: nil,
		          allowHTTPConnection: false,
		          identifier: UUID().uuidString,
		          credentialManager: credentialManager,
		          validationHelper: validationHelper,
		          cloudProviderUpdating: cloudProviderUpdating)
	}

	/// Stores the entered credential under the UID of an account whose credential is missing, so its vaults stay.
	convenience init(repairingAccountWithUID accountUID: String,
	                 type: WebDAVType = .custom,
	                 credentialManager: WebDAVCredentialManaging = WebDAVCredentialManager.shared,
	                 validationHelper: TLSCertificateValidationHelping = TLSCertificateValidationHelper(),
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	                 vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(type: type,
		          mode: .repairing(vaultManager: vaultManager),
		          url: "https://",
		          username: "",
		          password: "",
		          allowedCertificate: nil,
		          allowHTTPConnection: false,
		          identifier: accountUID,
		          credentialManager: credentialManager,
		          validationHelper: validationHelper,
		          cloudProviderUpdating: cloudProviderUpdating)
	}

	convenience init(credential: WebDAVCredential,
	                 type: WebDAVType = .custom,
	                 credentialManager: WebDAVCredentialManaging = WebDAVCredentialManager.shared,
	                 validationHelper: TLSCertificateValidationHelping = TLSCertificateValidationHelper(),
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared) {
		let components = URLComponents(url: credential.baseURL, resolvingAgainstBaseURL: false)
		let allowHttpConnection = components?.scheme?.lowercased() == "http"
		self.init(type: type,
		          mode: .editing,
		          url: credential.baseURL.absoluteString,
		          username: credential.username,
		          password: credential.password,
		          allowedCertificate: credential.allowedCertificate,
		          allowHTTPConnection: allowHttpConnection,
		          identifier: credential.identifier,
		          credentialManager: credentialManager,
		          validationHelper: validationHelper,
		          cloudProviderUpdating: cloudProviderUpdating)
	}

	private init(type: WebDAVType,
	             mode: CredentialEditorMode,
	             url: String,
	             username: String,
	             password: String,
	             allowedCertificate: Data?,
	             allowHTTPConnection: Bool,
	             identifier: String,
	             credentialManager: WebDAVCredentialManaging,
	             validationHelper: TLSCertificateValidationHelping,
	             cloudProviderUpdating: CloudProviderUpdating) {
		self.type = type
		self.mode = mode
		self.url = url
		self.username = username
		self.password = password
		self.allowedCertificate = allowedCertificate
		self.allowHTTPConnection = allowHTTPConnection
		self.identifier = identifier
		self.credentialManager = credentialManager
		self.validationHelper = validationHelper
		self.cloudProviderUpdating = cloudProviderUpdating
	}

	func saveAccount() {
		saveAccount(detectsWrongPath: type == .custom && !mode.isEditing)
	}

	private func saveAccount(detectsWrongPath: Bool) {
		guard let credential = createWebDAVCredentialFromInput() else {
			return
		}
		state = .authenticating
		Task {
			do {
				let savedCredential = try await addAccount(credential: credential)
				state = .authenticated(savedCredential)
				cloudProviderUpdating.providerShouldUpdate(with: savedCredential.identifier)
			} catch let WebDAVAuthenticationError.untrustedCertificate(certificate, url) {
				state = .untrustedCertificate(certificate: certificate, url: url)
			} catch WebDAVError.httpError(statusCode: 405) where detectsWrongPath {
				state = await wrongPathState(for: credential)
			} catch {
				state = .error(error)
			}
		}
	}

	func saveAccountWithCertificate() {
		allowCertificate()
		saveAccount()
	}

	func allowCertificate() {
		guard case State.untrustedCertificate(certificate: let certificate, url: _) = state else {
			return
		}
		allowedCertificate = certificate.data
	}

	func saveAccountWithTransformedURL() {
		do {
			try transformURLToHTTPS()
		} catch {
			state = .error(error)
			return
		}
		saveAccount()
	}

	func saveAccountWithInsecureConnection() {
		allowHTTPConnection = true
		saveAccount()
	}

	/// Saves with the suggested URL without detecting the server again, so a retry that fails as well shows its error.
	func saveAccountWithSuggestedURL() {
		guard case let State.wrongWebDAVPath(suggestedURL: suggestedURL, productName: _) = state else {
			return
		}
		// The suggestion keeps the entered scheme, host and port, so a certificate accepted for the entered address still applies.
		let acceptedCertificate = allowedCertificate
		url = suggestedURL.absoluteString
		allowedCertificate = acceptedCertificate
		saveAccount(detectsWrongPath: false)
	}

	private func createWebDAVCredentialFromInput() -> WebDAVCredential? {
		let baseURL: URL
		if composesURL {
			do {
				baseURL = try type.composeURL(server: server, spaceID: spaceID, variant: variant)
			} catch {
				state = .error(error)
				return nil
			}
		} else {
			guard let enteredURL = URL(string: url) else {
				state = .error(WebDAVAuthenticationError.invalidInput)
				return nil
			}
			var components = URLComponents(url: enteredURL, resolvingAgainstBaseURL: false)
			components?.lowercaseScheme()
			// Adding and repairing drop the query and the fragment, because a base URL ending in `?x=/` or `#/` resolves vault paths under its parent folder. Editing keeps them, because cloud-access-swift resolves the account's existing vault paths against the stored URL.
			if !mode.isEditing {
				components?.query = nil
				components?.fragment = nil
			}
			baseURL = components?.url ?? enteredURL
		}
		if !allowHTTPConnection, baseURL.scheme?.lowercased() == "http" {
			state = .insecureConnectionNotAllowed
			return nil
		}
		guard !username.isEmpty, !password.isEmpty else {
			state = .error(WebDAVAuthenticationError.invalidInput)
			return nil
		}
		return WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: allowedCertificate, identifier: identifier)
	}

	private func addAccount(credential: WebDAVCredential) async throws -> WebDAVCredential {
		do {
			if credential.baseURL.scheme?.lowercased() != "http" {
				try await checkTLSCertificate(for: credential.baseURL, allowedCertificate: credential.allowedCertificate)
			}
			try await verifyCredential(credential)
			if case let .repairing(vaultManager) = mode {
				try await checkRepairTarget(credential: credential, vaultManager: vaultManager)
			}
			try credentialManager.saveCredentialToKeychain(credential)
			return credential
		} catch let WebDAVAuthenticatorKeychainError.credentialDuplicate(identifier) {
			guard case .adding = mode else {
				throw WebDAVAuthenticationError.credentialBelongsToAnotherAccount
			}
			let updatedCredential = WebDAVCredential(baseURL: credential.baseURL,
			                                         username: credential.username,
			                                         password: credential.password,
			                                         allowedCertificate: credential.allowedCertificate,
			                                         identifier: identifier)
			try credentialManager.saveCredentialToKeychain(updatedCredential)
			return updatedCredential
		}
	}

	private func checkRepairTarget(credential: WebDAVCredential, vaultManager: VaultManager) async throws {
		guard try credentialManager.identifierOfOtherAccount(withSameLoginAs: credential) == nil else {
			throw WebDAVAuthenticationError.credentialBelongsToAnotherAccount
		}
		let provider = try WebDAVCloudProvider(credential: credential)
		try await vaultManager.checkLoginHoldsAccountVaults(accountUID: credential.identifier, provider: provider)
	}

	private func wrongPathState(for failedCredential: WebDAVCredential) async -> State {
		let failedURL = failedCredential.baseURL
		guard let detectedServer = await detectServerProduct(failedURL, failedCredential.allowedCertificate),
		      let suggestedURL = detectedServer.type.composeURL(detectedServerBase: detectedServer.base),
		      WebDAVServerProductDetector.normalizedBase(of: suggestedURL) != WebDAVServerProductDetector.normalizedBase(of: failedURL) else {
			return .error(WebDAVAuthenticationError.notWebDAVFolder)
		}
		return .wrongWebDAVPath(suggestedURL: suggestedURL, productName: detectedServer.type.displayName)
	}

	private func transformURLToHTTPS() throws {
		if composesURL {
			server = try httpsURLString(from: server.trimmingCharacters(in: .whitespacesAndNewlines))
		} else {
			url = try httpsURLString(from: url)
		}
	}

	private func httpsURLString(from urlString: String) throws -> String {
		var components = URLComponents(string: urlString)
		components?.scheme = "https"
		guard let transformedURL = components?.string else {
			throw WebDAVAuthenticationError.invalidInput
		}
		return transformedURL
	}

	private func checkTLSCertificate(for url: URL, allowedCertificate: Data?) async throws {
		guard allowedCertificate == nil else {
			return
		}
		let certificate = try await validationHelper.validate(url: url)
		guard certificate.isTrusted else {
			throw WebDAVAuthenticationError.untrustedCertificate(certificate: certificate, url: url)
		}
	}

	enum State {
		case initial
		case authenticating
		case untrustedCertificate(certificate: TLSCertificate, url: URL)
		case insecureConnectionNotAllowed
		case wrongWebDAVPath(suggestedURL: URL, productName: String)
		case error(Error)
		case authenticated(WebDAVCredential)
	}
}
