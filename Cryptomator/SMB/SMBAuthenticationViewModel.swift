//
//  SMBAuthenticationViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

class SMBAuthenticationViewModel: ObservableObject {
	@Published var server = ""
	@Published var username = ""
	@Published var password = ""
	/// Used only while editing. Adding and repairing pass the chosen share on without storing it here.
	@Published var share = ""
	@Published var loginState = SMBLoginState.notLoggedIn

	lazy var saveDisabled: AnyPublisher<Bool, Never> = $server.combineLatest($username, $password)
		.map { server, username, password in
			!Self.isComplete(server: server, username: username, password: password)
		}.eraseToAnyPublisher()

	var showsShare: Bool {
		mode.isEditing
	}

	/// Used only while editing. The share list asks on its own.
	var askAboutChangedVaults: ChangedVaultsQuestion = { _ in false }

	let credentialIdentifier: String
	private let mode: CredentialEditorMode
	private let verifier: SMBCredentialVerifierType
	private let credentialSaver: ServerCredentialSaver<SMBCredential>

	private var isReadyToSave: Bool {
		Self.isComplete(server: server, username: username, password: password)
	}

	convenience init(verifier: SMBCredentialVerifierType = SMBCredentialVerifier.shared,
	                 credentialManager: any ServerCredentialManaging<SMBCredential> = ServerCredentialManager<SMBCredential>.shared,
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	                 vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(mode: .adding, credentialIdentifier: UUID().uuidString, vaultManager: vaultManager, verifier: verifier, credentialManager: credentialManager, cloudProviderUpdating: cloudProviderUpdating)
	}

	convenience init(credential: SMBCredential,
	                 verifier: SMBCredentialVerifierType = SMBCredentialVerifier.shared,
	                 credentialManager: any ServerCredentialManaging<SMBCredential> = ServerCredentialManager<SMBCredential>.shared,
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	                 vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(mode: .editing, credentialIdentifier: credential.identifier, vaultManager: vaultManager, verifier: verifier, credentialManager: credentialManager, cloudProviderUpdating: cloudProviderUpdating)
		self.server = ServerEndpoint.address(host: credential.host, port: credential.port, defaultPort: SMBLogin.defaultPort)
		self.username = credential.qualifiedUsername
		self.password = credential.password
		self.share = credential.share
	}

	/// Stores the entered credential under the UID of an account whose credential is missing, so its vaults stay.
	convenience init(repairingAccountWithUID accountUID: String,
	                 verifier: SMBCredentialVerifierType = SMBCredentialVerifier.shared,
	                 credentialManager: any ServerCredentialManaging<SMBCredential> = ServerCredentialManager<SMBCredential>.shared,
	                 cloudProviderUpdating: CloudProviderUpdating = AccountAccessRecovery.shared,
	                 vaultManager: VaultManager = VaultDBManager.shared) {
		self.init(mode: .repairing, credentialIdentifier: accountUID, vaultManager: vaultManager, verifier: verifier, credentialManager: credentialManager, cloudProviderUpdating: cloudProviderUpdating)
	}

	private init(mode: CredentialEditorMode, credentialIdentifier: String, vaultManager: VaultManager, verifier: SMBCredentialVerifierType, credentialManager: any ServerCredentialManaging<SMBCredential>, cloudProviderUpdating: CloudProviderUpdating) {
		self.mode = mode
		self.credentialIdentifier = credentialIdentifier
		self.verifier = verifier
		self.credentialSaver = ServerCredentialSaver(mode: mode, credentialManager: credentialManager, vaultManager: vaultManager, cloudProviderUpdating: cloudProviderUpdating)
	}

	func logInIfReady() {
		if isReadyToSave {
			logIn()
		}
	}

	func logIn() {
		if mode.isEditing {
			perform { login in
				let credential = login.credential(share: self.share, identifier: self.credentialIdentifier)
				guard let savedCredential = try await Self.save(credential, verifier: self.verifier, credentialSaver: self.credentialSaver, askAboutChangedVaults: self.askAboutChangedVaults) else {
					return .notLoggedIn
				}
				return .loggedIn(savedCredential)
			}
		} else {
			showShares()
		}
	}

	func showShares() {
		perform { login in
			let shares = try await self.listShares(for: login)
			guard !self.mode.isEditing else {
				return .choosingShare(SMBShareListViewModel(shares: shares, selectedShare: self.share, purpose: .selection { [weak self] in self?.share = $0 }))
			}
			// The form empties its password while the list is shown, so the list goes on with the login that was listed. The form keeps the list, so the list must not keep the form.
			return .choosingShare(SMBShareListViewModel(shares: shares, selectedShare: nil, purpose: .login { [credentialIdentifier = self.credentialIdentifier, verifier = self.verifier, credentialSaver = self.credentialSaver] in
				try await Self.save(login.credential(share: $0, identifier: credentialIdentifier), verifier: verifier, credentialSaver: credentialSaver, askAboutChangedVaults: $1)
			}))
		}
	}

	private func perform(_ operation: @escaping (SMBLogin) async throws -> SMBLoginState) {
		guard let login = SMBLogin(server: server, username: username, password: password) else {
			loginState = .error(ServerAuthenticationError.invalidServerAddress)
			return
		}
		loginState = .authenticating
		Task {
			do {
				loginState = try await operation(login)
			} catch {
				loginState = .error(ServerAuthenticationError.convert(error, loginRejection: .smbLoginRejected))
			}
		}
	}

	/// A server can refuse the list to a user who can access its shares. The user then types the name of the share.
	private func listShares(for login: SMBLogin) async throws -> [String] {
		do {
			return try await verifier.listShares(for: login)
		} catch let error as SMBError {
			switch error {
			case .status, .unexpectedResponse:
				DDLogInfo("The SMB server refused to list its shares: \(error)")
				return []
			case .signatureMismatch, .insecureNegotiation, .encryptionUnavailable, .guestSession, .fileChangedDuringDownload:
				throw error
			}
		}
	}

	/// Returns `nil` if the user doesn't want to save the login.
	private static func save(_ credential: SMBCredential, verifier: SMBCredentialVerifierType, credentialSaver: ServerCredentialSaver<SMBCredential>, askAboutChangedVaults: ChangedVaultsQuestion) async throws -> SMBCredential? {
		do {
			try await verifier.verifyCredential(credential)
			return try await credentialSaver.save(credential, askAboutChangedVaults: askAboutChangedVaults) { try SMBCloudProvider(credential: credential) }
		} catch {
			throw ServerAuthenticationError.convert(error, loginRejection: .smbLoginRejected)
		}
	}

	private static func isComplete(server: String, username: String, password: String) -> Bool {
		return !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !username.isEmpty && !password.isEmpty
	}
}

enum SMBLoginState {
	case error(Error)
	case authenticating
	case choosingShare(SMBShareListViewModel)
	case loggedIn(SMBCredential)
	case notLoggedIn
}
