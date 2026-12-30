//
//  SMBCredentialVerifier.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

protocol SMBCredentialVerifierType {
	func listShares(for login: SMBLogin) async throws -> [String]
	func verifyCredential(_ credential: SMBCredential) async throws
}

struct SMBCredentialVerifier: SMBCredentialVerifierType {
	static let shared = SMBCredentialVerifier()
	private init() {}

	func listShares(for login: SMBLogin) async throws -> [String] {
		return try await SMBAuthenticator.listShares(host: login.host, port: login.port, username: login.username, password: login.password, domain: login.domain)
	}

	func verifyCredential(_ credential: SMBCredential) async throws {
		try await SMBAuthenticator.verifyCredential(credential)
	}
}
