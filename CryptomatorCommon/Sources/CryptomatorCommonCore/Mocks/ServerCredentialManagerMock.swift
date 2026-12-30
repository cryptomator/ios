//
//  ServerCredentialManagerMock.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import Combine
import Foundation

// swiftlint:disable all

final class ServerCredentialManagerMock<Credential: ServerCredential>: ServerCredentialManaging {
	var didUpdate: AnyPublisher<Void, Never> {
		didUpdatePublisher.eraseToAnyPublisher()
	}

	var didUpdatePublisher = PassthroughSubject<Void, Never>()

	// MARK: - getCredential

	var getCredentialWithThrowableError: Error?
	var getCredentialWithCallsCount = 0
	var getCredentialWithCalled: Bool {
		getCredentialWithCallsCount > 0
	}

	var getCredentialWithReceivedAccountUID: String?
	var getCredentialWithReceivedInvocations: [String] = []
	var getCredentialWithReturnValue: Credential?
	var getCredentialWithClosure: ((String) throws -> Credential?)?

	func getCredential(with accountUID: String) throws -> Credential? {
		if let error = getCredentialWithThrowableError {
			throw error
		}
		getCredentialWithCallsCount += 1
		getCredentialWithReceivedAccountUID = accountUID
		getCredentialWithReceivedInvocations.append(accountUID)
		return try getCredentialWithClosure.map({ try $0(accountUID) }) ?? getCredentialWithReturnValue
	}

	// MARK: - getAllCredentials

	var getAllCredentialsThrowableError: Error?
	var getAllCredentialsCallsCount = 0
	var getAllCredentialsCalled: Bool {
		getAllCredentialsCallsCount > 0
	}

	var getAllCredentialsReturnValue: [Credential] = []
	var getAllCredentialsClosure: (() throws -> [Credential])?

	func getAllCredentials() throws -> [Credential] {
		if let error = getAllCredentialsThrowableError {
			throw error
		}
		getAllCredentialsCallsCount += 1
		return try getAllCredentialsClosure.map({ try $0() }) ?? getAllCredentialsReturnValue
	}

	// MARK: - saveCredential

	var saveCredentialThrowableError: Error?
	var saveCredentialCallsCount = 0
	var saveCredentialCalled: Bool {
		saveCredentialCallsCount > 0
	}

	var saveCredentialReceivedCredential: Credential?
	var saveCredentialReceivedInvocations: [Credential] = []
	var saveCredentialClosure: ((Credential) throws -> Void)?

	func saveCredential(_ credential: Credential) throws {
		if let error = saveCredentialThrowableError {
			throw error
		}
		saveCredentialCallsCount += 1
		saveCredentialReceivedCredential = credential
		saveCredentialReceivedInvocations.append(credential)
		try saveCredentialClosure?(credential)
	}

	// MARK: - identifierOfOtherAccount

	var identifierOfOtherAccountWithSameLoginAsThrowableError: Error?
	var identifierOfOtherAccountWithSameLoginAsCallsCount = 0
	var identifierOfOtherAccountWithSameLoginAsCalled: Bool {
		identifierOfOtherAccountWithSameLoginAsCallsCount > 0
	}

	var identifierOfOtherAccountWithSameLoginAsReceivedCredential: Credential?
	var identifierOfOtherAccountWithSameLoginAsReceivedInvocations: [Credential] = []
	var identifierOfOtherAccountWithSameLoginAsReturnValue: String?
	var identifierOfOtherAccountWithSameLoginAsClosure: ((Credential) throws -> String?)?

	func identifierOfOtherAccount(withSameLoginAs credential: Credential) throws -> String? {
		if let error = identifierOfOtherAccountWithSameLoginAsThrowableError {
			throw error
		}
		identifierOfOtherAccountWithSameLoginAsCallsCount += 1
		identifierOfOtherAccountWithSameLoginAsReceivedCredential = credential
		identifierOfOtherAccountWithSameLoginAsReceivedInvocations.append(credential)
		return try identifierOfOtherAccountWithSameLoginAsClosure.map({ try $0(credential) }) ?? identifierOfOtherAccountWithSameLoginAsReturnValue
	}

	// MARK: - removeCredential

	var removeCredentialWithThrowableError: Error?
	var removeCredentialWithCallsCount = 0
	var removeCredentialWithCalled: Bool {
		removeCredentialWithCallsCount > 0
	}

	var removeCredentialWithReceivedAccountUID: String?
	var removeCredentialWithReceivedInvocations: [String] = []
	var removeCredentialWithClosure: ((String) throws -> Void)?

	func removeCredential(with accountUID: String) throws {
		if let error = removeCredentialWithThrowableError {
			throw error
		}
		removeCredentialWithCallsCount += 1
		removeCredentialWithReceivedAccountUID = accountUID
		removeCredentialWithReceivedInvocations.append(accountUID)
		try removeCredentialWithClosure?(accountUID)
	}
}

// swiftlint:enable all
#endif
