//
//  SFTPCredentialVerifierMock.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessSFTP
import Foundation
@testable import Cryptomator

final class SFTPCredentialVerifierTypeMock: SFTPCredentialVerifierType {
	// MARK: - fetchHostKey

	var fetchHostKeyThrowableError: Error?
	var fetchHostKeyReceivedInvocations: [(host: String, port: UInt16)] = []
	var fetchHostKeyReturnValue = SFTPHostKey(data: Data("key".utf8))

	func fetchHostKey(host: String, port: UInt16) async throws -> SFTPHostKey {
		if let error = fetchHostKeyThrowableError {
			throw error
		}
		fetchHostKeyReceivedInvocations.append((host, port))
		return fetchHostKeyReturnValue
	}

	// MARK: - verifyCredential

	var verifyCredentialClosure: ((SFTPCredential) throws -> Void)?
	var verifyCredentialReceivedInvocations: [SFTPCredential] = []

	func verifyCredential(_ credential: SFTPCredential) async throws {
		verifyCredentialReceivedInvocations.append(credential)
		try verifyCredentialClosure?(credential)
	}
}
