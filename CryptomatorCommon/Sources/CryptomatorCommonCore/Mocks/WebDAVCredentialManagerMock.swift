//
//  WebDAVCredentialManagerMock.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 28.08.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import Combine
import CryptomatorCloudAccessCore
import Foundation

// swiftlint:disable all

final class WebDAVCredentialManagerMock: WebDAVCredentialManaging {
	var didUpdate: AnyPublisher<Void, Never> {
		didUpdatePublisher.eraseToAnyPublisher()
	}

	var didUpdatePublisher = PassthroughSubject<Void, Never>()

	// MARK: - getCredentialFromKeychain

	var getCredentialFromKeychainWithThrowableError: Error?
	var getCredentialFromKeychainWithCallsCount = 0
	var getCredentialFromKeychainWithCalled: Bool {
		getCredentialFromKeychainWithCallsCount > 0
	}

	var getCredentialFromKeychainWithReceivedAccountUID: String?
	var getCredentialFromKeychainWithReceivedInvocations: [String] = []
	var getCredentialFromKeychainWithReturnValue: WebDAVCredential?
	var getCredentialFromKeychainWithClosure: ((String) throws -> WebDAVCredential?)?

	func getCredentialFromKeychain(with accountUID: String) throws -> WebDAVCredential? {
		if let error = getCredentialFromKeychainWithThrowableError {
			throw error
		}
		getCredentialFromKeychainWithCallsCount += 1
		getCredentialFromKeychainWithReceivedAccountUID = accountUID
		getCredentialFromKeychainWithReceivedInvocations.append(accountUID)
		return try getCredentialFromKeychainWithClosure.map({ try $0(accountUID) }) ?? getCredentialFromKeychainWithReturnValue
	}

	// MARK: - saveCredentialToKeychain

	var saveCredentialToKeychainThrowableError: Error?
	var saveCredentialToKeychainCallsCount = 0
	var saveCredentialToKeychainCalled: Bool {
		saveCredentialToKeychainCallsCount > 0
	}

	var saveCredentialToKeychainReceivedCredential: WebDAVCredential?
	var saveCredentialToKeychainReceivedInvocations: [WebDAVCredential] = []
	var saveCredentialToKeychainClosure: ((WebDAVCredential) throws -> Void)?

	func saveCredentialToKeychain(_ credential: WebDAVCredential) throws {
		if let error = saveCredentialToKeychainThrowableError {
			throw error
		}
		saveCredentialToKeychainCallsCount += 1
		saveCredentialToKeychainReceivedCredential = credential
		saveCredentialToKeychainReceivedInvocations.append(credential)
		try saveCredentialToKeychainClosure?(credential)
	}

	// MARK: - identifierOfOtherAccount

	var identifierOfOtherAccountWithSameLoginAsThrowableError: Error?
	var identifierOfOtherAccountWithSameLoginAsCallsCount = 0
	var identifierOfOtherAccountWithSameLoginAsCalled: Bool {
		identifierOfOtherAccountWithSameLoginAsCallsCount > 0
	}

	var identifierOfOtherAccountWithSameLoginAsReceivedCredential: WebDAVCredential?
	var identifierOfOtherAccountWithSameLoginAsReceivedInvocations: [WebDAVCredential] = []
	var identifierOfOtherAccountWithSameLoginAsReturnValue: String?
	var identifierOfOtherAccountWithSameLoginAsClosure: ((WebDAVCredential) throws -> String?)?

	func identifierOfOtherAccount(withSameLoginAs credential: WebDAVCredential) throws -> String? {
		if let error = identifierOfOtherAccountWithSameLoginAsThrowableError {
			throw error
		}
		identifierOfOtherAccountWithSameLoginAsCallsCount += 1
		identifierOfOtherAccountWithSameLoginAsReceivedCredential = credential
		identifierOfOtherAccountWithSameLoginAsReceivedInvocations.append(credential)
		return try identifierOfOtherAccountWithSameLoginAsClosure.map({ try $0(credential) }) ?? identifierOfOtherAccountWithSameLoginAsReturnValue
	}

	// MARK: - removeCredentialFromKeychain

	var removeCredentialFromKeychainWithThrowableError: Error?
	var removeCredentialFromKeychainWithCallsCount = 0
	var removeCredentialFromKeychainWithCalled: Bool {
		removeCredentialFromKeychainWithCallsCount > 0
	}

	var removeCredentialFromKeychainWithReceivedAccountUID: String?
	var removeCredentialFromKeychainWithReceivedInvocations: [String] = []
	var removeCredentialFromKeychainWithClosure: ((String) throws -> Void)?

	func removeCredentialFromKeychain(with accountUID: String) throws {
		if let error = removeCredentialFromKeychainWithThrowableError {
			throw error
		}
		removeCredentialFromKeychainWithCallsCount += 1
		removeCredentialFromKeychainWithReceivedAccountUID = accountUID
		removeCredentialFromKeychainWithReceivedInvocations.append(accountUID)
		try removeCredentialFromKeychainWithClosure?(accountUID)
	}
}

// swiftlint:enable all
#endif
