//
//  ServerKeyCheck.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import UIKit

/// Asks whether to trust the key of a server.
struct ServerKeyQuestion {
	let presentedKey: SFTPHostKey
	/// The key that the server presented so far. `nil` for a server that isn't known yet.
	var knownKey: SFTPHostKey?
}

/// Lets the user trust the new key of a server that an account already uses.
struct ServerKeyCheck {
	enum Outcome: Equatable {
		case keyIsUnchanged
		case trusted(SFTPCredential)
		case declined
	}

	let verifier: SFTPCredentialVerifierType
	let ask: (ServerKeyQuestion) async -> Bool

	/// - Parameter keyWasRefused: Whether a login with the credential just failed because of its key.
	func run(for credential: SFTPCredential, keyWasRefused: Bool = false) async throws -> Outcome {
		let presentedKey = try await verifier.fetchHostKey(host: credential.host, port: credential.port)
		guard presentedKey != credential.hostKey else {
			return .keyIsUnchanged
		}
		if !keyWasRefused, try await serverStillHoldsKey(of: credential) {
			return .keyIsUnchanged
		}
		guard await ask(ServerKeyQuestion(presentedKey: presentedKey, knownKey: credential.hostKey)) else {
			return .declined
		}
		return .trusted(credential.withHostKey(presentedKey))
	}

	/// A server that also got a key of another type can present that one, unless a login asks for the known key. The login is sent only once the key matched.
	private func serverStillHoldsKey(of credential: SFTPCredential) async throws -> Bool {
		do {
			try await verifier.verifyCredential(credential)
			return true
		} catch CloudProviderError.unauthorized, SFTPError.additionalAuthenticationRequired, SFTPError.basePathNotFound {
			return true
		} catch SFTPError.hostKeyMismatch {
			return false
		}
	}
}

extension UIAlertController {
	convenience init(_ question: ServerKeyQuestion, answer: @escaping (Bool) -> Void) {
		let title, message, trustButtonTitle: String
		if let knownKey = question.knownKey {
			title = LocalizedString.getValue("sftpAuthentication.serverKeyChanged.alert.title")
			message = String(format: LocalizedString.getValue("sftpAuthentication.serverKeyChanged.alert.message"), knownKey.fingerprint.withoutHyphenation, question.presentedKey.fingerprint.withoutHyphenation)
			trustButtonTitle = LocalizedString.getValue("sftpAuthentication.serverKeyChanged.alert.trust")
		} else {
			title = LocalizedString.getValue("sftpAuthentication.newServer.alert.title")
			message = String(format: LocalizedString.getValue("sftpAuthentication.newServer.alert.message"), question.presentedKey.fingerprint.withoutHyphenation)
			trustButtonTitle = LocalizedString.getValue("sftpAuthentication.newServer.alert.trust")
		}
		self.init(title: title, message: message, preferredStyle: .alert)
		addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel) { _ in answer(false) })
		addAction(UIAlertAction(title: trustButtonTitle, style: question.knownKey == nil ? .default : .destructive) { _ in answer(true) })
	}
}

extension String {
	/// For keys and fingerprints on screen: iOS hyphenates a long word at the end of a line, and a hyphen looks like a part of it.
	var withoutHyphenation: String {
		map(String.init).joined(separator: "\u{200B}")
	}
}
