//
//  SFTPAuthenticationViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import Foundation

class SFTPAuthenticationViewModel: ObservableObject {
	enum Method {
		case password, privateKey
	}

	/// What the form empties while it isn't on screen.
	struct Secrets {
		let password: String
		let passphrase: String
		/// The key that the passphrase belongs to.
		let privateKey: String
	}

	private struct TrustedServer {
		let host: String
		let port: UInt16
		let key: SFTPHostKey

		func isServer(of login: SFTPLogin) -> Bool {
			return port == login.port && host.isEqualIgnoringCase(to: login.host)
		}
	}

	private static let maxPrivateKeyLength = 64 * 1024

	@Published var server = ""
	@Published var username = ""
	@Published var method = Method.password
	@Published var password = ""
	/// The content of the key's file.
	@Published private(set) var privateKey = ""
	@Published var passphrase = ""
	@Published var startFolder = ""
	/// The line for the server, if the key was created here.
	@Published private(set) var publicKey: String?
	@Published var loginState = SFTPLoginState.notLoggedIn

	lazy var saveDisabled: AnyPublisher<Bool, Never> = $server.combineLatest($username, $method, $password.combineLatest($privateKey))
		.map { server, username, method, secrets in
			!Self.isComplete(server: server, username: username, method: method, password: secrets.0, privateKey: secrets.1)
		}.eraseToAnyPublisher()

	var askAboutChangedVaults: ChangedVaultsQuestion = { _ in false }

	let credentialIdentifier: String
	private let verifier: SFTPCredentialVerifierType
	private let credentialManager: any ServerCredentialManaging<SFTPCredential>
	private let credentialSaver: ServerCredentialSaver<SFTPCredential>
	private var trustedServer: TrustedServer?
	private var keyChoiceCount = 0

	private var isReadyToSave: Bool {
		Self.isComplete(server: server, username: username, method: method, password: password, privateKey: privateKey)
	}

	convenience init(verifier: SFTPCredentialVerifierType = SFTPCredentialVerifier.shared,
	                 credentialManager: any ServerCredentialManaging<SFTPCredential> = ServerCredentialManager<SFTPCredential>.shared,
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	                 vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(mode: .adding, credentialIdentifier: UUID().uuidString, vaultManager: vaultManager, verifier: verifier, credentialManager: credentialManager, cloudProviderUpdating: cloudProviderUpdating)
	}

	convenience init(credential: SFTPCredential,
	                 verifier: SFTPCredentialVerifierType = SFTPCredentialVerifier.shared,
	                 credentialManager: any ServerCredentialManaging<SFTPCredential> = ServerCredentialManager<SFTPCredential>.shared,
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	                 vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(mode: .editing, credentialIdentifier: credential.identifier, vaultManager: vaultManager, verifier: verifier, credentialManager: credentialManager, cloudProviderUpdating: cloudProviderUpdating)
		self.server = ServerEndpoint.address(host: credential.host, port: credential.port, defaultPort: SFTPLogin.defaultPort)
		self.username = credential.username
		self.startFolder = credential.basePath?.path ?? ""
		self.trustedServer = TrustedServer(host: credential.host, port: credential.port, key: credential.hostKey)
		switch credential.authentication {
		case let .password(password):
			self.password = password
		case let .privateKey(privateKey, passphrase):
			self.method = .privateKey
			self.privateKey = privateKey
			self.passphrase = passphrase ?? ""
		}
	}

	/// Stores the entered credential under the UID of an account whose credential is missing, so its vaults stay.
	convenience init(repairingAccountWithUID accountUID: String,
	                 verifier: SFTPCredentialVerifierType = SFTPCredentialVerifier.shared,
	                 credentialManager: any ServerCredentialManaging<SFTPCredential> = ServerCredentialManager<SFTPCredential>.shared,
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	                 vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(mode: .repairing, credentialIdentifier: accountUID, vaultManager: vaultManager, verifier: verifier, credentialManager: credentialManager, cloudProviderUpdating: cloudProviderUpdating)
	}

	private init(mode: CredentialEditorMode, credentialIdentifier: String, vaultManager: VaultManager, verifier: SFTPCredentialVerifierType, credentialManager: any ServerCredentialManaging<SFTPCredential>, cloudProviderUpdating: CloudProviderUpdating) {
		self.credentialIdentifier = credentialIdentifier
		self.verifier = verifier
		self.credentialManager = credentialManager
		self.credentialSaver = ServerCredentialSaver(mode: mode, credentialManager: credentialManager, vaultManager: vaultManager, cloudProviderUpdating: cloudProviderUpdating)
	}

	// MARK: - Private Key

	func createPrivateKey() {
		let keyPair = SSHKeyPair()
		setPrivateKey(keyPair.privateKey, publicKey: keyPair.publicKey)
	}

	func pastePrivateKey(_ text: String) {
		keyChoiceCount += 1
		guard !text.isEmpty, text.utf8.count <= Self.maxPrivateKeyLength else {
			loginState = .error(SFTPError.privateKeyUnreadable)
			return
		}
		setPrivateKey(text, publicKey: nil)
	}

	func importPrivateKey(_ result: Result<URL, Error>) async {
		let url: URL
		do {
			url = try result.get()
		} catch CocoaError.userCancelled {
			return
		} catch {
			keyChoiceCount += 1
			loginState = .error(error)
			return
		}
		keyChoiceCount += 1
		let choice = keyChoiceCount
		let content: Result<String, Error>
		do {
			content = try await .success(Self.readPrivateKey(at: url))
		} catch {
			content = .failure(error)
		}
		// Reading can take a while if the file has to be downloaded first.
		guard choice == keyChoiceCount else {
			return
		}
		switch content {
		case let .success(importedKey):
			pastePrivateKey(importedKey)
		case let .failure(error):
			loginState = .error(error)
		}
	}

	func removePrivateKey() {
		setPrivateKey("", publicKey: nil)
	}

	private func setPrivateKey(_ privateKey: String, publicKey: String?) {
		keyChoiceCount += 1
		self.privateKey = privateKey
		self.publicKey = publicKey
		passphrase = ""
	}

	/// Reads the file in place, so that no copy of the key stays on the device.
	@concurrent
	private nonisolated static func readPrivateKey(at url: URL) async throws -> String {
		let stopsAccess = url.startAccessingSecurityScopedResource()
		defer {
			if stopsAccess {
				url.stopAccessingSecurityScopedResource()
			}
		}
		var coordinatorError: NSError?
		var content = Result<Data?, Error>.success(nil)
		NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinatorError) { url in
			content = Result {
				let file = try FileHandle(forReadingFrom: url)
				defer { try? file.close() }
				return try file.read(upToCount: maxPrivateKeyLength + 1)
			}
		}
		if let coordinatorError {
			throw coordinatorError
		}
		guard let data = try content.get(), let text = String(data: data, encoding: .utf8) else {
			throw SFTPError.privateKeyUnreadable
		}
		return text
	}

	// MARK: - Secrets

	/// The private key stays, because the field of the passphrase would otherwise disappear with the passphrase still in it, which iOS then offers to save.
	func takeSecrets() -> Secrets {
		defer {
			password = ""
			passphrase = ""
		}
		return Secrets(password: password, passphrase: passphrase, privateKey: privateKey)
	}

	func restoreSecrets(_ secrets: Secrets) {
		password = secrets.password
		// Another key can have been chosen while the form was covered.
		if privateKey == secrets.privateKey {
			passphrase = secrets.passphrase
		}
	}

	// MARK: - Login

	func logInIfReady() {
		if isReadyToSave {
			logIn()
		}
	}

	/// The login is sent only to a server whose key the user trusts.
	func logIn() {
		let authentication: SFTPAuthentication
		switch method {
		case .password:
			authentication = .password(password)
		case .privateKey:
			authentication = .privateKey(privateKey, passphrase: passphrase.isEmpty ? nil : passphrase)
		}
		guard let login = SFTPLogin(server: server, username: username, authentication: authentication, startFolder: startFolder) else {
			loginState = .error(ServerAuthenticationError.invalidServerAddress)
			return
		}
		loginState = .authenticating
		let loginRejection = method == .privateKey ? ServerAuthenticationError.privateKeyRejected : .invalidCredentials
		Task {
			do {
				guard let hostKey = try await trustedKey(for: login),
				      let credential = try await verify(login.credential(hostKey: hostKey, identifier: credentialIdentifier)),
				      let savedCredential = try await save(credential) else {
					loginState = .notLoggedIn
					return
				}
				loginState = .loggedIn(savedCredential)
			} catch {
				loginState = .error(ServerAuthenticationError.convert(error, loginRejection: loginRejection))
			}
		}
	}

	/// Returns `nil` if the user doesn't trust the server.
	private func trustedKey(for login: SFTPLogin) async throws -> SFTPHostKey? {
		if let trustedServer, trustedServer.isServer(of: login) {
			return trustedServer.key
		}
		// A server that an account uses already isn't a new one, so another key needs the warning.
		let knownKeys = try credentialManager.getAllCredentials().filter { $0.isLogin(at: login.host, port: login.port) }.map(\.hostKey)
		let presentedKey = try await verifier.fetchHostKey(host: login.host, port: login.port)
		if let knownKey = knownKeys.first, !knownKeys.contains(presentedKey) {
			// The server can hold keys of several types, so only a login that insists on this one tells whether it is gone.
			return knownKey
		}
		if knownKeys.isEmpty {
			guard await ask(ServerKeyQuestion(presentedKey: presentedKey)) else {
				return nil
			}
		}
		trustedServer = TrustedServer(host: login.host, port: login.port, key: presentedKey)
		return presentedKey
	}

	/// Returns the credential with the key that the user trusts by now, or `nil` if they don't trust a changed one.
	private func verify(_ credential: SFTPCredential) async throws -> SFTPCredential? {
		do {
			try await verifier.verifyCredential(credential)
			return credential
		} catch SFTPError.hostKeyMismatch {
			switch try await ServerKeyCheck(verifier: verifier, ask: ask).run(for: credential, keyWasRefused: true) {
			case .keyIsUnchanged:
				throw SFTPError.hostKeyMismatch
			case .declined:
				return nil
			case let .trusted(updatedCredential):
				trustedServer = TrustedServer(host: updatedCredential.host, port: updatedCredential.port, key: updatedCredential.hostKey)
				try await verifier.verifyCredential(updatedCredential)
				return updatedCredential
			}
		}
	}

	private func ask(_ question: ServerKeyQuestion) async -> Bool {
		let isTrusted = await withCheckedContinuation { continuation in
			loginState = .askingForTrust(question) { continuation.resume(returning: $0) }
		}
		if isTrusted {
			loginState = .authenticating
		}
		return isTrusted
	}

	/// Returns `nil` if the user doesn't want to save the login.
	private func save(_ credential: SFTPCredential) async throws -> SFTPCredential? {
		return try await credentialSaver.save(credential, askAboutChangedVaults: askAboutChangedVaults) { try SFTPCloudProvider(credential: credential) }
	}

	private static func isComplete(server: String, username: String, method: Method, password: String, privateKey: String) -> Bool {
		let secret = method == .password ? password : privateKey
		return !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !username.isEmpty && !secret.isEmpty
	}
}

enum SFTPLoginState {
	case error(Error)
	case authenticating
	/// The login goes on once the closure got the answer. It has to be called once.
	case askingForTrust(ServerKeyQuestion, answer: (Bool) -> Void)
	case loggedIn(SFTPCredential)
	case notLoggedIn
}
