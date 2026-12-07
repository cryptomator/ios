//
//  WebDAVAuthenticator+Keychain.swift
//	CryptomatorCommonCore
//
//  Created by Philipp Schmid on 21.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import Foundation

public enum WebDAVAuthenticatorKeychainError: Error {
	case credentialDuplicate(existingIdentifier: String)
}

public protocol WebDAVCredentialManaging {
	var didUpdate: AnyPublisher<Void, Never> { get }

	func getCredentialFromKeychain(with accountUID: String) -> WebDAVCredential?
	/**
	 - Throws: `WebDAVAuthenticatorKeychainError.credentialDuplicate` with the stored credential's identifier if another credential has the same `username` and a `baseURL` of the same server location. Two base URLs are the same location when they differ only in the case of scheme or host, an explicit default port, or trailing slashes.
	 */
	func saveCredentialToKeychain(_ credential: WebDAVCredential) throws

	func removeCredentialFromKeychain(with accountUID: String) throws
}

/// @unchecked Sendable: `PassthroughSubject` synchronizes sending and subscribing internally
public struct WebDAVCredentialManager: WebDAVCredentialManaging, @unchecked Sendable {
	public static let shared = WebDAVCredentialManager(keychain: CryptomatorKeychain.webDAV)

	public var didUpdate: AnyPublisher<Void, Never> {
		didUpdatePublisher.eraseToAnyPublisher()
	}

	let keychain: CryptomatorKeychainType
	private let didUpdatePublisher = PassthroughSubject<Void, Never>()

	public func getCredentialFromKeychain(with accountUID: String) -> WebDAVCredential? {
		return keychain.get(accountUID)
	}

	public func saveCredentialToKeychain(_ credential: WebDAVCredential) throws {
		let existingCredentials = try keychain.getAllWebDAVCredentials()
		if let existingCredential = existingCredentials.first(where: { $0.isSameAccount(as: credential) && $0.identifier != credential.identifier }) {
			throw WebDAVAuthenticatorKeychainError.credentialDuplicate(existingIdentifier: existingCredential.identifier)
		}

		let jsonEnccoder = JSONEncoder()
		let encodedCredential = try jsonEnccoder.encode(credential)
		try keychain.set(credential.identifier, value: encodedCredential)
		didUpdatePublisher.send(())
	}

	public func removeCredentialFromKeychain(with accountUID: String) throws {
		try keychain.delete(accountUID)
		didUpdatePublisher.send(())
	}

	func removeUnusedWebDAVCredentials(existingAccountUIDs: [String]) throws {
		let existingCredentials = try keychain.getAllWebDAVCredentials()
		let unusedCredentials = existingCredentials.filter { !existingAccountUIDs.contains($0.identifier) }
		for unusedCredential in unusedCredentials {
			try removeCredentialFromKeychain(with: unusedCredential.identifier)
		}
	}

	/**
	 Keeps the credential of every account, whatever its type, so a credential stays even when its account row names a WebDAV type this build doesn't know. Identifiers are UUIDs in a WebDAV-only keychain service, so another provider's account never matches a WebDAV credential.
	 */
	public func removeCredentialsWithoutAccount(accountManager: CloudProviderAccountManager) throws {
		try removeUnusedWebDAVCredentials(existingAccountUIDs: accountManager.getAllAccountUIDs())
	}
}

extension WebDAVCredential: Equatable {
	public static func == (lhs: WebDAVCredential, rhs: WebDAVCredential) -> Bool {
		return lhs.baseURL == rhs.baseURL && lhs.username == rhs.username
	}
}

private extension WebDAVCredential {
	func isSameAccount(as other: WebDAVCredential) -> Bool {
		guard username == other.username else {
			return false
		}
		guard let serverAddress = baseURL.normalizedServerAddress, let otherServerAddress = other.baseURL.normalizedServerAddress else {
			return baseURL == other.baseURL
		}
		return serverAddress == otherServerAddress
	}
}

extension CryptomatorKeychainType {
	func get(_ key: String) -> WebDAVCredential? {
		guard let data = getAsData(key) else {
			return nil
		}
		do {
			let jsonDecoder = JSONDecoder()
			return try jsonDecoder.decode(WebDAVCredential.self, from: data)
		} catch {
			return nil
		}
	}

	func getAllWebDAVCredentials() throws -> [WebDAVCredential] {
		let query = queryWithDict([
			kSecReturnData as String: kCFBooleanTrue,
			kSecMatchLimit as String: kSecMatchLimitAll
		])
		var dataResult: AnyObject?
		let status = SecItemCopyMatching(query as CFDictionary, &dataResult)
		if status == errSecItemNotFound {
			return []
		}
		guard status == noErr else {
			throw CryptomatorKeychainError.unhandledError(status: status)
		}
		let results = dataResult as? [Data] ?? []
		let jsonDecoder = JSONDecoder()
		return try results.map { try jsonDecoder.decode(WebDAVCredential.self, from: $0) }
	}
}
