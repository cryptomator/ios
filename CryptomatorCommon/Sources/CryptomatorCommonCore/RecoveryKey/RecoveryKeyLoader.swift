//
//  RecoveryKeyLoader.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptoKit
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Foundation

public enum RecoveryKeyLoaderError: LocalizedError {
	case keyNotVerified

	public var errorDescription: String? {
		switch self {
		case .keyNotVerified:
			return LocalizedString.getValue("recoveryKey.error.keyNotVerified")
		}
	}
}

public struct RecoveryKeyLoader {
	private let vaultCache: VaultCache
	private let vaultAccountManager: VaultAccountManager
	private let providerManager: CloudProviderManager

	public init() {
		self.init(vaultCache: VaultDBCache(), vaultAccountManager: VaultAccountDBManager.shared, providerManager: CloudProviderDBManager.shared)
	}

	init(vaultCache: VaultCache, vaultAccountManager: VaultAccountManager, providerManager: CloudProviderManager) {
		self.vaultCache = vaultCache
		self.vaultAccountManager = vaultAccountManager
		self.providerManager = providerManager
	}

	/**
	 Derives the recovery key from the cached masterkey file, so it also works offline.

	 If that fails, the masterkey file in the cloud is tried, because the cache may still expect the old password after it was changed on another device. The key of that file has to match the cached files as well.

	 - Throws: `MasterkeyFileError.invalidPassphrase` if the password doesn't unlock the cached masterkey file, and the one in the cloud can't be used or isn't unlocked by it either.
	 - Throws: `RecoveryKeyLoaderError.keyNotVerified` if the cached masterkey file is malformed or the password unlocks a file whose key doesn't match the cached files, and the cloud doesn't provide the right key.
	 - Throws: An unauthorized or credential-missing error if the cloud is needed and the user has to sign in again.
	 */
	public func loadRecoveryKey(forVaultUID vaultUID: String, password: String) async throws -> String {
		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		do {
			return try await RecoveryKeyLoader.deriveRecoveryKey(of: cachedVault, masterkeyFileData: cachedVault.masterkeyFileData, password: password)
		} catch MasterkeyFileError.invalidPassphrase {
			return try await loadRecoveryKeyFromCloud(of: cachedVault, password: password, cacheError: MasterkeyFileError.invalidPassphrase)
		} catch {
			DDLogError("RecoveryKeyLoader: Using the cached masterkey file of vault \(vaultUID) failed with error: \(error)")
			return try await loadRecoveryKeyFromCloud(of: cachedVault, password: password, cacheError: RecoveryKeyLoaderError.keyNotVerified)
		}
	}

	/// Leaves the cache alone, because the File Provider extension may be unlocking with the cached masterkey file.
	private func loadRecoveryKeyFromCloud(of cachedVault: CachedVault, password: String, cacheError: Error) async throws -> String {
		do {
			let vaultAccount = try vaultAccountManager.getAccount(with: cachedVault.vaultUID)
			let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: vaultAccount.delegateAccountUID))
			guard let masterkeyFileData = try await VaultDBManager.downloadData(at: vaultAccount.vaultPath.appendingPathComponent("masterkey.cryptomator"), provider: provider) else {
				throw CloudProviderError.itemNotFound
			}
			guard masterkeyFileData != cachedVault.masterkeyFileData else {
				throw cacheError
			}
			return try await RecoveryKeyLoader.deriveRecoveryKey(of: cachedVault, masterkeyFileData: masterkeyFileData, password: password)
		} catch where error.isUnauthorizedError || error.isCredentialMissingError {
			throw error
		} catch where error is RecoveryKeyLoaderError {
			DDLogError("RecoveryKeyLoader: The masterkey file in the cloud doesn't provide a verified key for vault \(cachedVault.vaultUID)")
			throw error
		} catch MasterkeyFileError.invalidPassphrase {
			throw cacheError
		} catch {
			DDLogError("RecoveryKeyLoader: Checking the password of vault \(cachedVault.vaultUID) with the masterkey file in the cloud failed with error: \(error)")
			throw cacheError
		}
	}

	@concurrent
	private static func deriveRecoveryKey(of cachedVault: CachedVault, masterkeyFileData: Data, password: String) async throws -> String {
		let masterkey = try MasterkeyFile.withContentFromData(data: masterkeyFileData).unlock(passphrase: password)
		guard isMasterkey(masterkey, of: cachedVault) else {
			throw RecoveryKeyLoaderError.keyNotVerified
		}
		return await RecoveryKeyEncoder.encode(rawKey: masterkey.rawKey)
	}

	/// Checks the key against both cached files. The cache refreshes the config before the masterkey file, so the config can already belong to another vault.
	private static func isMasterkey(_ masterkey: Masterkey, of cachedVault: CachedVault) -> Bool {
		guard case let .masterkeyFile(version, versionMac) = VaultDBManager.parseCachedKey(cachedVault.masterkeyFileData), let version = UInt32(exactly: version) else {
			return false
		}
		// The version can differ between two masterkey files of the same vault, so the MAC of the cached version is recalculated instead of comparing the files.
		let versionData = withUnsafeBytes(of: version.bigEndian) { Data($0) }
		guard HMAC<SHA256>.isValidAuthenticationCode(versionMac, authenticating: versionData, using: SymmetricKey(data: masterkey.rawKey.suffix(32))) else {
			return false
		}
		// The version MAC only depends on the second half of the key, whereas the vault config is signed with the whole key. A missing or unreadable config proves nothing and is ignored.
		guard let vaultConfigToken = cachedVault.vaultConfigToken, let vaultConfig = try? UnverifiedVaultConfig(token: vaultConfigToken) else {
			return true
		}
		return (try? vaultConfig.verify(rawKey: masterkey.rawKey)) != nil
	}
}
