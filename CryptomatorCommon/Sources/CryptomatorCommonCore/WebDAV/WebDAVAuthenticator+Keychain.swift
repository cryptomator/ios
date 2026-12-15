//
//  WebDAVAuthenticator+Keychain.swift
//	CryptomatorCommonCore
//
//  Created by Philipp Schmid on 21.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCloudAccessCore
import Foundation

public enum WebDAVAuthenticatorKeychainError: Error {
	case credentialDuplicate(existingIdentifier: String)
}

public protocol WebDAVCredentialManaging {
	var didUpdate: AnyPublisher<Void, Never> { get }

	/**
	 - Returns: `nil` if there is no credential for `accountUID` or it can't be decoded.
	 - Throws: An error if the keychain can't be read, e.g. before the first unlock after a restart.
	 */
	func getCredentialFromKeychain(with accountUID: String) throws -> WebDAVCredential?
	/**
	 - Throws: `WebDAVAuthenticatorKeychainError.credentialDuplicate` with the stored credential's identifier if another credential has the same `username` and the same root folder. The root folder is the one cloud-access-swift resolves the `baseURL` to, compared by `URL.normalizedServerAddress`.
	 */
	func saveCredentialToKeychain(_ credential: WebDAVCredential) throws

	/// Applies the same comparison as `saveCredentialToKeychain(_:)` without saving.
	func identifierOfOtherAccount(withSameLoginAs credential: WebDAVCredential) throws -> String?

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

	public func getCredentialFromKeychain(with accountUID: String) throws -> WebDAVCredential? {
		return try keychain.get(accountUID)
	}

	public func saveCredentialToKeychain(_ credential: WebDAVCredential) throws {
		if let existingIdentifier = try identifierOfOtherAccount(withSameLoginAs: credential) {
			throw WebDAVAuthenticatorKeychainError.credentialDuplicate(existingIdentifier: existingIdentifier)
		}

		let jsonEnccoder = JSONEncoder()
		let encodedCredential = try jsonEnccoder.encode(credential)
		try keychain.set(credential.identifier, value: encodedCredential)
		didUpdatePublisher.send(())
	}

	public func identifierOfOtherAccount(withSameLoginAs credential: WebDAVCredential) throws -> String? {
		let existingCredentials = try keychain.getAllWebDAVCredentials()
		return existingCredentials.first(where: { $0.isSameAccount(as: credential) && $0.identifier != credential.identifier })?.identifier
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
		guard let serverAddress = rootURL?.normalizedServerAddress, let otherServerAddress = other.rootURL?.normalizedServerAddress else {
			return baseURL == other.baseURL
		}
		return serverAddress == otherServerAddress
	}

	/// The folder cloud-access-swift resolves vault paths against. `WebDAVClient` appends a slash only if the base URL's absolute string doesn't already end in one, so a query or fragment ending in a slash after a path without one (e.g. `…/webdav#/`) moves the root to the parent folder.
	var rootURL: URL? {
		let base = baseURL.absoluteString.hasSuffix("/") ? baseURL : baseURL.appendingPathComponent("/")
		return URL(cloudPath: CloudPath("/"), relativeTo: base)?.absoluteURL
	}
}

extension CryptomatorKeychainType {
	func get(_ key: String) throws -> WebDAVCredential? {
		guard let data = try getAsDataThrowing(key) else {
			return nil
		}
		do {
			let jsonDecoder = JSONDecoder()
			return try jsonDecoder.decode(WebDAVCredential.self, from: data)
		} catch {
			DDLogError("Decoding the WebDAV credential \(key) failed")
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
		return results.compactMap { data in
			do {
				return try jsonDecoder.decode(WebDAVCredential.self, from: data)
			} catch {
				DDLogError("Skipped an undecodable WebDAV credential")
				return nil
			}
		}
	}
}
