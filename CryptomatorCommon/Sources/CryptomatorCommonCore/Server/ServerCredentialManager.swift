//
//  ServerCredentialManager.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import Foundation

public enum ServerCredentialManagerError: Error {
	case credentialDuplicate(existingIdentifier: String)
}

public protocol ServerCredentialManaging<Credential> {
	associatedtype Credential: ServerCredential

	var didUpdate: AnyPublisher<Void, Never> { get }

	/**
	 - Returns: `nil` if there is no credential for `accountUID` or it can't be decoded.
	 - Throws: An error if the keychain can't be read, e.g. before the first unlock after a restart.
	 */
	func getCredential(with accountUID: String) throws -> Credential?

	/// Leaves out those that can't be decoded.
	func getAllCredentials() throws -> [Credential]

	/// - Throws: `ServerCredentialManagerError.credentialDuplicate` with the stored credential's identifier if another credential `isSameLogin(as:)`.
	func saveCredential(_ credential: Credential) throws

	/// Applies the same comparison as `saveCredential(_:)` without saving.
	func identifierOfOtherAccount(withSameLoginAs credential: Credential) throws -> String?

	func removeCredential(with accountUID: String) throws
}

/// @unchecked Sendable: `PassthroughSubject` synchronizes sending and subscribing internally
public struct ServerCredentialManager<Credential: ServerCredential>: ServerCredentialManaging, @unchecked Sendable {
	public var didUpdate: AnyPublisher<Void, Never> {
		didUpdatePublisher.eraseToAnyPublisher()
	}

	private let keychain: CryptomatorKeychainType
	private let didUpdatePublisher = PassthroughSubject<Void, Never>()

	init(keychain: CryptomatorKeychainType) {
		self.keychain = keychain
	}

	public func getCredential(with accountUID: String) throws -> Credential? {
		guard let data = try keychain.getAsDataThrowing(accountUID) else {
			return nil
		}
		do {
			return try JSONDecoder().decode(Credential.self, from: data)
		} catch {
			DDLogError("Decoding the \(Credential.self) \(accountUID) failed")
			return nil
		}
	}

	public func saveCredential(_ credential: Credential) throws {
		if let existingIdentifier = try identifierOfOtherAccount(withSameLoginAs: credential) {
			throw ServerCredentialManagerError.credentialDuplicate(existingIdentifier: existingIdentifier)
		}
		try keychain.set(credential.identifier, value: JSONEncoder().encode(credential))
		didUpdatePublisher.send(())
	}

	public func identifierOfOtherAccount(withSameLoginAs credential: Credential) throws -> String? {
		return try getAllCredentials().first(where: { $0.isSameLogin(as: credential) && $0.identifier != credential.identifier })?.identifier
	}

	public func removeCredential(with accountUID: String) throws {
		try keychain.delete(accountUID)
		didUpdatePublisher.send(())
	}

	/// Keeps the credential of every account, whatever its type, so that a build that doesn't know the account's type doesn't remove its credential.
	public func removeCredentialsWithoutAccount(accountManager: CloudProviderAccountManager) throws {
		let accountUIDs = try accountManager.getAllAccountUIDs()
		for credential in try getAllCredentials() where !accountUIDs.contains(credential.identifier) {
			try removeCredential(with: credential.identifier)
		}
	}

	public func getAllCredentials() throws -> [Credential] {
		let jsonDecoder = JSONDecoder()
		return try keychain.getAllData().compactMap { data in
			do {
				return try jsonDecoder.decode(Credential.self, from: data)
			} catch {
				DDLogError("Skipped an undecodable \(Credential.self)")
				return nil
			}
		}
	}
}

private let sharedSFTPCredentialManager = ServerCredentialManager<SFTPCredential>(keychain: CryptomatorKeychain.sftp)
private let sharedSMBCredentialManager = ServerCredentialManager<SMBCredential>(keychain: CryptomatorKeychain.smb)
private let sharedWebDAVCredentialManager = ServerCredentialManager<WebDAVCredential>(keychain: CryptomatorKeychain.webDAV)

public extension ServerCredentialManager where Credential == SFTPCredential {
	static var shared: ServerCredentialManager<SFTPCredential> {
		sharedSFTPCredentialManager
	}
}

public extension ServerCredentialManager where Credential == SMBCredential {
	static var shared: ServerCredentialManager<SMBCredential> {
		sharedSMBCredentialManager
	}
}

public extension ServerCredentialManager where Credential == WebDAVCredential {
	static var shared: ServerCredentialManager<WebDAVCredential> {
		sharedWebDAVCredentialManager
	}
}
