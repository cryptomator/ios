//
//  SMBCredentialVerifierMock.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
@testable import Cryptomator

final class SMBCredentialVerifierTypeMock: SMBCredentialVerifierType {
	// MARK: - listShares

	var listSharesForThrowableError: Error?
	var listSharesForReceivedInvocations: [SMBLogin] = []
	var listSharesForReturnValue: [String] = []

	func listShares(for login: SMBLogin) async throws -> [String] {
		if let error = listSharesForThrowableError {
			throw error
		}
		listSharesForReceivedInvocations.append(login)
		return listSharesForReturnValue
	}

	// MARK: - verifyCredential

	var verifyCredentialThrowableError: Error?
	var verifyCredentialReceivedInvocations: [SMBCredential] = []

	func verifyCredential(_ credential: SMBCredential) async throws {
		if let error = verifyCredentialThrowableError {
			throw error
		}
		verifyCredentialReceivedInvocations.append(credential)
	}
}
