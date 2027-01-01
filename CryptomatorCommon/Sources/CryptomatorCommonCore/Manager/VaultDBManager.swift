//
//  VaultDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 30.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptoKit
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import FileProvider
import Foundation
import JOSESwift

public enum VaultManagerError: Error {
	case vaultAlreadyExists
	case vaultVersionNotSupported
	case fileProviderDomainNotFound
	case moveVaultInsideItself
	case vaultFolderNotFound
	case hubVaultFolderNotFound
	case filesMismatch
	case passwordChangeNotConfirmed
}

public enum VaultRelinkNeed: CaseIterable, Sendable {
	case folderAccessLost
	case folderNotFound
	case hubVaultFolderNotFound

	var error: Error {
		switch self {
		case .folderAccessLost:
			return LocalFileSystemBookmarkError.bookmarkNotFound
		case .folderNotFound:
			return VaultManagerError.vaultFolderNotFound
		case .hubVaultFolderNotFound:
			return VaultManagerError.hubVaultFolderNotFound
		}
	}
}

public enum VaultRelinkMatch: Sendable {
	case match
	case mismatch
}

public struct VaultRelinkTarget: Sendable {
	public let match: VaultRelinkMatch
	let configToken: Data?
	let masterkeyFileData: Data?
}

public protocol VaultManager: Sendable {
	/// - Returns: The recovery key of the new vault.
	@discardableResult func createNewVault(withVaultUID vaultUID: String, delegateAccountUID: String, vaultPath: CloudPath, vaultConfig: VaultConfig, password: String) async throws -> String
	func manualUnlockVault(withUID vaultUID: String, kek: [UInt8]) throws -> CloudProvider
	func createVaultProvider(withUID vaultUID: String, masterkey: Masterkey) throws -> CloudProvider
	@discardableResult func removeVault(withUID vaultUID: String) throws -> Task<Void, Never>
	func removeVaults(withUIDs vaultUIDs: [String]) async throws
	func removeAllUnusedFileProviderDomains() async throws
	func moveVault(account: VaultAccount, to targetVaultPath: CloudPath) async throws
	/**
	 Checks the password with the masterkey file in the cloud, or with the cached one if the cloud can't be reached or has no such file.

	 - Throws: `MasterkeyFileError.invalidPassphrase` if the password doesn't unlock that file.
	 */
	func verifyPassword(_ password: String, forVaultUID vaultUID: String) async throws
	/// Keeps the replaced masterkey file next to the new one as a backup.
	func changePassphrase(oldPassphrase: String, newPassphrase: String, forVaultUID vaultUID: String) async throws
	/**
	 - Throws: `RecoveryKeyError.wrongVault` if the vault config in the cloud is signed with another key.
	 - Throws: `RecoveryKeyLoaderError.keyNotVerified` if the vault config is unreadable or doesn't belong to a vault with a masterkey file.
	 */
	func verifyRecoveryKey(_ masterkey: Masterkey, forVaultUID vaultUID: String) async throws
	/// Verifies the key like `verifyRecoveryKey(_:forVaultUID:)`. Throws `RecoveryKeyLoaderError.keyNotVerified` instead of replacing a readable masterkey file of another key. Keeps the replaced file as a backup, like `changePassphrase(oldPassphrase:newPassphrase:forVaultUID:)`.
	func resetPassphrase(masterkey: Masterkey, newPassphrase: String, forVaultUID vaultUID: String) async throws
	func addExistingHubVault(_ vault: ExistingHubVault) async throws
	func manualUnlockVault(withUID vaultUID: String, rawKey: [UInt8]) throws -> CloudProvider
	/// - Returns: `nil` unless the vault is on S3, the only provider whose folder moves can leave leftovers that refer to the moved folder's directory.
	func moveLeftoverLockBinding(forVaultUID vaultUID: String) throws -> MoveLeftoverLockBinding?
	func relinkNeed(forVaultUID vaultUID: String) -> VaultRelinkNeed?
	func checkRelinkTarget(forVaultUID vaultUID: String, provider: CloudProvider, vaultPath: CloudPath, localRootURL: URL?) async throws -> VaultRelinkTarget
	func relinkCloudVault(account: VaultAccount, to targetVaultPath: CloudPath, validated: VaultRelinkTarget) async throws
	func relinkLocalVault(account: VaultAccount, rootURL: URL, validated: VaultRelinkTarget) async throws
	func providerShouldUpdate(forVaultUID vaultUID: String)
	func credentialMissing(forVaultUID vaultUID: String) -> Bool
	/**
	 Compares the vault files that `provider` finds at the paths of the account's vaults with the cached ones. A path holding neither vault file passes, which leaves that vault to a relink.

	 A converted, restored or migrated vault keeps its key, but not its config. Without a masterkey file of the same version, nothing proves then that it is still the same vault. If another vault of the account is proven to be the same, the login leads to the right server, and vaults that changed or can't be read pass.

	 - Returns: The names of the vaults that may have changed, or an empty array if the login can be used without asking the user.
	 - Throws: `CloudProviderAccountError.loginHoldsOtherVaults` if one of the masterkey files has the version of the cached one, but another version MAC. Next to the unchanged config of a Hub vault, the masterkey file doesn't count.
	 - Throws: `CloudProviderAccountError.vaultsUnreadable` if a vault can't be compared because a file can't be read, and no other vault is proven to be the same or may have changed.
	 - Throws: The error of a missing connection or a changed server key, which ends the check at once.
	 */
	func checkLoginHoldsAccountVaults(accountUID: String, provider: CloudProvider) async throws -> [String]
}

public struct MoveLeftoverLockBinding: Equatable, Sendable {
	public let accountUID: String
	public let vaultPath: CloudPath

	public init(accountUID: String, vaultPath: CloudPath) {
		self.accountUID = accountUID
		self.vaultPath = vaultPath
	}
}

/// @unchecked Sendable: all stored properties are immutable and Sendable; the class is only subclassed by test doubles
public class VaultDBManager: VaultManager, @unchecked Sendable {
	public static let shared = VaultDBManager(providerManager: CloudProviderDBManager.shared,
	                                          vaultAccountManager: VaultAccountDBManager.shared,
	                                          vaultCache: VaultDBCache(),
	                                          passwordManager: VaultPasswordKeychainManager(),
	                                          masterkeyCacheManager: MasterkeyCacheKeychainManager.shared,
	                                          masterkeyCacheHelper: VaultKeepUnlockedManager.shared)
	let providerManager: CloudProviderDBManager
	let vaultAccountManager: VaultAccountManager
	private static let fakeVaultVersion = 999
	private let vaultCache: VaultCache
	private let passwordManager: VaultPasswordManager
	private let masterkeyCacheManager: MasterkeyCacheManager
	private let masterkeyCacheHelper: MasterkeyCacheHelper
	private let moveLeftoverLockManager: MoveLeftoverLockManager

	init(providerManager: CloudProviderDBManager,
	     vaultAccountManager: VaultAccountManager,
	     vaultCache: VaultCache,
	     passwordManager: VaultPasswordManager,
	     masterkeyCacheManager: MasterkeyCacheManager,
	     masterkeyCacheHelper: MasterkeyCacheHelper,
	     moveLeftoverLockManager: MoveLeftoverLockManager = MoveLeftoverLockDBManager()) {
		self.providerManager = providerManager
		self.vaultAccountManager = vaultAccountManager
		self.vaultCache = vaultCache
		self.passwordManager = passwordManager
		self.masterkeyCacheManager = masterkeyCacheManager
		self.masterkeyCacheHelper = masterkeyCacheHelper
		self.moveLeftoverLockManager = moveLeftoverLockManager
	}

	// MARK: - Create New Vault

	/**
	 - Precondition: There is no `VaultAccount` for the `vaultUID` in the database yet.
	 - Precondition: A `CloudProviderAccount` with the `delegateAccountUID` exists in the database.
	 - Postcondition: The root path was created in the cloud and the masterkey file was uploaded.
	 - Postcondition: The masterkey file and vault config token are cached under the corresponding `vaultUID`.
	 - Postcondition: The passed `vaultUID`, `delegateAccountUID`, and `vaultPath` are stored as `VaultAccount` in the database.
	 */
	@discardableResult public func createNewVault(withVaultUID vaultUID: String, delegateAccountUID: String, vaultPath: CloudPath, vaultConfig: VaultConfig, password: String) async throws -> String {
		let tmpDirURL = try AppTemporaryDirectory.makeScratchFolder()
		defer {
			try? FileManager.default.removeItem(at: tmpDirURL)
		}
		let masterkey = try Masterkey.createNew()
		let vaultConfigToken = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)
		let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: delegateAccountUID))
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: VaultDBManager.fakeVaultVersion, password: password)
		var cachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		let cryptor = Cryptor(masterkey: masterkey, scheme: vaultConfig.cipherCombo)
		do {
			try await provider.createFolder(at: vaultPath)
			if try isOnS3(accountUID: delegateAccountUID) {
				try moveLeftoverLockManager.removeAllEntries(accountUID: delegateAccountUID, vaultPath: vaultPath)
			}
			let masterkeyFileMetadata = try await uploadMasterkey(masterkey, password: password, vaultPath: vaultPath, provider: provider, tmpDirURL: tmpDirURL)
			cachedVault.masterkeyFileLastModifiedDate = masterkeyFileMetadata.lastModifiedDate
			let vaultConfigMetadata = try await uploadVaultConfigToken(vaultConfigToken, vaultPath: vaultPath, provider: provider, tmpDirURL: tmpDirURL)
			cachedVault.vaultConfigLastModifiedDate = vaultConfigMetadata.lastModifiedDate
			try await createVaultFolderStructure(cryptor: cryptor, vaultPath: vaultPath, provider: provider)
			try await uploadRootDirIdFile(cryptor: cryptor, vaultPath: vaultPath, provider: provider, tmpDirURL: tmpDirURL)
			let unverifiedVaultConfig = try UnverifiedVaultConfig(token: vaultConfigToken)
			_ = try VaultProviderFactory.createVaultProvider(from: unverifiedVaultConfig, masterkey: masterkey, vaultPath: vaultPath, with: provider.delegate)
			try await addFileProviderDomain(forVaultUID: vaultUID, displayName: vaultPath.lastPathComponent)
			let account = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: vaultPath.lastPathComponent)
			try vaultAccountManager.saveNewAccount(account)
			try vaultCache.cache(cachedVault)
			DDLogInfo("Created new vault \(vaultUID)")
			return await RecoveryKeyEncoder.encode(rawKey: masterkey.rawKey)
		} catch {
			DDLogError("Creating new vault \(vaultUID) failed with error: \(error)")
			throw error
		}
	}

	private func uploadMasterkey(_ masterkey: Masterkey, password: String, vaultPath: CloudPath, provider: CloudProvider, tmpDirURL: URL) async throws -> CloudItemMetadata {
		let masterkeyData = try exportMasterkey(masterkey, vaultVersion: VaultDBManager.fakeVaultVersion, password: password)
		return try await uploadMasterkeyFileData(masterkeyData, to: vaultPath.appendingPathComponent("masterkey.cryptomator"), mode: .createOnly, provider: provider, tmpDirURL: tmpDirURL)
	}

	private func uploadMasterkeyFileData(_ data: Data, to cloudPath: CloudPath, mode: CloudUploadMode, provider: CloudProvider, tmpDirURL: URL) async throws -> CloudItemMetadata {
		let localMasterkeyURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		try data.write(to: localMasterkeyURL)
		defer {
			try? FileManager.default.removeItem(at: localMasterkeyURL)
		}
		return try await provider.uploadFile(from: localMasterkeyURL, to: cloudPath, mode: mode)
	}

	/// Uses the backup name of the other platforms. It contains the hash of the content, so an existing file is either the same backup or one that an interrupted upload cut off.
	private func uploadMasterkeyFileBackup(_ data: Data, vaultPath: CloudPath, provider: CloudProvider, tmpDirURL: URL) async throws {
		let hash = SHA256.hash(data: data).prefix(4).map { String(format: "%02X", $0) }.joined()
		_ = try await uploadMasterkeyFileData(data, to: vaultPath.appendingPathComponent("masterkey.cryptomator.\(hash).bkup"), mode: .replace, provider: provider, tmpDirURL: tmpDirURL)
	}

	/// An upload can fail after the file has reached the cloud, e.g. when the connection breaks before the response arrives.
	private func replaceMasterkeyFile(of vaultAccount: VaultAccount, with data: Data, mode: CloudUploadMode, provider: CloudProvider, tmpDirURL: URL) async throws {
		let masterkeyPath = vaultAccount.vaultPath.appendingPathComponent("masterkey.cryptomator")
		do {
			_ = try await uploadMasterkeyFileData(data, to: masterkeyPath, mode: mode, provider: provider, tmpDirURL: tmpDirURL)
		} catch {
			// Every masterkey file is written with a new salt, so only the uploaded one has the same content.
			guard await(try? VaultDBManager.downloadData(at: masterkeyPath, provider: provider)) == data else {
				throw error
			}
			DDLogInfo("The masterkey file of vault \(vaultAccount.vaultUID) has reached the cloud although its upload failed with error: \(error)")
		}
	}

	private func uploadVaultConfigToken(_ token: Data, vaultPath: CloudPath, provider: CloudProvider, tmpDirURL: URL) async throws -> CloudItemMetadata {
		let localVaultConfigURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		try token.write(to: localVaultConfigURL)
		defer {
			try? FileManager.default.removeItem(at: localVaultConfigURL)
		}
		let vaultConfigCloudPath = vaultPath.appendingPathComponent("vault.cryptomator")
		return try await provider.uploadFile(from: localVaultConfigURL, to: vaultConfigCloudPath, mode: .createOnly)
	}

	private func createVaultFolderStructure(cryptor: Cryptor, vaultPath: CloudPath, provider: CloudProvider) async throws {
		let rootDirPath = try VaultDBManager.getRootDirectoryPath(for: cryptor, vaultPath: vaultPath)
		let dPath = vaultPath.appendingPathComponent("d")
		try await provider.createFolder(at: dPath)
		let twoCharsPath = rootDirPath.deletingLastPathComponent()
		try await provider.createFolder(at: twoCharsPath)
		try await provider.createFolder(at: rootDirPath)
	}

	private func uploadRootDirIdFile(cryptor: Cryptor, vaultPath: CloudPath, provider: CloudProvider, tmpDirURL: URL) async throws {
		let cleartextDirIdFileURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		try Data().write(to: cleartextDirIdFileURL)
		let ciphertextDirIdFileURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		try await cryptor.encryptContent(from: cleartextDirIdFileURL, to: ciphertextDirIdFileURL, progress: nil)
		try? FileManager.default.removeItem(at: cleartextDirIdFileURL)

		let rootDirPath = try VaultDBManager.getRootDirectoryPath(for: cryptor, vaultPath: vaultPath)
		let ciphertextDirIdFileCloudPath = rootDirPath.appendingPathComponent("dirid.c9r")
		_ = try? await provider.uploadFile(from: ciphertextDirIdFileURL, to: ciphertextDirIdFileCloudPath, mode: .createOnly)
		try? FileManager.default.removeItem(at: ciphertextDirIdFileURL)
	}

	// MARK: - Open Existing Vault

	// swiftlint:disable:next function_parameter_count
	public func createFromExisting(withVaultUID vaultUID: String, delegateAccountUID: String, downloadedVaultConfig: DownloadedVaultConfig, downloadedMasterkey: DownloadedMasterkeyFile, vaultItem: VaultItem, password: String) async throws {
		let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: delegateAccountUID))
		let vaultPath = vaultItem.vaultPath
		let vaultConfigMetadata = downloadedVaultConfig.metadata
		let vaultConfigToken = downloadedVaultConfig.token
		let masterkeyFile = downloadedMasterkey.masterkeyFile
		let masterkeyFileData = downloadedMasterkey.masterkeyFileData
		let masterkeyFileMetadata = downloadedMasterkey.metadata
		let masterkey = try masterkeyFile.unlock(passphrase: password)
		_ = try downloadedVaultConfig.vaultConfig.createVaultProvider(masterkey: masterkey, vaultPath: vaultPath, with: provider.delegate)
		let vaultConfigLastModifiedDate = vaultConfigMetadata.lastModifiedDate
		let masterkeyFileLastModifiedDate = masterkeyFileMetadata.lastModifiedDate
		let lastUpToDateCheck: Date = (vaultConfigLastModifiedDate ?? .distantPast) < (masterkeyFileLastModifiedDate ?? .distantPast) ? masterkeyFileLastModifiedDate! : vaultConfigLastModifiedDate ?? Date()
		let cachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: lastUpToDateCheck, masterkeyFileLastModifiedDate: masterkeyFileMetadata.lastModifiedDate, vaultConfigLastModifiedDate: vaultConfigMetadata.lastModifiedDate)
		try await addFileProviderDomain(forVaultUID: vaultUID, displayName: vaultItem.name)
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: vaultItem.name)
		try vaultAccountManager.saveNewAccount(vaultAccount)
		try vaultCache.cache(cachedVault)
		DDLogInfo("Opened existing vault \(vaultUID)")
	}

	public func getUnverifiedVaultConfig(delegateAccountUID: String, vaultItem: VaultItem) async throws -> DownloadedVaultConfig {
		let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: delegateAccountUID))
		let tmpDirURL = try AppTemporaryDirectory.makeScratchFolder()
		defer {
			try? FileManager.default.removeItem(at: tmpDirURL)
		}
		let localVaultConfigURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		let vaultPath = vaultItem.vaultPath
		let vaultConfigPath = vaultPath.appendingPathComponent("vault.cryptomator")
		let vaultConfigMetadata = try await provider.downloadFile(from: vaultConfigPath, to: localVaultConfigURL)
		let vaultConfigToken = try Data(contentsOf: localVaultConfigURL)
		let unverifiedVaultConfig = try UnverifiedVaultConfig.parse(vaultConfigToken)
		return DownloadedVaultConfig(vaultConfig: unverifiedVaultConfig, token: vaultConfigToken, metadata: vaultConfigMetadata)
	}

	public func downloadMasterkeyFile(delegateAccountUID: String, vaultItem: VaultItem) async throws -> DownloadedMasterkeyFile {
		let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: delegateAccountUID))
		let tmpDirURL = try AppTemporaryDirectory.makeScratchFolder()
		defer {
			try? FileManager.default.removeItem(at: tmpDirURL)
		}
		let localMasterkeyURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		let vaultPath = vaultItem.vaultPath
		let masterkeyPath = vaultPath.appendingPathComponent("masterkey.cryptomator")
		let masterkeyFileMetadata = try await provider.downloadFile(from: masterkeyPath, to: localMasterkeyURL)
		let masterkeyFileData = try Data(contentsOf: localMasterkeyURL)
		let masterkeyFile = try MasterkeyFile.withContentFromData(data: masterkeyFileData)
		return DownloadedMasterkeyFile(masterkeyFile: masterkeyFile, metadata: masterkeyFileMetadata, masterkeyFileData: masterkeyFileData)
	}

	public func addExistingHubVault(_ vault: ExistingHubVault) async throws {
		let delegateAccountUID = vault.delegateAccountUID
		let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: delegateAccountUID))
		let vaultItem = vault.vaultItem
		let downloadedVaultConfig = vault.downloadedVaultConfig
		let jweData = vault.jweData

		let vaultPath = vaultItem.vaultPath
		let vaultConfigMetadata = downloadedVaultConfig.metadata
		let vaultConfigToken = downloadedVaultConfig.token
		let jwe = try JWE(compactSerialization: jweData)
		let masterkey = try JWEHelper.decryptVaultKey(jwe: jwe, with: vault.privateKey)
		_ = try downloadedVaultConfig.vaultConfig.createVaultProvider(masterkey: masterkey, vaultPath: vaultPath, with: provider.delegate)
		let vaultUID = vault.vaultUID
		let cachedVault = CachedVault(vaultUID: vaultUID,
		                              masterkeyFileData: jweData,
		                              vaultConfigToken: vaultConfigToken,
		                              lastUpToDateCheck: Date(),
		                              masterkeyFileLastModifiedDate: nil,
		                              vaultConfigLastModifiedDate: vaultConfigMetadata.lastModifiedDate)
		try await addFileProviderDomain(forVaultUID: vaultUID, displayName: vaultItem.name)
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: vaultItem.name)
		try vaultAccountManager.saveNewAccount(vaultAccount)
		do {
			try vaultCache.cache(cachedVault)
		} catch {
			try vaultAccountManager.removeAccount(with: vaultUID)
			Task {
				try? await removeFileProviderDomain(withVaultUID: vaultUID)
			}
			throw error
		}
		DDLogInfo("Opened existing vault \(vaultUID)")
	}

	/**
	 Imports an existing legacy Vault.

	 Supported legacy vault formats are 6 & 7.

	 - Precondition: There is no `VaultAccount` for the `vaultUID` in the database yet.
	 - Precondition: A `CloudProviderAccount` with the `delegateAccountUID` exists in the database.
	 - Precondition: The masterkey file at `vaultItem.vaultPath.appendingPathComponent("masterkey.cryptomator")` exists in the cloud.
	 - Postcondition: The masterkey file is cached under the corresponding `vaultUID`.
	 - Postcondition: The passed `vaultUID`, `delegateAccountUID`, and `vaultItem.vaultPath` are stored as `VaultAccount` in the database.
	 */
	public func createLegacyFromExisting(withVaultUID vaultUID: String, delegateAccountUID: String, vaultItem: VaultItem, password: String) async throws {
		let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: delegateAccountUID))
		let tmpDirURL = try AppTemporaryDirectory.makeScratchFolder()
		defer {
			try? FileManager.default.removeItem(at: tmpDirURL)
		}
		let localMasterkeyURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		let vaultPath = vaultItem.vaultPath
		let masterkeyPath = vaultPath.appendingPathComponent("masterkey.cryptomator")
		do {
			let masterkeyFileMetadata = try await provider.downloadFile(from: masterkeyPath, to: localMasterkeyURL)
			let masterkeyFileData = try Data(contentsOf: localMasterkeyURL)
			let masterkeyFile = try MasterkeyFile.withContentFromData(data: masterkeyFileData)
			let masterkey = try masterkeyFile.unlock(passphrase: password)
			_ = try VaultProviderFactory.createLegacyVaultProvider(from: masterkey, vaultVersion: masterkeyFile.version, vaultPath: vaultPath, with: provider.delegate)
			let cachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: nil, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: masterkeyFileMetadata.lastModifiedDate, vaultConfigLastModifiedDate: nil)
			try await addFileProviderDomain(forVaultUID: vaultUID, displayName: vaultItem.name)
			let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: vaultItem.name)
			try vaultAccountManager.saveNewAccount(vaultAccount)
			try vaultCache.cache(cachedVault)
			DDLogInfo("Opened existing legacy vault \(vaultUID)")
		} catch {
			DDLogError("Opening existing legacy vault \(vaultUID) failed with error: \(error)")
			throw error
		}
	}

	// MARK: - Remove Vault Locally

	/**
	 - Precondition: A `VaultAccount` for the `vaultUID` exists in the database.
	 - Precondition: A `NSFileProviderDomain` with the `vaultUID` as `identifier` exists.
	 - Postcondition: The `VaultAccount` for the `vaultUID` was removed in the database.
	 - Postcondition: The password for the `vaultUID` was removed.
	 - Postcondition: There is no longer a masterkey cached in the keychain for the `vaultUID`.
	 - Postcondition: The returned task removes the `NSFileProviderDomain` with the `vaultUID` as `identifier` from the `NSFileProvider`.
	 */
	@discardableResult
	public func removeVault(withUID vaultUID: String) throws -> Task<Void, Never> {
		do {
			try passwordManager.removePassword(forVaultUID: vaultUID)
			try vaultAccountManager.removeAccount(with: vaultUID)
			try masterkeyCacheManager.removeCachedMasterkey(forVaultUID: vaultUID)
		} catch {
			DDLogError("Removing vault \(vaultUID) failed with error: \(error)")
			throw error
		}
		return Task {
			do {
				try await removeFileProviderDomain(withVaultUID: vaultUID)
				DDLogInfo("Removed vault \(vaultUID)")
			} catch {
				DDLogError("Removing vault \(vaultUID) failed with error: \(error)")
			}
		}
	}

	/**
	 Removes multiple vaults at once, handling database operations in a single transaction to avoid constraint violations.
	 - Precondition: `VaultAccount`s for the `vaultUIDs` exist in the database.
	 - Postcondition: All specified vaults are removed from the database, keychain, and FileProvider.
	 */
	@concurrent
	public func removeVaults(withUIDs vaultUIDs: [String]) async throws {
		guard !vaultUIDs.isEmpty else {
			return
		}
		do {
			// Remove passwords and cached masterkeys for all vaults
			for vaultUID in vaultUIDs {
				do {
					try passwordManager.removePassword(forVaultUID: vaultUID)
					try masterkeyCacheManager.removeCachedMasterkey(forVaultUID: vaultUID)
				} catch {
					DDLogError("Failed to remove password/masterkey for vault \(vaultUID): \(error)")
				}
			}

			// Remove all FileProvider domains
			for vaultUID in vaultUIDs {
				do {
					try await removeFileProviderDomain(withVaultUID: vaultUID)
				} catch {
					DDLogError("Failed to remove FileProvider domain for vault \(vaultUID): \(error)")
				}
			}

			// Remove all vault accounts in a single transaction
			try vaultAccountManager.removeAccounts(with: vaultUIDs)
			DDLogInfo("Removed \(vaultUIDs.count) vaults")
		} catch {
			DDLogError("Removing vaults failed with error: \(error)")
			throw error
		}
	}

	/**
	 Removes all unused FileProvider domains.

	 An unused FileProviderDomain is a domain that has no associated vault in the database.
	 An unused domain can be caused, for example, when the user reinstalls the app.
	 */
	public func removeAllUnusedFileProviderDomains() async throws {
		let vaults = try vaultAccountManager.getAllAccounts()
		let vaultUIDs = vaults.map { $0.vaultUID }
		let domains = try await NSFileProviderManager.domains()
		let unusedDomains = domains.filter { !vaultUIDs.contains($0.identifier.rawValue) }
		await removeUnusedDomainsFromFileProvider(unusedDomains)
	}

	@concurrent
	private func removeUnusedDomainsFromFileProvider(_ domains: [NSFileProviderDomain]) async {
		for domain in domains {
			do {
				try await removeFileProviderDomain(domain)
				DDLogInfo("Successfully removed the unused FileProvider domain: \(domain.identifier.rawValue)")
			} catch {
				DDLogError("Remove unused FileProvider domain: \(domain.identifier.rawValue) failed with error: \(error)")
			}
		}
	}

	/**
	 Removes all folders of vaults in the File Provider storage that have neither a vault in the database nor a FileProvider domain.

	 Such a folder is left behind, for example, when the removal of a vault is interrupted.
	 */
	public func removeAllUnusedDocumentStorageFolders() async throws {
		try await removeAllUnusedDocumentStorageFolders(in: NSFileProviderManager.default.documentStorageURL) {
			try await NSFileProviderManager.domains()
		}
	}

	/// Lists the folders first, so that it doesn't see the folder of a vault that is added meanwhile. A vault that was just added has its domain before its row in the database.
	@concurrent
	func removeAllUnusedDocumentStorageFolders(in documentStorageURL: URL, getDomains: @Sendable () async throws -> [NSFileProviderDomain]) async throws {
		let folders: [URL]
		do {
			folders = try FileManager.default.contentsOfDirectory(at: documentStorageURL, includingPropertiesForKeys: [.isDirectoryKey]).filter(\.isFolderNamedByUUID)
		} catch CocoaError.fileReadNoSuchFile {
			return
		}
		let domainFolderUIDs = try await getDomains().map(\.pathRelativeToDocumentStorage)
		let vaultUIDs = try vaultAccountManager.getAllAccounts().map(\.vaultUID)
		let usedFolderUIDs = Set(domainFolderUIDs + vaultUIDs)
		for folder in folders {
			let folderUID = folder.lastPathComponent
			guard !usedFolderUIDs.contains(folderUID) else {
				continue
			}
			do {
				try folder.removeWithImmutableFiles()
				DDLogInfo("Successfully removed the unused document storage folder: \(folderUID)")
			} catch {
				DDLogError("Remove unused document storage folder: \(folderUID) failed with error: \(error)")
			}
		}
	}

	// MARK: - Manual Unlock Vault

	/**
	 Manually unlock a cached vault via KEK.

	 The masterkey gets cached in the keychain if the corresponding Auto-Lock timeout is not `KeepUnlockedDuration.off`.
	 */
	public func manualUnlockVault(withUID vaultUID: String, kek: [UInt8]) throws -> CloudProvider {
		try throwIfRelinkNeeded(forVaultUID: vaultUID)
		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		// The masterkey file from before a conversion to Hub would still open the vault.
		guard !cachedVault.holdsHubConfig else {
			throw VaultProviderFactoryError.unsupportedVaultConfig
		}
		let masterkeyFile = try MasterkeyFile.withContentFromData(data: cachedVault.masterkeyFileData)
		let masterkey = try masterkeyFile.unlock(kek: kek)
		return try createVaultProvider(cachedVault: cachedVault, masterkey: masterkey, legacyVaultVersion: masterkeyFile.version)
	}

	public func manualUnlockVault(withUID vaultUID: String, rawKey: [UInt8]) throws -> CloudProvider {
		try throwIfRelinkNeeded(forVaultUID: vaultUID)
		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let masterkey = try Masterkey.createFromRaw(rawKey: rawKey)
		return try createVaultProvider(cachedVault: cachedVault, masterkey: masterkey, legacyVaultVersion: nil)
	}

	public func createVaultProvider(withUID vaultUID: String, masterkey: Masterkey) throws -> CloudProvider {
		try throwIfRelinkNeeded(forVaultUID: vaultUID)
		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		// A Hub vault caches its encrypted vault key in place of a masterkey file.
		let legacyVaultVersion = try cachedVault.vaultConfigToken == nil ? MasterkeyFile.withContentFromData(data: cachedVault.masterkeyFileData).version : nil
		return try createVaultProvider(cachedVault: cachedVault, masterkey: masterkey, legacyVaultVersion: legacyVaultVersion)
	}

	/// - Parameter legacyVaultVersion: Used only for a vault without a vault configuration. `nil` refuses such a vault.
	private func createVaultProvider(cachedVault: CachedVault, masterkey: Masterkey, legacyVaultVersion: Int?) throws -> CloudProvider {
		let vaultUID = cachedVault.vaultUID
		let vaultAccount = try vaultAccountManager.getAccount(with: vaultUID)
		// it's important to use the vaultUID as background URLSession identifier to avoid identifier collisions
		let provider = try providerManager.getBackgroundSessionProvider(with: vaultAccount.delegateAccountUID, sessionIdentifier: vaultUID)
		let decorator: CloudProvider
		if let vaultConfigToken = cachedVault.vaultConfigToken {
			decorator = try UnverifiedVaultConfig.parse(vaultConfigToken).createVaultProvider(masterkey: masterkey, vaultPath: vaultAccount.vaultPath, with: provider)
		} else if let legacyVaultVersion = legacyVaultVersion {
			decorator = try VaultProviderFactory.createLegacyVaultProvider(from: masterkey, vaultVersion: legacyVaultVersion, vaultPath: vaultAccount.vaultPath, with: provider)
		} else {
			throw VaultManagerError.vaultFolderNotFound
		}
		if masterkeyCacheHelper.shouldCacheMasterkey(forVaultUID: vaultUID) {
			try masterkeyCacheManager.cacheMasterkey(masterkey, forVaultUID: vaultUID)
		}
		return decorator
	}

	// MARK: - Relink Vault

	public func relinkNeed(forVaultUID vaultUID: String) -> VaultRelinkNeed? {
		do {
			let vaultAccount = try vaultAccountManager.getAccount(with: vaultUID)
			if try isOnLocalFileSystem(accountUID: vaultAccount.delegateAccountUID) {
				do {
					_ = try LocalFileSystemBookmarkManager.resolveBookmarkedRootURL(for: vaultAccount.delegateAccountUID)
				} catch LocalFileSystemBookmarkError.bookmarkNotFound {
					return .folderAccessLost
				}
			}
			let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
			guard cachedVault.vaultConfigToken == nil else {
				return nil
			}
			switch VaultDBManager.parseCachedKey(cachedVault.masterkeyFileData) {
			case let .masterkeyFile(version, _):
				return (version > 7 || cachedVault.vaultFolderNotFound) ? .folderNotFound : nil
			case .hubJWE:
				return .hubVaultFolderNotFound
			case .unknown:
				return nil
			}
		} catch {
			DDLogError("Checking whether vault \(vaultUID) needs a relink failed with error: \(error)")
			return nil
		}
	}

	public func checkRelinkTarget(forVaultUID vaultUID: String, provider: CloudProvider, vaultPath: CloudPath, localRootURL: URL?) async throws -> VaultRelinkTarget {
		let account = try vaultAccountManager.getAccount(with: vaultUID)
		try checkNoOtherVaultUsesRelinkTarget(account: account, vaultPath: vaultPath, localRootURL: localRootURL)
		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let provider = LocalizedCloudProviderDecorator(delegate: provider)
		let vaultConfigPath = vaultPath.appendingPathComponent("vault.cryptomator")
		if let cachedConfigToken = cachedVault.vaultConfigToken {
			let configToken = try await VaultDBManager.parseVaultConfigToken(VaultDBManager.downloadData(at: vaultConfigPath, provider: provider))?.token
			let match: VaultRelinkMatch = configToken == cachedConfigToken ? .match : .mismatch
			return VaultRelinkTarget(match: match, configToken: configToken, masterkeyFileData: nil)
		}
		switch VaultDBManager.parseCachedKey(cachedVault.masterkeyFileData) {
		case let .masterkeyFile(version, versionMac):
			let masterkeyFileData = try await VaultDBManager.downloadData(at: vaultPath.appendingPathComponent("masterkey.cryptomator"), provider: provider)
			guard let masterkeyFileData, VaultDBManager.parseCachedKey(masterkeyFileData) == .masterkeyFile(version: version, versionMac: versionMac) else {
				return VaultRelinkTarget(match: .mismatch, configToken: nil, masterkeyFileData: nil)
			}
			let configData = try await VaultDBManager.downloadData(at: vaultConfigPath, provider: provider)
			guard version > 7 else {
				return VaultRelinkTarget(match: configData == nil ? .match : .mismatch, configToken: nil, masterkeyFileData: masterkeyFileData)
			}
			let vaultConfig = VaultDBManager.parseVaultConfigToken(configData)
			let isSupportedMasterkeyFileVault = vaultConfig.map { VaultConfigHelper.getType(for: $0.config) == .masterkeyFile && VaultProviderFactory.isSupported(unverifiedVaultConfig: $0.config) } ?? false
			return VaultRelinkTarget(match: isSupportedMasterkeyFileVault ? .match : .mismatch, configToken: vaultConfig?.token, masterkeyFileData: masterkeyFileData)
		case .hubJWE, .unknown:
			return VaultRelinkTarget(match: .mismatch, configToken: nil, masterkeyFileData: nil)
		}
	}

	public func relinkCloudVault(account: VaultAccount, to targetVaultPath: CloudPath, validated: VaultRelinkTarget) async throws {
		let accountUID = account.delegateAccountUID
		let previousCachedVault = try vaultCache.getCachedVault(withVaultUID: account.vaultUID)
		var writes = [RelinkWrite]()
		if try isOnS3(accountUID: accountUID) {
			// The source entries stay, because a copy of the vault may still exist at the old path.
			writes.append {
				let copiedOperationIDs = try self.moveLeftoverLockManager.copyEntries(accountUID: accountUID, from: account.vaultPath, to: targetVaultPath)
				return { try self.moveLeftoverLockManager.removeEntries(copiedOperationIDs, accountUID: accountUID, vaultPath: targetVaultPath) }
			}
		}
		writes.append {
			try self.updateVaultAccount(account, vaultPath: targetVaultPath, vaultName: targetVaultPath.lastPathComponent)
			return { try self.vaultAccountManager.updateAccount(account) }
		}
		writes.append {
			try self.cacheRelinkedVault(previousCachedVault, validated: validated)
		}
		try performRelinkWrites(writes)
		DDLogInfo("Relinked vault \(account.vaultUID)")
		await updateFileProviderDomainAfterRelink(forVaultUID: account.vaultUID, displayName: targetVaultPath.lastPathComponent)
	}

	public func relinkLocalVault(account: VaultAccount, rootURL: URL, validated: VaultRelinkTarget) async throws {
		let accountUID = account.delegateAccountUID
		let previousCachedVault = try vaultCache.getCachedVault(withVaultUID: account.vaultUID)
		let previousBookmarkData = try LocalFileSystemBookmarkManager.getBookmarkData(for: accountUID)
		let vaultName = rootURL.lastPathComponent
		try performRelinkWrites([
			{
				try LocalFileSystemBookmarkManager.saveBookmarkForRootURL(rootURL, for: accountUID)
				return {
					if let previousBookmarkData {
						try LocalFileSystemBookmarkManager.restoreBookmarkData(previousBookmarkData, for: accountUID)
					} else {
						try LocalFileSystemBookmarkManager.removeBookmarkedRootURL(for: accountUID)
					}
				}
			},
			{
				// The bookmark now points at the vault folder itself, which rebases a vault created in the app from "/<name>" to "/".
				try self.updateVaultAccount(account, vaultPath: CloudPath("/"), vaultName: vaultName)
				return { try self.vaultAccountManager.updateAccount(account) }
			},
			{
				try self.cacheRelinkedVault(previousCachedVault, validated: validated)
			}
		])
		DDLogInfo("Relinked local vault \(account.vaultUID)")
		providerManager.providerShouldUpdate(with: accountUID)
		do {
			let localFileSystemType = LocalFileSystemBookmarkManager.getLocalFileSystemType(for: rootURL)
			try providerManager.accountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .localFileSystem(type: localFileSystemType)))
		} catch {
			DDLogError("Updating the type of local account \(accountUID) after a relink failed with error: \(error)")
		}
		await updateFileProviderDomainAfterRelink(forVaultUID: account.vaultUID, displayName: vaultName)
	}

	/**
	 Evicts the cached providers of the vault's account, because another process may have replaced its bookmark or credential since they were created.

	 Re-creating a background session provider is safe, because cloud-access-swift shares one `URLSession` per identifier for the life of the process and routes the callbacks of a running task to the provider that started it.
	 */
	public func providerShouldUpdate(forVaultUID vaultUID: String) {
		guard let delegateAccountUID = try? vaultAccountManager.getAccount(with: vaultUID).delegateAccountUID else {
			return
		}
		providerManager.providerShouldUpdate(with: delegateAccountUID)
	}

	private func checkNoOtherVaultUsesRelinkTarget(account: VaultAccount, vaultPath: CloudPath, localRootURL: URL?) throws {
		let otherAccounts = try vaultAccountManager.getAllAccounts().filter { $0.vaultUID != account.vaultUID }
		if otherAccounts.contains(where: { $0.delegateAccountUID == account.delegateAccountUID && $0.vaultPath == vaultPath }) {
			throw VaultAccountManagerError.vaultAccountAlreadyExists
		}
		guard let localRootURL else {
			return
		}
		for otherAccount in otherAccounts {
			guard (try? isOnLocalFileSystem(accountUID: otherAccount.delegateAccountUID)) == true,
			      let otherRootURL = try? LocalFileSystemBookmarkManager.resolveBookmarkedRootURL(for: otherAccount.delegateAccountUID) else {
				continue
			}
			let otherVaultURL = otherRootURL.appending(cloudPath: otherAccount.vaultPath)
			if VaultDBManager.isSameFileSystemObject(localRootURL, otherVaultURL, securityScopedRootURL: otherRootURL) {
				throw VaultAccountManagerError.vaultAccountAlreadyExists
			}
		}
	}

	private static func isSameFileSystemObject(_ url: URL, _ otherURL: URL, securityScopedRootURL: URL) -> Bool {
		let stopAccess = securityScopedRootURL.startAccessingSecurityScopedResource()
		defer {
			if stopAccess {
				securityScopedRootURL.stopAccessingSecurityScopedResource()
			}
		}
		if let identifier = fileResourceIdentifier(of: url), let otherIdentifier = fileResourceIdentifier(of: otherURL) {
			return identifier.isEqual(otherIdentifier)
		}
		return url.resolvingSymlinksInPath().standardizedFileURL.path == otherURL.resolvingSymlinksInPath().standardizedFileURL.path
	}

	private static func fileResourceIdentifier(of url: URL) -> (any NSCopying & NSSecureCoding & NSObjectProtocol)? {
		return try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
	}

	static func parseVaultConfigToken(_ token: Data?) -> (token: Data, config: UnverifiedVaultConfig)? {
		guard let token, let config = try? UnverifiedVaultConfig(token: token) else {
			return nil
		}
		return (token, config)
	}

	static func isHubConfig(_ token: Data?) -> Bool {
		return vaultConfigType(of: token) == .hub
	}

	static func vaultConfigType(of token: Data?) -> VaultConfigType? {
		return parseVaultConfigToken(token).map { VaultConfigHelper.getType(for: $0.config) }
	}

	static func downloadData(at cloudPath: CloudPath, provider: CloudProvider) async throws -> Data? {
		return try await downloadFile(at: cloudPath, provider: provider)?.data
	}

	private static func downloadFile(at cloudPath: CloudPath, provider: CloudProvider) async throws -> (data: Data, version: CloudItemVersion?)? {
		let tmpDirURL = try AppTemporaryDirectory.makeScratchFolder()
		defer {
			try? FileManager.default.removeItem(at: tmpDirURL)
		}
		let localURL = tmpDirURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		do {
			let metadata = try await provider.downloadFile(from: cloudPath, to: localURL)
			return try (Data(contentsOf: localURL), metadata.version)
		} catch where error.isItemNotFoundError {
			return nil
		}
	}

	private typealias RelinkWrite = () throws -> (() throws -> Void)

	private func performRelinkWrites(_ writes: [RelinkWrite]) throws {
		var undos = [() throws -> Void]()
		do {
			for write in writes {
				try undos.append(write())
			}
		} catch {
			for undo in undos.reversed() {
				do {
					try undo()
				} catch {
					DDLogError("Undoing a relink write failed with error: \(error)")
					// Undoing earlier writes past a failed undo would leave a state the forward path never passes through.
					break
				}
			}
			throw error
		}
	}

	private func cacheRelinkedVault(_ previousCachedVault: CachedVault, validated: VaultRelinkTarget) throws -> (() throws -> Void) {
		let relinkedCachedVault = CachedVault(vaultUID: previousCachedVault.vaultUID,
		                                      masterkeyFileData: validated.masterkeyFileData ?? previousCachedVault.masterkeyFileData,
		                                      vaultConfigToken: validated.configToken ?? previousCachedVault.vaultConfigToken,
		                                      lastUpToDateCheck: Date(),
		                                      masterkeyFileLastModifiedDate: nil,
		                                      vaultConfigLastModifiedDate: nil,
		                                      vaultFolderNotFound: false)
		try vaultCache.cache(relinkedCachedVault)
		return { try self.vaultCache.cache(previousCachedVault) }
	}

	private func updateFileProviderDomainAfterRelink(forVaultUID vaultUID: String, displayName: String) async {
		do {
			try await addFileProviderDomain(forVaultUID: vaultUID, displayName: displayName)
		} catch {
			DDLogError("Updating the File Provider domain of vault \(vaultUID) after a relink failed with error: \(error)")
		}
	}

	private func throwIfRelinkNeeded(forVaultUID vaultUID: String) throws {
		if let relinkNeed = relinkNeed(forVaultUID: vaultUID) {
			throw relinkNeed.error
		}
	}

	static func parseCachedKey(_ data: Data) -> CachedKeyKind {
		if (try? MasterkeyFile.withContentFromData(data: data)) != nil,
		   let header = try? JSONDecoder().decode(MasterkeyFileVersionHeader.self, from: data),
		   let versionMac = decodeVersionMac(header.versionMac) {
			return .masterkeyFile(version: header.version, versionMac: versionMac)
		}
		if (try? JWE(compactSerialization: data)) != nil {
			return .hubJWE
		}
		return .unknown
	}

	static func isMasterkeyFile(_ data: Data) -> Bool {
		guard case .masterkeyFile = parseCachedKey(data) else {
			return false
		}
		return true
	}

	/**
	 Decodes with the rules cryptolib-swift applies to `versionMac` when unlocking, which accept any number of trailing `=`.
	 */
	private static func decodeVersionMac(_ base64String: String) -> Data? {
		var unpadded = Substring(base64String)
		while unpadded.last == "=" {
			unpadded = unpadded.dropLast()
		}
		let padding = String(repeating: "=", count: (4 - unpadded.count % 4) % 4)
		guard let versionMac = Data(base64Encoded: unpadded + padding), versionMac.count == SHA256.byteCount else {
			return nil
		}
		return versionMac
	}

	// MARK: - Credential Repair

	public func credentialMissing(forVaultUID vaultUID: String) -> Bool {
		do {
			let vaultAccount = try vaultAccountManager.getAccount(with: vaultUID)
			return providerManager.credentialMissing(forAccountUID: vaultAccount.delegateAccountUID)
		} catch {
			DDLogError("Checking whether the credential of vault \(vaultUID) is missing failed with error: \(error)")
			return false
		}
	}

	public func checkLoginHoldsAccountVaults(accountUID: String, provider: CloudProvider) async throws -> [String] {
		let provider = LocalizedCloudProviderDecorator(delegate: provider)
		var foundSameVault = false
		var foundUnreadableVault = false
		var changedVaultNames = [String]()
		for vaultAccount in try vaultAccountManager.getAllAccounts() where vaultAccount.delegateAccountUID == accountUID {
			let configToken = try await readFileToCheckLogin("vault.cryptomator", of: vaultAccount, provider: provider)
			let masterkeyFile = try await readFileToCheckLogin("masterkey.cryptomator", of: vaultAccount, provider: provider)
			guard configToken.data != nil || masterkeyFile.data != nil else {
				if configToken.isReadable, masterkeyFile.isReadable {
					DDLogInfo("The login finds no vault at the path of vault \(vaultAccount.vaultUID)")
				} else {
					foundUnreadableVault = true
				}
				continue
			}
			let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultAccount.vaultUID)
			switch VaultDBManager.compare(cachedVault, configToken: configToken, masterkeyFile: masterkeyFile) {
			case .same:
				foundSameVault = true
			case .other:
				DDLogError("The login finds another vault at the path of vault \(vaultAccount.vaultUID)")
				throw CloudProviderAccountError.loginHoldsOtherVaults
			case .unreadable:
				foundUnreadableVault = true
			case .changed:
				DDLogInfo("The login finds changed files at the path of vault \(vaultAccount.vaultUID)")
				changedVaultNames.append(vaultAccount.vaultName)
			}
		}
		if foundSameVault {
			return []
		}
		guard !changedVaultNames.isEmpty || !foundUnreadableVault else {
			throw CloudProviderAccountError.vaultsUnreadable
		}
		return changedVaultNames
	}

	/// Holds no data for a missing and for an unreadable file.
	private typealias LoginCheckFile = (data: Data?, isReadable: Bool)

	private func readFileToCheckLogin(_ fileName: String, of vaultAccount: VaultAccount, provider: CloudProvider) async throws -> LoginCheckFile {
		do {
			let data = try await VaultDBManager.downloadData(at: vaultAccount.vaultPath.appendingPathComponent(fileName), provider: provider)
			return (data, true)
		} catch where !error.isNoInternetConnectionError && !error.isServerKeyChangedError {
			DDLogError("Reading a file of vault \(vaultAccount.vaultUID) to check a login failed with error: \(error)")
			return (nil, false)
		}
	}

	private enum LoginCheckMatch {
		case same
		case other
		case unreadable
		case changed
	}

	/// The unchanged config of a Hub vault decides alone, because a masterkey file next to it can be a leftover. Any other config proves nothing on its own, because the cache refreshes the config before the masterkey file.
	private static func compare(_ cachedVault: CachedVault, configToken: LoginCheckFile, masterkeyFile: LoginCheckFile) -> LoginCheckMatch {
		if cachedVault.holdsHubConfig, configToken.data == cachedVault.vaultConfigToken {
			return .same
		}
		if case let .masterkeyFile(cachedVersion, cachedVersionMac) = parseCachedKey(cachedVault.masterkeyFileData),
		   case let .masterkeyFile(version, versionMac) = masterkeyFile.data.map(parseCachedKey),
		   version == cachedVersion {
			return versionMac == cachedVersionMac ? .same : .other
		}
		guard configToken.isReadable, masterkeyFile.isReadable else {
			return .unreadable
		}
		return .changed
	}

	// MARK: - Move Vault

	public func moveVault(account: VaultAccount, to targetVaultPath: CloudPath) async throws {
		guard !targetVaultPath.contains(account.vaultPath) else {
			throw VaultManagerError.moveVaultInsideItself
		}
		let provider = try LocalizedCloudProviderDecorator(delegate: providerManager.getProvider(with: account.delegateAccountUID))
		let accountUID = account.delegateAccountUID
		let usesMoveLeftoverLock = try isOnS3(accountUID: accountUID)
		var copiedOperationIDs = [String]()
		var staleOperationIDs = [String]()
		if usesMoveLeftoverLock {
			copiedOperationIDs = try moveLeftoverLockManager.copyEntries(accountUID: accountUID, from: account.vaultPath, to: targetVaultPath)
			// The target can already hold entries from an earlier failed attempt or a move back.
			// The copy skips those the source also has, so `itemAlreadyExists` undoes only `copiedOperationIDs`.
			// Those the source lacks are stale and go once the vault is at the target.
			let sourceOperationIDs = try moveLeftoverLockManager.entries(accountUID: accountUID, vaultPath: account.vaultPath)
			staleOperationIDs = try moveLeftoverLockManager.entries(accountUID: accountUID, vaultPath: targetVaultPath).filter { !sourceOperationIDs.contains($0) }
		}
		do {
			try await provider.moveFolder(from: account.vaultPath, to: targetVaultPath)
		} catch let error as LocalizedCloudProviderError {
			switch error {
			case .moveCompletedWithSourceRemaining:
				// The leftovers at the old path are plain copies, which can be added as a vault again, so their entries stay.
				try await updateMovedVault(account, to: targetVaultPath)
				if usesMoveLeftoverLock {
					try moveLeftoverLockManager.removeEntries(staleOperationIDs, accountUID: accountUID, vaultPath: targetVaultPath)
				}
			case .itemAlreadyExists:
				if usesMoveLeftoverLock {
					try moveLeftoverLockManager.removeEntries(copiedOperationIDs, accountUID: accountUID, vaultPath: targetVaultPath)
				}
			default:
				break
			}
			throw error
		}
		try await updateMovedVault(account, to: targetVaultPath)
		if usesMoveLeftoverLock {
			try moveLeftoverLockManager.removeAllEntries(accountUID: accountUID, vaultPath: account.vaultPath)
			try moveLeftoverLockManager.removeEntries(staleOperationIDs, accountUID: accountUID, vaultPath: targetVaultPath)
		}
	}

	private func updateMovedVault(_ account: VaultAccount, to targetVaultPath: CloudPath) async throws {
		try updateVaultAccount(account, vaultPath: targetVaultPath, vaultName: targetVaultPath.lastPathComponent)
		try await addFileProviderDomain(forVaultUID: account.vaultUID, displayName: targetVaultPath.lastPathComponent)
	}

	private func updateVaultAccount(_ account: VaultAccount, vaultPath: CloudPath, vaultName: String) throws {
		let updatedVaultAccount = VaultAccount(vaultUID: account.vaultUID,
		                                       delegateAccountUID: account.delegateAccountUID,
		                                       vaultPath: vaultPath,
		                                       vaultName: vaultName)
		try vaultAccountManager.updateAccount(updatedVaultAccount)
	}

	// MARK: - Move Leftover Lock

	public func moveLeftoverLockBinding(forVaultUID vaultUID: String) throws -> MoveLeftoverLockBinding? {
		let vaultAccount = try vaultAccountManager.getAccount(with: vaultUID)
		guard try isOnS3(accountUID: vaultAccount.delegateAccountUID) else {
			return nil
		}
		return MoveLeftoverLockBinding(accountUID: vaultAccount.delegateAccountUID, vaultPath: vaultAccount.vaultPath)
	}

	private func isOnS3(accountUID: String) throws -> Bool {
		guard case .s3 = try providerManager.accountManager.getAccount(for: accountUID).cloudProviderType else {
			return false
		}
		return true
	}

	private func isOnLocalFileSystem(accountUID: String) throws -> Bool {
		guard case .localFileSystem = try providerManager.accountManager.getAccount(for: accountUID).cloudProviderType else {
			return false
		}
		return true
	}

	// MARK: - Change Passphrase

	public func verifyPassword(_ password: String, forVaultUID vaultUID: String) async throws {
		let masterkeyFileData = try await downloadMasterkeyFileDataIfReachable(forVaultUID: vaultUID) ?? vaultCache.getCachedVault(withVaultUID: vaultUID).masterkeyFileData
		_ = try await VaultDBManager.unlockMasterkeyFile(masterkeyFileData, password: password)
	}

	public func changePassphrase(oldPassphrase: String, newPassphrase: String, forVaultUID vaultUID: String) async throws {
		let masterkeyFileData = try await changeMasterkeyFile(forVaultUID: vaultUID) { currentMasterkeyFileData, vaultAccount, provider in
			guard let currentMasterkeyFileData else {
				throw LocalizedCloudProviderError.itemNotFound(cloudPath: vaultAccount.vaultPath.appendingPathComponent("masterkey.cryptomator"))
			}
			let masterkey = try await VaultDBManager.unlockMasterkeyFile(currentMasterkeyFileData, password: oldPassphrase)
			do {
				try await verifyVaultConfig(of: vaultAccount, with: masterkey, provider: provider)
			} catch RecoveryKeyError.wrongVault, RecoveryKeyLoaderError.keyNotVerified {
				throw VaultManagerError.filesMismatch
			}
			return try await createMasterkeyFile(from: currentMasterkeyFileData, oldPassphrase: oldPassphrase, newPassphrase: newPassphrase)
		}
		postProcessChangePassphrase(masterkeyFileData: masterkeyFileData, forVaultUID: vaultUID, newPassphrase: newPassphrase)
	}

	public func verifyRecoveryKey(_ masterkey: Masterkey, forVaultUID vaultUID: String) async throws {
		let vaultAccount = try vaultAccountManager.getAccount(with: vaultUID)
		try await verifyVaultConfig(of: vaultAccount, with: masterkey, provider: providerManager.getUpdatedProvider(with: vaultAccount.delegateAccountUID))
	}

	public func resetPassphrase(masterkey: Masterkey, newPassphrase: String, forVaultUID vaultUID: String) async throws {
		let masterkeyFileData = try await changeMasterkeyFile(forVaultUID: vaultUID) { currentMasterkeyFileData, vaultAccount, provider in
			try await verifyVaultConfig(of: vaultAccount, with: masterkey, provider: provider)
			if case let .masterkeyFile(version, versionMac) = currentMasterkeyFileData.map(VaultDBManager.parseCachedKey), let version = UInt32(exactly: version), !masterkey.isValidVersionMac(versionMac, for: version) {
				throw RecoveryKeyLoaderError.keyNotVerified
			}
			return try await createMasterkeyFile(from: masterkey, passphrase: newPassphrase)
		}
		postProcessChangePassphrase(masterkeyFileData: masterkeyFileData, forVaultUID: vaultUID, newPassphrase: newPassphrase)
	}

	/**
	 Replaces the masterkey file. If the provider reports versions, it does so only while the file is still the one that `createNewData` has checked.

	 Starts over once if the upload is refused or the download can be outdated. A refused upload doesn't prove that another device has replaced the file, because some services also refuse it when the upload session has expired.

	 - Parameter createNewData: Checks the current contents, which are `nil` if there is no masterkey file, and returns the new ones.
	 - Returns: The contents that are in the cloud now.
	 */
	private func changeMasterkeyFile(forVaultUID vaultUID: String, createNewData: (_ currentData: Data?, VaultAccount, CloudProvider) async throws -> Data) async throws -> Data {
		let vaultAccount = try vaultAccountManager.getAccount(with: vaultUID)
		let masterkeyPath = vaultAccount.vaultPath.appendingPathComponent("masterkey.cryptomator")
		let tmpDirURL = try AppTemporaryDirectory.makeScratchFolder()
		defer {
			try? FileManager.default.removeItem(at: tmpDirURL)
		}
		var refusedData: Data?
		for _ in 0 ..< 2 {
			let provider = try providerManager.getUpdatedProvider(with: vaultAccount.delegateAccountUID)
			let currentFile = try await VaultDBManager.downloadFile(at: masterkeyPath, provider: provider)
			guard let mode = try await uploadMode(forReplacing: currentFile, at: masterkeyPath, provider: provider) else {
				DDLogInfo("The downloaded masterkey file of vault \(vaultUID) can be outdated")
				continue
			}
			if let refusedData, currentFile?.data == refusedData {
				DDLogInfo("The masterkey file of vault \(vaultUID) has reached the cloud although its upload was refused")
				return refusedData
			}
			let newData = try await createNewData(currentFile?.data, vaultAccount, provider)
			if let currentFile {
				try await uploadMasterkeyFileBackup(currentFile.data, vaultPath: vaultAccount.vaultPath, provider: provider, tmpDirURL: tmpDirURL)
			}
			do {
				try await replaceMasterkeyFile(of: vaultAccount, with: newData, mode: mode, provider: provider, tmpDirURL: tmpDirURL)
				return newData
			} catch LocalizedCloudProviderError.itemAlreadyExists where mode != .replace {
				// With `.replace`, the error doesn't mean another version of the file, so starting over wouldn't help.
				DDLogInfo("The cloud refused to replace the masterkey file of vault \(vaultUID)")
				refusedData = newData
			}
		}
		throw VaultManagerError.passwordChangeNotConfirmed
	}

	/// Returns `nil` if the downloaded contents can be outdated. The pCloud provider leaves the version out of the download then, but a lookup still reports one. If the lookup has none either, the provider can't make an upload depend on the version.
	private func uploadMode(forReplacing currentFile: (data: Data, version: CloudItemVersion?)?, at cloudPath: CloudPath, provider: CloudProvider) async throws -> CloudUploadMode? {
		guard let currentFile else {
			return .createOnly
		}
		if let version = currentFile.version {
			return .replaceVersion(version)
		}
		return try await provider.fetchItemMetadata(at: cloudPath).version == nil ? .replace : nil
	}

	private func downloadMasterkeyFileDataIfReachable(forVaultUID vaultUID: String) async throws -> Data? {
		do {
			let vaultAccount = try vaultAccountManager.getAccount(with: vaultUID)
			let provider = try providerManager.getUpdatedProvider(with: vaultAccount.delegateAccountUID)
			return try await VaultDBManager.downloadData(at: vaultAccount.vaultPath.appendingPathComponent("masterkey.cryptomator"), provider: provider)
		} catch where error.isTransientConnectivityError || error.relinkNeed == .folderAccessLost {
			DDLogInfo("Downloading the masterkey file of vault \(vaultUID) failed, using the cached one instead (\(error))")
			return nil
		}
	}

	private func verifyVaultConfig(of vaultAccount: VaultAccount, with masterkey: Masterkey, provider: CloudProvider) async throws {
		let vaultConfigPath = vaultAccount.vaultPath.appendingPathComponent("vault.cryptomator")
		guard let vaultConfigToken = try await VaultDBManager.downloadData(at: vaultConfigPath, provider: provider) else {
			throw LocalizedCloudProviderError.itemNotFound(cloudPath: vaultConfigPath)
		}
		guard let vaultConfig = VaultDBManager.parseVaultConfigToken(vaultConfigToken)?.config, VaultConfigHelper.getType(for: vaultConfig) == .masterkeyFile else {
			throw RecoveryKeyLoaderError.keyNotVerified
		}
		guard VaultProviderFactory.isSupported(unverifiedVaultConfig: vaultConfig) else {
			throw VaultProviderFactoryError.unsupportedVaultConfig
		}
		guard (try? vaultConfig.verify(rawKey: masterkey.rawKey)) != nil else {
			throw RecoveryKeyError.wrongVault
		}
	}

	@concurrent
	private static func unlockMasterkeyFile(_ masterkeyFileData: Data, password: String) async throws -> Masterkey {
		return try MasterkeyFile.withContentFromData(data: masterkeyFileData).unlock(passphrase: password)
	}

	@concurrent
	private func createMasterkeyFile(from masterkey: Masterkey, passphrase: String) async throws -> Data {
		return try exportMasterkey(masterkey, vaultVersion: VaultDBManager.fakeVaultVersion, password: passphrase)
	}

	@concurrent
	private func createMasterkeyFile(from masterkeyFileData: Data, oldPassphrase: String, newPassphrase: String) async throws -> Data {
		return try changePassphrase(masterkeyFileData: masterkeyFileData, oldPassphrase: oldPassphrase, newPassphrase: newPassphrase)
	}

	private func postProcessChangePassphrase(masterkeyFileData: Data, forVaultUID vaultUID: String, newPassphrase: String) {
		do {
			// The date in the cloud can already belong to a file that another device has written since. Without a date, the next refresh downloads the file.
			try vaultCache.setMasterkeyFileData(masterkeyFileData, forVaultUID: vaultUID, lastModifiedDate: nil)
			if try passwordManager.hasPassword(forVaultUID: vaultUID) {
				try passwordManager.setPassword(newPassphrase, forVaultUID: vaultUID)
			}
		} catch {
			// The uploaded masterkey file already makes the new password the valid one.
			DDLogError("Updating the local copies after changing the password of vault \(vaultUID) failed with error: \(error)")
		}
	}

	public func recoverMissingFileProviderDomains() async throws {
		let vaults = try vaultAccountManager.getAllAccounts()
		let domains = try await NSFileProviderManager.domains()
		let domainIdentifiers = domains.map { $0.identifier.rawValue }
		let vaultsWithMissingDomains = vaults.filter { !domainIdentifiers.contains($0.vaultUID) }
		await recoverFileProviderDomains(for: vaultsWithMissingDomains)
	}

	// MARK: - Internal

	static func getRootDirectoryPath(for cryptor: Cryptor, vaultPath: CloudPath) throws -> CloudPath {
		let digest = try cryptor.encryptDirId(Data())
		let i = digest.index(digest.startIndex, offsetBy: 2)
		return vaultPath.appendingPathComponent("d/\(digest[..<i])/\(digest[i...])")
	}

	func exportMasterkey(_ masterkey: Masterkey, vaultVersion: Int, password: String) throws -> Data {
		return try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: vaultVersion, passphrase: password)
	}

	func changePassphrase(masterkeyFileData: Data, oldPassphrase: String, newPassphrase: String) throws -> Data {
		return try MasterkeyFile.changePassphrase(masterkeyFileData: masterkeyFileData, oldPassphrase: oldPassphrase, newPassphrase: newPassphrase)
	}

	func removeFileProviderDomain(withVaultUID vaultUID: String) async throws {
		let domainForVault = try await getFileProviderDomain(forVaultUID: vaultUID)
		try await removeFileProviderDomain(domainForVault)
	}

	private func removeFileProviderDomain(_ domain: NSFileProviderDomain) async throws {
		try await NSFileProviderManager.remove(domain)
		let documentStorageURL = NSFileProviderManager.default.documentStorageURL
		let domainDocumentStorageURL = documentStorageURL.appendingPathComponent(domain.pathRelativeToDocumentStorage)
		// In one step, so that a download or an import that ends meanwhile can't add a file.
		let removedFolderURL = documentStorageURL.appendingPathComponent(UUID().uuidString)
		try FileManager.default.moveItem(at: domainDocumentStorageURL, to: removedFolderURL)
		try removedFolderURL.removeWithImmutableFiles()
	}

	private func getFileProviderDomain(forVaultUID vaultUID: String) async throws -> NSFileProviderDomain {
		let domains = try await NSFileProviderManager.domains()
		guard let domainForVault = domains.first(where: { $0.identifier.rawValue == vaultUID }) else {
			throw VaultManagerError.fileProviderDomainNotFound
		}
		return domainForVault
	}

	func addFileProviderDomain(forVaultUID vaultUID: String, displayName: String) async throws {
		let domain = NSFileProviderDomain(vaultUID: vaultUID, displayName: displayName)
		try await NSFileProviderManager.add(domain)
	}

	@concurrent
	private func recoverFileProviderDomains(for vaults: [VaultAccount]) async {
		for vault in vaults {
			do {
				try await addFileProviderDomain(forVaultUID: vault.vaultUID, displayName: vault.vaultName)
				DDLogInfo("Successfully recovered FileProvider domain for vault: \(vault.vaultUID)")
			} catch {
				DDLogError("Recover FileProvider domain for vault: \(vault.vaultUID) failed with error: \(error)")
			}
		}
	}
}

public extension VaultConfig {
	static func createForNewVault() -> VaultConfig {
		return createNew(format: 8, cipherCombo: .sivGcm, shorteningThreshold: 220)
	}
}

public extension NSFileProviderDomain {
	convenience init(vaultUID: String, displayName: String) {
		self.init(identifier: NSFileProviderDomainIdentifier(vaultUID), displayName: displayName)
	}

	convenience init(identifier: NSFileProviderDomainIdentifier, displayName: String) {
		self.init(identifier: identifier, displayName: displayName, pathRelativeToDocumentStorage: identifier.rawValue)
	}

	/**
	 Creates a NSFileProviderDomain from a `NSFileProviderDomainIdentifier` where the `pathRelativeToDocumentStorage` equals to the raw value of the given `identifier` and an empty `displayName`.
	 */
	convenience init(identifier: NSFileProviderDomainIdentifier) {
		self.init(identifier: identifier, displayName: "")
	}
}

public struct DownloadedVaultConfig {
	public let vaultConfig: UnverifiedVaultConfig
	let token: Data
	let metadata: CloudItemMetadata
}

public struct DownloadedMasterkeyFile {
	let masterkeyFile: MasterkeyFile
	let metadata: CloudItemMetadata
	let masterkeyFileData: Data
}

enum CachedKeyKind: Equatable {
	case masterkeyFile(version: Int, versionMac: Data)
	case hubJWE
	case unknown
}

public extension CachedVault {
	var holdsHubConfig: Bool {
		return VaultDBManager.isHubConfig(vaultConfigToken)
	}

	/// A moved Hub vault has no cached config, but its cached key still identifies it as a Hub vault.
	var holdsHubKey: Bool {
		return VaultDBManager.parseCachedKey(masterkeyFileData) == .hubJWE
	}
}

private struct MasterkeyFileVersionHeader: Decodable {
	let version: Int
	let versionMac: String
}

struct PayloadMasterkey: Codable {
	let key: String
}
