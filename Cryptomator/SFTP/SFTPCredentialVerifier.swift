//
//  SFTPCredentialVerifier.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessSFTP
import Foundation

protocol SFTPCredentialVerifierType {
	func fetchHostKey(host: String, port: UInt16) async throws -> SFTPHostKey
	func verifyCredential(_ credential: SFTPCredential) async throws
}

struct SFTPCredentialVerifier: SFTPCredentialVerifierType {
	static let shared = SFTPCredentialVerifier()
	private init() {}

	func fetchHostKey(host: String, port: UInt16) async throws -> SFTPHostKey {
		return try await SFTPAuthenticator.fetchHostKey(host: host, port: port)
	}

	func verifyCredential(_ credential: SFTPCredential) async throws {
		try await SFTPAuthenticator.verifyCredential(credential)
	}
}
