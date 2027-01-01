//
//  VaultManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Philipp Schmid on 02.11.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptoKit
import CryptomatorCloudAccessSFTP
import Foundation
import GRDB
import LocalAuthentication
import XCTest
@testable import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore
@testable import CryptomatorCryptoLib

/// @unchecked Sendable: test double, never touched concurrently
private final class VaultManagerMock: VaultDBManager, @unchecked Sendable {
	var removedVaultUIDs = [String]()
	var addedFileProviderDomainDisplayName = [String: String]()
	var addFileProviderDomainError: Error?

	override func exportMasterkey(_ masterkey: Masterkey, vaultVersion: Int, password: String) throws -> Data {
		return try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: vaultVersion, passphrase: password, pepper: [UInt8](), scryptCostParam: 2)
	}

	override func changePassphrase(masterkeyFileData: Data, oldPassphrase: String, newPassphrase: String) throws -> Data {
		return try MasterkeyFile.changePassphrase(masterkeyFileData: masterkeyFileData, oldPassphrase: oldPassphrase, newPassphrase: newPassphrase, pepper: [UInt8](), scryptCostParam: 2)
	}

	override func removeFileProviderDomain(withVaultUID vaultUID: String) async throws {
		removedVaultUIDs.append(vaultUID)
	}

	override func addFileProviderDomain(forVaultUID vaultUID: String, displayName: String) async throws {
		if let addFileProviderDomainError {
			throw addFileProviderDomainError
		}
		addedFileProviderDomainDisplayName[vaultUID] = displayName
	}
}

/// @unchecked Sendable: test double, never touched concurrently
class CloudProviderManagerMock: CloudProviderDBManager, @unchecked Sendable {
	let webDAVCredentialManagerMock: ServerCredentialManagerMock<WebDAVCredential>
	var getProviderError: Error?
	private(set) var backgroundSessionIdentifiers = [String]()
	private(set) var updatedAccountUIDs = [String]()
	private let provider: CloudProvider

	init(provider: CloudProvider, accountManager: CloudProviderAccountDBManager) {
		let webDAVCredentialManagerMock = ServerCredentialManagerMock<WebDAVCredential>()
		self.webDAVCredentialManagerMock = webDAVCredentialManagerMock
		self.provider = provider
		super.init(accountManager: accountManager, s3CredentialManager: S3CredentialManagerTypeMock(), webDAVCredentialManager: webDAVCredentialManagerMock)
	}

	override func getProvider(with _: String) throws -> CloudProvider {
		if let getProviderError {
			throw getProviderError
		}
		return provider
	}

	override func getBackgroundSessionProvider(with _: String, sessionIdentifier: String) throws -> CloudProvider {
		backgroundSessionIdentifiers.append(sessionIdentifier)
		return provider
	}

	override func providerShouldUpdate(with accountUID: String) {
		updatedAccountUIDs.append(accountUID)
	}
}

/// Returns a provider that still serves files from before another device replaced them, until the account's providers are evicted.
/// @unchecked Sendable: test double, never touched concurrently
final class StaleCloudProviderManagerMock: CloudProviderManagerMock, @unchecked Sendable {
	private let staleProvider: CloudProvider

	init(staleProvider: CloudProvider, provider: CloudProvider, accountManager: CloudProviderAccountDBManager) {
		self.staleProvider = staleProvider
		super.init(provider: provider, accountManager: accountManager)
	}

	override func getProvider(with accountUID: String) throws -> CloudProvider {
		_ = try accountManager.getAccount(for: accountUID)
		return try updatedAccountUIDs.contains(accountUID) ? super.getProvider(with: accountUID) : staleProvider
	}
}

class VaultManagerTests: XCTestCase {
	var manager: VaultDBManager!
	var accountManager: VaultAccountManager!
	var providerManager: CloudProviderManagerMock!
	var providerAccountManager: CloudProviderAccountDBManager!
	var vaultCacheMock: VaultCacheMock!
	var passwordManagerMock: VaultPasswordManagerMock!
	var masterkeyCacheManagerMock: MasterkeyCacheManagerMock!
	var masterkeyCacheHelperMock: MasterkeyCacheHelperMock!
	var cloudProviderMock: CloudProviderMock!
	var moveLeftoverLockManager: MoveLeftoverLockDBManager!
	let vaultUID = "VaultUID-12345"
	let passphrase = "PW"
	let delegateAccountUID = UUID().uuidString
	let vaultPath = CloudPath("/Vault/")
	lazy var vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
	var masterkey: Masterkey!
	let masterkeyFileLastModifiedDate = Date(timeIntervalSince1970: 100)
	let vaultConfigLastModifiedDate = Date(timeIntervalSince1970: 200)

	override func setUpWithError() throws {
		masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		cloudProviderMock = CloudProviderMock()

		providerAccountManager = CloudProviderAccountDBManager()
		providerManager = CloudProviderManagerMock(provider: cloudProviderMock, accountManager: providerAccountManager)
		accountManager = VaultAccountDBManager()
		vaultCacheMock = VaultCacheMock()
		passwordManagerMock = VaultPasswordManagerMock()
		masterkeyCacheManagerMock = MasterkeyCacheManagerMock()
		masterkeyCacheHelperMock = MasterkeyCacheHelperMock()
		masterkeyCacheHelperMock.shouldCacheMasterkeyForVaultUIDReturnValue = false
		moveLeftoverLockManager = MoveLeftoverLockDBManager()
		manager = VaultManagerMock(providerManager: providerManager, vaultAccountManager: accountManager, vaultCache: vaultCacheMock, passwordManager: passwordManagerMock, masterkeyCacheManager: masterkeyCacheManagerMock, masterkeyCacheHelper: masterkeyCacheHelperMock, moveLeftoverLockManager: moveLeftoverLockManager)
	}

	func testCreateNewVault() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		try providerAccountManager.saveNewAccount(account)

		let vaultConfig = VaultConfig.createForNewVault()
		let recoveryKey = try await manager.createNewVault(withVaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: vaultPath, vaultConfig: vaultConfig, password: "pw")
		XCTAssertEqual(vaultPath.path, cloudProviderMock.createdFolders[0])
		XCTAssertEqual(CloudPath("/Vault/d").path, cloudProviderMock.createdFolders[1])
		XCTAssertTrue(cloudProviderMock.createdFolders[2].hasPrefix(CloudPath("/Vault/d/").path) && cloudProviderMock.createdFolders[2].count == 11)
		XCTAssertTrue(cloudProviderMock.createdFolders[3].hasPrefix(cloudProviderMock.createdFolders[2] + "/") && cloudProviderMock.createdFolders[3].count == 42)

		let uploadedMasterkeyFile = try MasterkeyFile.withContentFromData(data: getUploadedMasterkeyFileData())
		XCTAssertEqual(999, uploadedMasterkeyFile.version)
		let uploadedMasterkey = try uploadedMasterkeyFile.unlock(passphrase: "pw")
		let expectedRecoveryKey = await RecoveryKeyEncoder.encode(rawKey: uploadedMasterkey.rawKey)
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
		XCTAssert(passwordManagerMock.savedPasswords.isEmpty)

		let vaultAccount = try accountManager.getAccount(with: vaultUID)
		XCTAssertEqual(vaultUID, vaultAccount.vaultUID)
		XCTAssertEqual(delegateAccountUID, vaultAccount.delegateAccountUID)
		XCTAssertEqual(vaultPath, vaultAccount.vaultPath)
		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}
		XCTAssertEqual(1, managerMock.addedFileProviderDomainDisplayName.count)
		XCTAssertEqual(vaultPath.lastPathComponent, managerMock.addedFileProviderDomainDisplayName[vaultUID])

		let cachedVault = try getCachedVaultFromMock(withVaultUID: vaultUID)
		let cachedMasterkeyFile = try MasterkeyFile.withContentFromData(data: cachedVault.masterkeyFileData)
		let cachedMasterkey = try cachedMasterkeyFile.unlock(passphrase: "pw")
		XCTAssertEqual(uploadedMasterkey, cachedMasterkey)

		let uploadedVaultConfigToken = try getUploadedVaultConfigData()
		guard let savedVaultConfigToken = cachedVault.vaultConfigToken else {
			XCTFail("savedVaultConfigToken is nil")
			return
		}
		XCTAssertEqual(uploadedVaultConfigToken, savedVaultConfigToken)
		let savedVaultConfig = try VaultConfig.load(token: savedVaultConfigToken, rawKey: uploadedMasterkey.rawKey)
		XCTAssertEqual(vaultConfig.id, savedVaultConfig.id)
		XCTAssertEqual(.sivGcm, savedVaultConfig.cipherCombo)
		XCTAssertEqual(8, savedVaultConfig.format)
		XCTAssertEqual(220, savedVaultConfig.shorteningThreshold)

		let uploadedRootDirIdFile = try getUploadedData(at: CloudPath(cloudProviderMock.createdFolders[3]).appendingPathComponent("dirid.c9r"))
		XCTAssertEqual(68, uploadedRootDirIdFile.count)
		XCTAssertEqual([.createOnly, .createOnly, .createOnly], cloudProviderMock.uploadFileFromToModeReceivedInvocations.map(\.mode))
		assertLocalFilesInRemovedScratchFolders(expectedFolderCount: 1)
	}

	func testCreateNewVaultClearsStaleLocks() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom)))
		_ = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))

		try await manager.createNewVault(withVaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultConfig: .createForNewVault(), password: "pw")
		XCTAssert(try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath).isEmpty)
	}

	func testMoveLeftoverLockBinding() throws {
		let s3AccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: s3AccountUID, cloudProviderType: .s3(type: .custom)))
		try accountManager.saveNewAccount(VaultAccount(vaultUID: "S3Vault", delegateAccountUID: s3AccountUID, vaultPath: vaultPath, vaultName: "Vault"))
		let dropboxAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: dropboxAccountUID, cloudProviderType: .dropbox))
		try accountManager.saveNewAccount(VaultAccount(vaultUID: "DropboxVault", delegateAccountUID: dropboxAccountUID, vaultPath: vaultPath, vaultName: "Vault"))

		XCTAssertEqual(MoveLeftoverLockBinding(accountUID: s3AccountUID, vaultPath: vaultPath), try manager.moveLeftoverLockBinding(forVaultUID: "S3Vault"))
		XCTAssertNil(try manager.moveLeftoverLockBinding(forVaultUID: "DropboxVault"))
	}

	func testCreateFromExisting() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		try providerAccountManager.saveNewAccount(account)
		let vaultPath = CloudPath("/ExistingVault/")
		let masterkeyPath = vaultPath.appendingPathComponent("masterkey.cryptomator")
		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}

		cloudProviderMock.filesToDownload[masterkeyPath.path] = try managerMock.exportMasterkey(masterkey, vaultVersion: 999, password: "pw")
		cloudProviderMock.cloudMetadata[masterkeyPath.path] = CloudItemMetadata(name: masterkeyPath.lastPathComponent, cloudPath: masterkeyPath, itemType: .file, lastModifiedDate: masterkeyFileLastModifiedDate, size: nil)

		let vaultConfigPath = vaultPath.appendingPathComponent("vault.cryptomator")
		let vaultConfigID = "ABB9F673-F3E8-41A7-A43B-D29F5DA65068"
		let vaultConfig = VaultConfig(id: vaultConfigID, format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		let token = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)
		cloudProviderMock.filesToDownload[vaultConfigPath.path] = token
		cloudProviderMock.cloudMetadata[vaultConfigPath.path] = CloudItemMetadata(name: vaultConfigPath.lastPathComponent, cloudPath: vaultConfigPath, itemType: .file, lastModifiedDate: vaultConfigLastModifiedDate, size: nil)

		let vaultDetails = VaultDetails(name: "ExistingVault", vaultPath: vaultPath)
		let downloadedVaultConfig = try await manager.getUnverifiedVaultConfig(delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails)
		let downloadedMasterkey = try await manager.downloadMasterkeyFile(delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails)
		try await manager.createFromExisting(withVaultUID: vaultUID, delegateAccountUID: delegateAccountUID, downloadedVaultConfig: downloadedVaultConfig, downloadedMasterkey: downloadedMasterkey, vaultItem: vaultDetails, password: "pw")
		let vaultAccount = try accountManager.getAccount(with: vaultUID)
		XCTAssertEqual(vaultUID, vaultAccount.vaultUID)
		XCTAssertEqual(delegateAccountUID, vaultAccount.delegateAccountUID)
		XCTAssertEqual(vaultPath, vaultAccount.vaultPath)
		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}
		let cachedVault = try getCachedVaultFromMock(withVaultUID: vaultUID)
		XCTAssertEqual(masterkeyFileLastModifiedDate, cachedVault.masterkeyFileLastModifiedDate)
		XCTAssertEqual(vaultConfigLastModifiedDate, cachedVault.vaultConfigLastModifiedDate)

		XCTAssertEqual(1, managerMock.addedFileProviderDomainDisplayName.count)
		XCTAssertEqual(vaultPath.lastPathComponent, managerMock.addedFileProviderDomainDisplayName[vaultUID])

		guard let savedVaultConfigToken = cachedVault.vaultConfigToken else {
			XCTFail("savedVaultConfigToken is nil")
			return
		}
		XCTAssertEqual(token, savedVaultConfigToken)
		let savedVaultConfig = try VaultConfig.load(token: savedVaultConfigToken, rawKey: masterkey.rawKey)
		XCTAssertEqual(vaultConfigID, savedVaultConfig.id)
		XCTAssertEqual(220, savedVaultConfig.shorteningThreshold)
		XCTAssertEqual(.sivCtrMac, savedVaultConfig.cipherCombo)
		XCTAssertEqual(8, savedVaultConfig.format)
		XCTAssert(passwordManagerMock.savedPasswords.isEmpty)
	}

	func testGetUnverifiedVaultConfig() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox))
		let vaultPath = CloudPath("/ExistingVault/")
		let token = try createVaultConfigToken()
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("vault.cryptomator").path] = token

		let downloadedVaultConfig = try await manager.getUnverifiedVaultConfig(delegateAccountUID: delegateAccountUID, vaultItem: VaultDetails(name: "ExistingVault", vaultPath: vaultPath))
		XCTAssertEqual(token, downloadedVaultConfig.token)
		assertLocalFilesInRemovedScratchFolders()
	}

	func testGetUnverifiedVaultConfigFailsWithDamagedFile() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox))
		let vaultPath = CloudPath("/ExistingVault/")
		let tokenWithoutConfig = ["{\"alg\":\"HS256\"}", "{}", "signature"].map { Data($0.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") }.joined(separator: ".")
		for damagedToken in ["", "malformed", tokenWithoutConfig] {
			cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("vault.cryptomator").path] = Data(damagedToken.utf8)

			await XCTAssertThrowsAsyncError(try await manager.getUnverifiedVaultConfig(delegateAccountUID: delegateAccountUID, vaultItem: VaultDetails(name: "ExistingVault", vaultPath: vaultPath))) { error in
				XCTAssertEqual(.unreadable, error as? VaultConfigFileError)
			}
		}
	}

	func testCreateFromExistingFailsWithVaultConfigOfOtherKey() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox))
		let vaultPath = CloudPath("/ExistingVault/")
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = try exportMasterkey(masterkey, vaultVersion: 999)
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("vault.cryptomator").path] = try createVaultConfigToken(masterkey: Masterkey.createNew())
		let vaultDetails = VaultDetails(name: "ExistingVault", vaultPath: vaultPath)
		let downloadedVaultConfig = try await manager.getUnverifiedVaultConfig(delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails)
		let downloadedMasterkey = try await manager.downloadMasterkeyFile(delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails)

		await XCTAssertThrowsAsyncError(try await manager.createFromExisting(withVaultUID: vaultUID, delegateAccountUID: delegateAccountUID, downloadedVaultConfig: downloadedVaultConfig, downloadedMasterkey: downloadedMasterkey, vaultItem: vaultDetails, password: passphrase)) { error in
			XCTAssertEqual(.keyMismatch, error as? VaultConfigFileError)
		}
	}

	func testAddExistingHubVaultFailsWithVaultConfigOfOtherKey() async throws {
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox))
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("vault.cryptomator").path] = try createVaultConfigToken(keyId: "hub+https://example.com/api/vaults/1", masterkey: Masterkey.createNew())
		let vaultDetails = VaultDetails(name: "Vault", vaultPath: vaultPath)
		let downloadedVaultConfig = try await manager.getUnverifiedVaultConfig(delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails)
		let hubVault = try ExistingHubVault(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, jweData: Data(HubTestFixtures.unlockResponseVaultKey.utf8), privateKey: .init(pemRepresentation: HubTestFixtures.unlockResponsePrivateKey), vaultItem: vaultDetails, downloadedVaultConfig: downloadedVaultConfig)

		await XCTAssertThrowsAsyncError(try await manager.addExistingHubVault(hubVault)) { error in
			XCTAssertEqual(.keyMismatch, error as? VaultConfigFileError)
		}

		XCTAssertThrowsError(try accountManager.getAccount(with: vaultUID))
		XCTAssert(try XCTUnwrap(manager as? VaultManagerMock).addedFileProviderDomainDisplayName.isEmpty)
	}

	func testDownloadMasterkeyFile() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox))
		let vaultPath = CloudPath("/ExistingVault/")
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = masterkeyFileData

		let downloadedMasterkeyFile = try await manager.downloadMasterkeyFile(delegateAccountUID: delegateAccountUID, vaultItem: VaultDetails(name: "ExistingVault", vaultPath: vaultPath))
		XCTAssertEqual(masterkeyFileData, downloadedMasterkeyFile.masterkeyFileData)
		assertLocalFilesInRemovedScratchFolders()
	}

	func testCreateLegacyFromExisting() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		try providerAccountManager.saveNewAccount(account)
		let vaultPath = CloudPath("/ExistingVault/")
		let masterkeyPath = vaultPath.appendingPathComponent("masterkey.cryptomator")
		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}

		cloudProviderMock.filesToDownload[masterkeyPath.path] = try managerMock.exportMasterkey(masterkey, vaultVersion: 7, password: "pw")
		cloudProviderMock.cloudMetadata[masterkeyPath.path] = CloudItemMetadata(name: masterkeyPath.lastPathComponent, cloudPath: masterkeyPath, itemType: .file, lastModifiedDate: masterkeyFileLastModifiedDate, size: nil)

		let legacyVaultDetails = VaultDetails(name: "ExistingVault", vaultPath: vaultPath)
		try await manager.createLegacyFromExisting(withVaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultItem: legacyVaultDetails, password: "pw")
		let vaultAccount = try accountManager.getAccount(with: vaultUID)
		XCTAssertEqual(vaultUID, vaultAccount.vaultUID)
		XCTAssertEqual(delegateAccountUID, vaultAccount.delegateAccountUID)
		XCTAssertEqual(vaultPath, vaultAccount.vaultPath)
		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}
		let cachedVault = try getCachedVaultFromMock(withVaultUID: vaultUID)
		XCTAssertEqual(masterkeyFileLastModifiedDate, cachedVault.masterkeyFileLastModifiedDate)
		XCTAssertNil(cachedVault.vaultConfigLastModifiedDate)
		XCTAssertNil(cachedVault.vaultConfigToken)

		let masterkeyFile = try MasterkeyFile.withContentFromData(data: cachedVault.masterkeyFileData)
		XCTAssertEqual(7, masterkeyFile.version)
		let savedMasterkey = try masterkeyFile.unlock(passphrase: "pw")
		XCTAssertEqual(masterkey, savedMasterkey)
		XCTAssertEqual(1, managerMock.addedFileProviderDomainDisplayName.count)
		XCTAssertEqual(vaultPath.lastPathComponent, managerMock.addedFileProviderDomainDisplayName[vaultUID])
		assertLocalFilesInRemovedScratchFolders()
	}

	func testCreateLegacyFromExistingWithWrongPasswordRemovesDownloads() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox))
		let vaultPath = CloudPath("/ExistingVault/")
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = try exportMasterkey(masterkey, vaultVersion: 7, passphrase: "pw")

		let vaultDetails = VaultDetails(name: "ExistingVault", vaultPath: vaultPath)
		await XCTAssertThrowsAsyncError(try await manager.createLegacyFromExisting(withVaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails, password: "wrong")) { error in
			XCTAssertEqual(.invalidPassphrase, error as? MasterkeyFileError)
		}
		XCTAssertEqual(1, cloudProviderMock.downloadFileFromToCallsCount)
		assertLocalFilesInRemovedScratchFolders()
	}

	// MARK: Manual Unlock

	func testManualUnlockVaultV8() throws {
		try manualUnlockVaultV8()
		XCTAssertFalse(masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDCalled)
	}

	func testManualUnlockVaultV7() throws {
		let kek = try setupManualUnlockTest(vaultVersion: 7)
		let decorator = try manager.manualUnlockVault(withUID: vaultUID, kek: kek)
		XCTAssert(decorator is VaultFormat7ProviderDecorator, "Decorator is not a VaultFormat7ProviderDecorator")
		XCTAssertFalse(masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDCalled)
	}

	func testManualUnlockVaultV6() throws {
		let kek = try setupManualUnlockTest(vaultVersion: 6)
		let decorator = try manager.manualUnlockVault(withUID: vaultUID, kek: kek)
		XCTAssert(decorator is VaultFormat6ProviderDecorator, "Decorator is not a VaultFormat6ProviderDecorator")
		XCTAssertFalse(masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDCalled)
	}

	func testManualUnlockVaultThrowsForNonSupportedVaultVersion() throws {
		masterkeyCacheHelperMock.shouldCacheMasterkeyForVaultUIDReturnValue = true
		let kek = try setupManualUnlockTest(vaultVersion: 5)
		XCTAssertThrowsError(try manager.manualUnlockVault(withUID: vaultUID, kek: kek)) { error in
			guard case VaultProviderFactoryError.unsupportedVaultVersion(version: 5) = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDCalled)
	}

	func testManualUnlockVaultCachesMasterkey() throws {
		masterkeyCacheHelperMock.shouldCacheMasterkeyForVaultUIDReturnValue = true

		try manualUnlockVaultV8()
		XCTAssertEqual(1, masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDCallsCount)
		XCTAssertEqual(vaultUID, masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDReceivedArguments?.vaultUID)
		let passedMasterkey = try XCTUnwrap(masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDReceivedArguments?.masterkey)
		XCTAssertEqual(masterkey.rawKey, passedMasterkey.rawKey)
	}

	/// Only that provider keeps the pages of a listing at 500 items, small enough for the extension's memory.
	func testManualUnlocksUseTheBackgroundSessionProviderOfTheVault() throws {
		let kek = try setupManualUnlockTest(vaultVersion: 8)
		_ = try manager.manualUnlockVault(withUID: vaultUID, kek: kek)
		XCTAssertEqual([vaultUID], providerManager.backgroundSessionIdentifiers)

		_ = try manager.manualUnlockVault(withUID: vaultUID, rawKey: masterkey.rawKey)
		XCTAssertEqual([vaultUID, vaultUID], providerManager.backgroundSessionIdentifiers)
	}

	/// A Hub vault caches its encrypted vault key in place of a masterkey file.
	func testManualUnlockWithARawKeyDoesNotReadTheMasterkeyFile() throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: createVaultConfigToken())

		let decorator = try manager.manualUnlockVault(withUID: vaultUID, rawKey: masterkey.rawKey)

		XCTAssert(decorator is VaultFormat8ProviderDecorator, "Decorator is not a VaultFormat8ProviderDecorator")
	}

	/// The masterkey file from before the conversion can still be cached.
	func testManualUnlockOfAConvertedHubVaultNeedsTheRawKey() throws {
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		try cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: createVaultConfigToken(keyId: "hub+https://example.com/api/vaults/1"))
		let kek = try MasterkeyFile.withContentFromData(data: masterkeyFileData).deriveKey(passphrase: passphrase)

		XCTAssertThrowsError(try manager.manualUnlockVault(withUID: vaultUID, kek: kek)) { error in
			guard case VaultProviderFactoryError.unsupportedVaultConfig = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertNoThrow(try manager.manualUnlockVault(withUID: vaultUID, rawKey: masterkey.rawKey))
	}

	func testManualUnlockWithARawKeyRefusesALegacyVault() throws {
		masterkeyCacheHelperMock.shouldCacheMasterkeyForVaultUIDReturnValue = true
		_ = try setupManualUnlockTest(vaultVersion: 7)

		XCTAssertThrowsError(try manager.manualUnlockVault(withUID: vaultUID, rawKey: masterkey.rawKey)) { error in
			XCTAssertEqual(.vaultFolderNotFound, error as? VaultManagerError)
		}
		XCTAssertFalse(masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDCalled)
	}

	func testCreateVaultProviderFromACachedMasterkeyOpensAHubVault() throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: createVaultConfigToken())

		let decorator = try manager.createVaultProvider(withUID: vaultUID, masterkey: masterkey)

		XCTAssert(decorator is VaultFormat8ProviderDecorator, "Decorator is not a VaultFormat8ProviderDecorator")
	}

	func testCreateVaultProviderFromACachedMasterkeyOpensALegacyVault() throws {
		_ = try setupManualUnlockTest(vaultVersion: 7)

		let decorator = try manager.createVaultProvider(withUID: vaultUID, masterkey: masterkey)

		XCTAssert(decorator is VaultFormat7ProviderDecorator, "Decorator is not a VaultFormat7ProviderDecorator")
	}

	func testUnlockFailsWithDamagedOrOtherVaultConfig() throws {
		masterkeyCacheHelperMock.shouldCacheMasterkeyForVaultUIDReturnValue = true
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		let tokenSegments = try XCTUnwrap(String(bytes: createVaultConfigToken(), encoding: .utf8)).split(separator: ".")
		let unsupportedAlgorithmToken = ([Data("{\"alg\":\"RS256\",\"kid\":\"masterkeyfile:masterkey.cryptomator\"}".utf8).base64URLEncodedString()] + tokenSegments.dropFirst().map(String.init)).joined(separator: ".")
		let testCases: [(vaultConfigToken: Data, isExpected: (Error) -> Bool)] = try [
			(Data("malformed".utf8), { $0 as? VaultConfigFileError == .unreadable }),
			(createVaultConfigToken(masterkey: Masterkey.createNew()), { $0 as? VaultConfigFileError == .keyMismatch }),
			(Data(unsupportedAlgorithmToken.utf8), {
				guard case VaultProviderFactoryError.unsupportedVaultConfig = $0 else {
					return false
				}
				return true
			})
		]
		for testCase in testCases {
			cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: testCase.vaultConfigToken)

			XCTAssertThrowsError(try manager.createVaultProvider(withUID: vaultUID, masterkey: masterkey)) { error in
				XCTAssert(testCase.isExpected(error), "\(error)")
			}
		}
		XCTAssertFalse(masterkeyCacheManagerMock.cacheMasterkeyForVaultUIDCalled)
	}

	// MARK: - Duplicate Vault prevention

	func testDuplicateCreateNewVault() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		try providerAccountManager.saveNewAccount(account)

		let vaultPath = CloudPath("/Vault/")
		try await manager.createNewVault(withVaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: vaultPath, vaultConfig: .createForNewVault(), password: "pw")

		await XCTAssertThrowsAsyncError(try await manager.createNewVault(withVaultUID: UUID().uuidString, delegateAccountUID: account.accountUID, vaultPath: vaultPath, vaultConfig: .createForNewVault(), password: "pw")) { error in
			guard case LocalizedCloudProviderError.itemAlreadyExists = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testDuplicateCreateFromExisting() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		try providerAccountManager.saveNewAccount(account)
		let vaultPath = CloudPath("/ExistingVault/")
		let masterkeyPath = vaultPath.appendingPathComponent("masterkey.cryptomator")
		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}

		cloudProviderMock.filesToDownload[masterkeyPath.path] = try managerMock.exportMasterkey(masterkey, vaultVersion: 999, password: "pw")
		cloudProviderMock.cloudMetadata[masterkeyPath.path] = CloudItemMetadata(name: masterkeyPath.lastPathComponent, cloudPath: masterkeyPath, itemType: .file, lastModifiedDate: masterkeyFileLastModifiedDate, size: nil)

		let vaultConfigPath = vaultPath.appendingPathComponent("vault.cryptomator")
		let vaultConfigID = "ABB9F673-F3E8-41A7-A43B-D29F5DA65068"
		let vaultConfig = VaultConfig(id: vaultConfigID, format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		let token = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)
		cloudProviderMock.filesToDownload[vaultConfigPath.path] = token
		cloudProviderMock.cloudMetadata[vaultConfigPath.path] = CloudItemMetadata(name: vaultConfigPath.lastPathComponent, cloudPath: vaultConfigPath, itemType: .file, lastModifiedDate: vaultConfigLastModifiedDate, size: nil)

		let vaultDetails = VaultDetails(name: "ExistingVault", vaultPath: vaultPath)
		let downloadedVaultConfig = try await manager.getUnverifiedVaultConfig(delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails)
		let downloadedMasterkey = try await manager.downloadMasterkeyFile(delegateAccountUID: delegateAccountUID, vaultItem: vaultDetails)
		try await manager.createFromExisting(withVaultUID: vaultUID, delegateAccountUID: delegateAccountUID, downloadedVaultConfig: downloadedVaultConfig, downloadedMasterkey: downloadedMasterkey, vaultItem: vaultDetails, password: "pw")

		await XCTAssertThrowsAsyncError(try await manager.createFromExisting(withVaultUID: UUID().uuidString, delegateAccountUID: delegateAccountUID, downloadedVaultConfig: downloadedVaultConfig, downloadedMasterkey: downloadedMasterkey, vaultItem: vaultDetails, password: "pw")) { error in
			guard case VaultAccountManagerError.vaultAccountAlreadyExists = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	// MARK: - Save Vault Account

	func testSaveNewVaultAccountWithoutDelegateAccountThrowsAccountNotFound() throws {
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: UUID().uuidString, vaultPath: vaultPath, vaultName: "Vault")

		XCTAssertThrowsError(try accountManager.saveNewAccount(vaultAccount)) { error in
			guard case CloudProviderAccountError.accountNotFoundError = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	// MARK: - Move Vault

	func testMoveVault() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom))

		let vaultPath = CloudPath("/Vault/")
		try providerAccountManager.saveNewAccount(account)
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")
		let movedOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		_ = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: newVaultPath, receipt: Data("receipt".utf8))

		try await manager.moveVault(account: vaultAccount, to: newVaultPath)
		XCTAssert(try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath).isEmpty)
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: newVaultPath))
		XCTAssertEqual(1, cloudProviderMock.moveFolderFromToCallsCount)
		XCTAssertEqual(newVaultPath, cloudProviderMock.moveFolderFromToReceivedArguments?.targetCloudPath)
		XCTAssertEqual(vaultPath, cloudProviderMock.moveFolderFromToReceivedArguments?.sourceCloudPath)

		let updatedAccount = try accountManager.getAccount(with: vaultUID)
		XCTAssertEqual(newVaultPath, updatedAccount.vaultPath)
		XCTAssertEqual("MovedVault", updatedAccount.vaultName)
		XCTAssertEqual(vaultAccount.delegateAccountUID, updatedAccount.delegateAccountUID)
		XCTAssertEqual(delegateAccountUID, updatedAccount.delegateAccountUID)

		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}

		XCTAssertEqual(1, managerMock.addedFileProviderDomainDisplayName.count)
		XCTAssertEqual("MovedVault", managerMock.addedFileProviderDomainDisplayName[vaultUID])
	}

	func testMoveVaultClouderProviderFails() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)

		let vaultPath = CloudPath("/Vault/")
		try providerAccountManager.saveNewAccount(account)
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")

		// Simulate cloud provider error for moveFolder
		cloudProviderMock.moveFolderFromToThrowableError = CloudProviderError.itemAlreadyExists

		await XCTAssertThrowsAsyncError(try await manager.moveVault(account: vaultAccount, to: newVaultPath)) { error in
			guard case LocalizedCloudProviderError.itemAlreadyExists = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(cloudProviderMock.moveFolderFromToCalled)
		let fetchedVaultAccount: VaultAccount
		do {
			fetchedVaultAccount = try accountManager.getAccount(with: vaultUID)
		} catch {
			XCTFail("get vault account failed with error: \(error)")
			return
		}

		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}

		XCTAssert(managerMock.addedFileProviderDomainDisplayName.isEmpty)

		// Check VaultAccount did not change
		XCTAssertEqual(vaultUID, fetchedVaultAccount.vaultUID)
		XCTAssertEqual(delegateAccountUID, fetchedVaultAccount.delegateAccountUID)
		XCTAssertEqual(vaultPath, fetchedVaultAccount.vaultPath)
		XCTAssertEqual("Vault", fetchedVaultAccount.vaultName)
	}

	func testMoveVaultWithSourceRemaining() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom)))
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")
		let movedOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		_ = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: newVaultPath, receipt: Data("receipt".utf8))
		cloudProviderMock.moveFolderFromToThrowableError = CloudProviderError.moveCompletedWithSourceRemaining

		await XCTAssertThrowsAsyncError(try await manager.moveVault(account: vaultAccount, to: newVaultPath)) { error in
			guard case LocalizedCloudProviderError.moveCompletedWithSourceRemaining(cloudPath: self.vaultPath) = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		let updatedAccount = try accountManager.getAccount(with: vaultUID)
		XCTAssertEqual(newVaultPath, updatedAccount.vaultPath)
		XCTAssertEqual("MovedVault", updatedAccount.vaultName)
		let managerMock = try XCTUnwrap(manager as? VaultManagerMock)
		XCTAssertEqual("MovedVault", managerMock.addedFileProviderDomainDisplayName[vaultUID])
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath))
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: newVaultPath))
	}

	func testMoveVaultWithSourceRemainingKeepsOwnEntryAlreadyAtDestination() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom)))
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")
		let movedOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		_ = try moveLeftoverLockManager.copyEntries(accountUID: delegateAccountUID, from: vaultPath, to: newVaultPath)
		_ = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: newVaultPath, receipt: Data("receipt".utf8))
		cloudProviderMock.moveFolderFromToThrowableError = CloudProviderError.moveCompletedWithSourceRemaining

		await XCTAssertThrowsAsyncError(try await manager.moveVault(account: vaultAccount, to: newVaultPath)) { error in
			guard case LocalizedCloudProviderError.moveCompletedWithSourceRemaining = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath))
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: newVaultPath))
	}

	func testFailedMoveVaultKeepsCopiedEntries() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom)))
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")
		let movedOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		cloudProviderMock.moveFolderFromToThrowableError = CloudProviderError.noInternetConnection

		await XCTAssertThrowsAsyncError(try await manager.moveVault(account: vaultAccount, to: newVaultPath)) { error in
			guard case LocalizedCloudProviderError.noInternetConnection = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertEqual(vaultPath, try accountManager.getAccount(with: vaultUID).vaultPath)
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath))
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: newVaultPath))
	}

	func testRetriedMoveVaultKeepsEntryCopiedByFailedAttempt() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom)))
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")
		let movedOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		cloudProviderMock.moveFolderFromToThrowableError = CloudProviderError.noInternetConnection
		await XCTAssertThrowsAsyncError(try await manager.moveVault(account: vaultAccount, to: newVaultPath))
		cloudProviderMock.moveFolderFromToThrowableError = nil

		try await manager.moveVault(account: vaultAccount, to: newVaultPath)
		XCTAssertEqual(newVaultPath, try accountManager.getAccount(with: vaultUID).vaultPath)
		XCTAssert(try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath).isEmpty)
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: newVaultPath))
	}

	func testMoveVaultBackKeepsOwnEntryAtDestination() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom)))
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let previousVaultPath = CloudPath("/Foo/PreviousVault")
		let movedOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		// An earlier move that left leftovers at the previous path kept the entry there.
		_ = try moveLeftoverLockManager.copyEntries(accountUID: delegateAccountUID, from: vaultPath, to: previousVaultPath)

		try await manager.moveVault(account: vaultAccount, to: previousVaultPath)
		XCTAssertEqual(previousVaultPath, try accountManager.getAccount(with: vaultUID).vaultPath)
		XCTAssert(try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath).isEmpty)
		XCTAssertEqual([movedOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: previousVaultPath))
	}

	func testMoveVaultToExistingDestinationKeepsDestinationLocks() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .s3(type: .custom)))
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")
		let sourceOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		let destinationOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: newVaultPath, receipt: Data("receipt".utf8))
		cloudProviderMock.moveFolderFromToThrowableError = CloudProviderError.itemAlreadyExists

		await XCTAssertThrowsAsyncError(try await manager.moveVault(account: vaultAccount, to: newVaultPath)) { error in
			guard case LocalizedCloudProviderError.itemAlreadyExists = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertEqual([sourceOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath))
		XCTAssertEqual([destinationOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: newVaultPath))
	}

	func testMoveVaultOnOtherProviderLeavesLocksAlone() async throws {
		let delegateAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox))
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Foo/MovedVault")
		let operationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))

		try await manager.moveVault(account: vaultAccount, to: newVaultPath)
		XCTAssertEqual([operationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath))
		XCTAssert(try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: newVaultPath).isEmpty)
	}

	func testMoveVaultInsideItself() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)

		let vaultPath = CloudPath("/Vault/")
		try providerAccountManager.saveNewAccount(account)
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)
		let newVaultPath = CloudPath("/Vault/Foo")

		await XCTAssertThrowsAsyncError(try await manager.moveVault(account: vaultAccount, to: newVaultPath)) { error in
			guard case VaultManagerError.moveVaultInsideItself = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(cloudProviderMock.moveFolderFromToCalled)
		let fetchedVaultAccount: VaultAccount
		do {
			fetchedVaultAccount = try accountManager.getAccount(with: vaultUID)
		} catch {
			XCTFail("get vault account failed with error: \(error)")
			return
		}

		guard let managerMock = manager as? VaultManagerMock else {
			XCTFail("Could not convert manager to VaultManagerMock")
			return
		}

		XCTAssert(managerMock.addedFileProviderDomainDisplayName.isEmpty)

		// Check VaultAccount did not change
		XCTAssertEqual(vaultUID, fetchedVaultAccount.vaultUID)
		XCTAssertEqual(delegateAccountUID, fetchedVaultAccount.delegateAccountUID)
		XCTAssertEqual(vaultPath, fetchedVaultAccount.vaultPath)
		XCTAssertEqual("Vault", fetchedVaultAccount.vaultName)
	}

	// MARK: - Change Passphrase

	func testChangePassphrase() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		let vaultPath = CloudPath("/Vault/")
		try providerAccountManager.saveNewAccount(account)
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)

		let oldPassphrase = "Password"

		let masterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 999, passphrase: oldPassphrase, pepper: [UInt8](), scryptCostParam: 2)

		let vaultConfigID = "ABB9F673-F3E8-41A7-A43B-D29F5DA65068"
		let vaultConfig = VaultConfig(id: vaultConfigID, format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		let token = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)

		let oldLastUpToDateCheck = Date(timeIntervalSince1970: 0)
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: token, lastUpToDateCheck: oldLastUpToDateCheck, masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		serveVaultFile("masterkey.cryptomator", data: masterkeyFileData)
		serveVaultFile("vault.cryptomator", data: token)
		cloudProviderMock.uploadFileLastModifiedDate["/Vault/masterkey.cryptomator"] = masterkeyFileLastModifiedDate
		let newPassphrase = "NewPassword"

		try await manager.changePassphrase(oldPassphrase: oldPassphrase, newPassphrase: newPassphrase, forVaultUID: vaultUID)
		try assertChangedPassphrase(from: oldPassphrase, to: newPassphrase)
		assertLocalFilesInRemovedScratchFolders()
	}

	func testChangePassphraseWithSavedPassword() async throws {
		let delegateAccountUID = UUID().uuidString
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		let vaultPath = CloudPath("/Vault/")
		try providerAccountManager.saveNewAccount(account)
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultName: "Vault")
		try accountManager.saveNewAccount(vaultAccount)

		let oldPassphrase = "Password"

		let masterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 999, passphrase: oldPassphrase, pepper: [UInt8](), scryptCostParam: 2)

		passwordManagerMock.savedPasswords[vaultUID] = oldPassphrase

		let vaultConfigID = "ABB9F673-F3E8-41A7-A43B-D29F5DA65068"
		let vaultConfig = VaultConfig(id: vaultConfigID, format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		let token = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)

		let oldLastUpToDateCheck = Date(timeIntervalSince1970: 0)
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: token, lastUpToDateCheck: oldLastUpToDateCheck, masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		serveVaultFile("masterkey.cryptomator", data: masterkeyFileData)
		serveVaultFile("vault.cryptomator", data: token)
		cloudProviderMock.uploadFileLastModifiedDate["/Vault/masterkey.cryptomator"] = masterkeyFileLastModifiedDate
		let newPassphrase = "NewPassword"

		try await manager.changePassphrase(oldPassphrase: oldPassphrase, newPassphrase: newPassphrase, forVaultUID: vaultUID)
		try assertChangedPassphrase(from: oldPassphrase, to: newPassphrase)
		XCTAssertEqual(1, passwordManagerMock.savedPasswords.count)
		XCTAssertEqual(newPassphrase, passwordManagerMock.savedPasswords[vaultUID])
	}

	func testChangePassphraseSucceedsWithFailedCacheWrite() async throws {
		try setUpCurrentVaultFiles()
		vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateThrowableError = CocoaError(.fileWriteUnknown)

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		try assertMasterkeyFileInCloud(opensWith: "NewPassword")
		XCTAssertEqual(passphrase, passwordManagerMock.savedPasswords[vaultUID])
	}

	func testChangePassphraseSucceedsWithFailedPasswordManager() async throws {
		try setUpCurrentVaultFiles()
		passwordManagerMock.setPasswordError = CocoaError(.fileWriteUnknown)

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		let cachedMasterkeyFileData = try XCTUnwrap(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateReceivedArguments).data
		XCTAssertNoThrow(try MasterkeyFile.withContentFromData(data: cachedMasterkeyFileData).unlock(passphrase: "NewPassword"))
	}

	func testChangePassphraseSucceedsWithUploadThatFailedAfterReachingCloud() async throws {
		try setUpCurrentVaultFiles()
		serveUploads(afterWriting: { cloudPath in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				throw CloudProviderError.noInternetConnection
			}
		})

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		try assertLocalCopiesMatchCloud(password: "NewPassword")
		assertLocalFilesInRemovedScratchFolders()
	}

	func testChangePassphraseFailsWithFailedUpload() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		serveUploads(beforeWriting: { cloudPath in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				throw CloudProviderError.quotaInsufficient
			}
		})

		await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			guard case LocalizedCloudProviderError.quotaInsufficient = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}

		XCTAssertEqual(["masterkey.cryptomator", "vault.cryptomator", "masterkey.cryptomator"], cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath.lastPathComponent))
		XCTAssertEqual(masterkeyFileData, vaultFileInCloud("masterkey.cryptomator"))
		assertLocalCopiesAreUntouched()
	}

	func testChangePassphraseUsesAndBacksUpMasterkeyFileInCloud() async throws {
		try setUpCurrentVaultFiles()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999, passphrase: "ChangedElsewhere")
		serveVaultFile("masterkey.cryptomator", data: masterkeyFileData)

		try await manager.changePassphrase(oldPassphrase: "ChangedElsewhere", newPassphrase: "NewPassword", forVaultUID: vaultUID)

		let backupName = backupName(for: masterkeyFileData)
		XCTAssertEqual([backupName, "masterkey.cryptomator"], cloudProviderMock.uploadFileFromToModeReceivedInvocations.map(\.cloudPath.lastPathComponent))
		XCTAssertEqual(masterkeyFileData, vaultFileInCloud(backupName))
		try assertLocalCopiesMatchCloud(password: "NewPassword")
	}

	func testChangePassphraseReplacesCutOffBackup() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		let backupName = backupName(for: masterkeyFileData)
		serveVaultFile(backupName, data: masterkeyFileData.prefix(10))

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		XCTAssertEqual(masterkeyFileData, vaultFileInCloud(backupName))
	}

	func testChangePassphraseFailsWithFailedBackup() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		serveUploads(beforeWriting: { cloudPath in
			if cloudPath.lastPathComponent.hasSuffix(".bkup") {
				throw CloudProviderError.itemTypeMismatch
			}
		})

		await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID))

		XCTAssertEqual(masterkeyFileData, vaultFileInCloud("masterkey.cryptomator"))
		assertLocalCopiesAreUntouched()
	}

	func testChangePassphraseFailsWithMissingFile() async throws {
		try setUpCurrentVaultFiles()
		let files = cloudProviderMock.filesToDownload
		for name in ["masterkey.cryptomator", "vault.cryptomator"] {
			cloudProviderMock.filesToDownload = files.filter { !$0.key.hasSuffix(name) }
			await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
				XCTAssertItemNotFound(error, name: name)
			}
		}
		assertNothingIsWritten()
	}

	func testChangePassphraseFailsWithMismatchingFiles() async throws {
		try setUpCurrentVaultFiles()
		for vaultConfigToken in try [createVaultConfigToken(masterkey: Masterkey.createNew()), Data("malformed".utf8)] {
			serveVaultFile("vault.cryptomator", data: vaultConfigToken)
			await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
				XCTAssertEqual(.filesMismatch, error as? VaultManagerError)
			}
		}
		assertNothingIsWritten()
	}

	func testChangePassphraseFailsWithPasswordChangedAfterVerifyingIt() async throws {
		try setUpCurrentVaultFiles()
		try await manager.verifyPassword(passphrase, forVaultUID: vaultUID)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "ChangedElsewhere"))

		await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			XCTAssertEqual(.invalidPassphrase, error as? MasterkeyFileError)
		}
		assertNothingIsWritten()
	}

	func testChangePassphraseKeepsPasswordSetOnOtherDeviceMeanwhile() async throws {
		try setUpCurrentVaultFiles()
		let otherData = try exportMasterkey(masterkey, vaultVersion: 999, passphrase: "ChangedElsewhere")
		serveUploads(replacingMasterkeyFileWith: otherData)

		await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			XCTAssertEqual(.invalidPassphrase, error as? MasterkeyFileError)
		}

		XCTAssertEqual(otherData, vaultFileInCloud("masterkey.cryptomator"))
		assertLocalCopiesAreUntouched()
	}

	func testChangePassphraseStartsOverWithUpdatedProviderAfterRefusedUpload() async throws {
		try setUpCurrentVaultFiles()
		serveUploads(beforeWriting: { [weak cloudProviderMock] cloudPath in
			if let cloudProviderMock, cloudPath.lastPathComponent == "masterkey.cryptomator", VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock).count == 1 {
				throw CloudProviderError.itemAlreadyExists
			}
		})

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		XCTAssertEqual(2, VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock).count)
		XCTAssertEqual([delegateAccountUID, delegateAccountUID], providerManager.updatedAccountUIDs)
		try assertLocalCopiesMatchCloud(password: "NewPassword")
		assertLocalFilesInRemovedScratchFolders()
	}

	/// The old password doesn't open the uploaded file anymore, so starting over must not check it again.
	func testChangePassphraseSucceedsWithRefusedUploadFoundAfterStartingOver() async throws {
		try setUpCurrentVaultFiles()
		serveUploads(afterWriting: { cloudPath in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				throw CloudProviderError.itemAlreadyExists
			}
		})
		let download = try XCTUnwrap(cloudProviderMock.downloadFileFromToClosure)
		cloudProviderMock.downloadFileFromToClosure = { [weak cloudProviderMock] cloudPath, localURL in
			// The second download looks for the refused file.
			if let cloudProviderMock, cloudPath.lastPathComponent == "masterkey.cryptomator", VaultManagerTests.masterkeyFileDownloadsCount(in: cloudProviderMock) == 2 {
				throw CloudProviderError.noInternetConnection
			}
			return try await download(cloudPath, localURL)
		}

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		XCTAssertEqual(1, VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock).count)
		try assertLocalCopiesMatchCloud(password: "NewPassword")
	}

	func testChangePassphraseFailsWithRepeatedlyRefusedUpload() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		serveUploads(beforeWriting: { cloudPath in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				throw CloudProviderError.itemAlreadyExists
			}
		})

		await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			XCTAssertEqual(.passwordChangeNotConfirmed, error as? VaultManagerError)
		}

		XCTAssertEqual(2, VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock).count)
		XCTAssertEqual(masterkeyFileData, vaultFileInCloud("masterkey.cryptomator"))
		assertLocalCopiesAreUntouched()
	}

	func testChangePassphraseDownloadsOutdatedFileAgain() async throws {
		let outdatedData = try setUpCurrentVaultFiles()
		let currentData = try exportMasterkey(masterkey, vaultVersion: 999, passphrase: "ChangedElsewhere")
		serveVaultFile("masterkey.cryptomator", data: currentData)
		try serveOutdatedMasterkeyFile(outdatedData, downloads: 1)

		try await manager.changePassphrase(oldPassphrase: "ChangedElsewhere", newPassphrase: "NewPassword", forVaultUID: vaultUID)

		XCTAssertEqual([.replaceVersion(VaultManagerTests.version(of: currentData))], VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock))
		try assertLocalCopiesMatchCloud(password: "NewPassword")
	}

	func testPassphraseIsNotReplacedWithOutdatedFile() async throws {
		let outdatedData = try setUpCurrentVaultFiles()
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "ChangedElsewhere"))
		try serveOutdatedMasterkeyFile(outdatedData, downloads: .max)
		let operations: [(VaultDBManager) async throws -> Void] = [
			{ try await $0.changePassphrase(oldPassphrase: self.passphrase, newPassphrase: "NewPassword", forVaultUID: self.vaultUID) },
			{ try await $0.resetPassphrase(masterkey: self.masterkey, newPassphrase: "NewPassword", forVaultUID: self.vaultUID) }
		]
		for operation in operations {
			cloudProviderMock.downloadFileFromToReceivedInvocations.removeAll()
			await XCTAssertThrowsAsyncError(try await operation(manager)) { error in
				XCTAssertEqual(.passwordChangeNotConfirmed, error as? VaultManagerError)
			}
			XCTAssertEqual(2, VaultManagerTests.masterkeyFileDownloadsCount(in: cloudProviderMock))
		}
		assertNothingIsWritten()
	}

	func testChangePassphraseSucceedsWithProviderWithoutVersions() async throws {
		try setUpCurrentVaultFiles()
		let masterkeyPath = vaultPath.appendingPathComponent("masterkey.cryptomator")
		cloudProviderMock.cloudMetadata[masterkeyPath.path] = CloudItemMetadata(name: masterkeyPath.lastPathComponent, cloudPath: masterkeyPath, itemType: .file, lastModifiedDate: nil, size: nil)

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		XCTAssertEqual([.replace], VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock))
		try assertLocalCopiesMatchCloud(password: "NewPassword")
	}

	// MARK: - Verify Password

	func testVerifyPasswordPrefersMasterkeyFileInCloud() async throws {
		try setUpCurrentVaultFiles()
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "ChangedElsewhere"))

		try await manager.verifyPassword("ChangedElsewhere", forVaultUID: vaultUID)
		await assertPasswordIsRejected(passphrase)
		assertNothingIsWritten()
	}

	func testVerifyPasswordUsesCacheWithoutMasterkeyFileFromCloud() async throws {
		try setUpCurrentVaultFiles()
		cloudProviderMock.filesToDownload.removeAll()
		for downloadError in [nil, CloudProviderError.noInternetConnection, URLError(.timedOut)] as [Error?] {
			cloudProviderMock.downloadFileFromToThrowableError = downloadError
			try await manager.verifyPassword(passphrase, forVaultUID: vaultUID)
			await assertPasswordIsRejected("wrong")
		}
		providerManager.getProviderError = LocalFileSystemBookmarkError.bookmarkNotFound
		try await manager.verifyPassword(passphrase, forVaultUID: vaultUID)
		await assertPasswordIsRejected("wrong")
		assertNothingIsWritten()
	}

	func testVerifyPasswordFailsWithoutAccessToAccount() async throws {
		try setUpCurrentVaultFiles()
		cloudProviderMock.downloadFileFromToThrowableError = CloudProviderError.unauthorized
		await XCTAssertThrowsAsyncError(try await manager.verifyPassword(passphrase, forVaultUID: vaultUID)) { error in
			XCTAssert(error.isUnauthorizedError, "\(error)")
		}
		providerManager.getProviderError = CloudProviderAccountError.credentialMissing
		await XCTAssertThrowsAsyncError(try await manager.verifyPassword(passphrase, forVaultUID: vaultUID)) { error in
			XCTAssert(error.isCredentialMissingError, "\(error)")
		}
	}

	func testVerifyPasswordFailsWithUnreadableMasterkeyFileInCloud() async throws {
		try setUpCurrentVaultFiles()
		serveVaultFile("masterkey.cryptomator", data: Data("malformed".utf8))

		await XCTAssertThrowsAsyncError(try await manager.verifyPassword(passphrase, forVaultUID: vaultUID)) { error in
			XCTAssert(error is DecodingError, "\(error)")
		}
		assertNothingIsWritten()
	}

	// MARK: - Reset Passphrase

	func testResetPassphraseReplacesMasterkeyFileOfSameKey() async throws {
		try setUpCurrentVaultFiles()
		try await assertPassphraseIsReset()
	}

	func testResetPassphraseCreatesMissingMasterkeyFile() async throws {
		try setUpCurrentVaultFiles()
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = nil
		try await assertPassphraseIsReset()
	}

	func testResetPassphraseReplacesUnreadableMasterkeyFile() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		var masterkeyFile = try XCTUnwrap(JSONSerialization.jsonObject(with: masterkeyFileData) as? [String: Any])
		masterkeyFile["version"] = -1
		for unreadableData in try [Data("malformed".utf8), JSONSerialization.data(withJSONObject: masterkeyFile)] {
			serveVaultFile("masterkey.cryptomator", data: unreadableData)
			cloudProviderMock.uploadFileFromToModeReceivedInvocations.removeAll()
			passwordManagerMock.savedPasswords[vaultUID] = passphrase
			try await assertPassphraseIsReset()
		}
	}

	/// The recovery key has to help when the cache is damaged or outdated.
	func testResetPassphraseIgnoresCachedFiles() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		cacheVault(masterkeyFileData: Data("malformed".utf8), vaultConfigToken: vaultFileInCloud("vault.cryptomator"))
		try await assertPassphraseIsReset()

		try cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: createVaultConfigToken(masterkey: Masterkey.createNew()))
		cloudProviderMock.uploadFileFromToModeReceivedInvocations.removeAll()
		passwordManagerMock.savedPasswords[vaultUID] = passphrase
		try await assertPassphraseIsReset()
	}

	func testResetPassphraseSucceedsWithUploadThatFailedAfterReachingCloud() async throws {
		try setUpCurrentVaultFiles()
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = nil
		serveUploads(afterWriting: { _ in throw CloudProviderError.noInternetConnection })
		try await assertPassphraseIsReset()
	}

	func testResetPassphraseFailsWithFailedUpload() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		serveUploads(beforeWriting: { _ in throw CloudProviderError.quotaInsufficient })

		await XCTAssertThrowsAsyncError(try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			guard case LocalizedCloudProviderError.quotaInsufficient = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssertEqual(masterkeyFileData, vaultFileInCloud("masterkey.cryptomator"))
		assertLocalCopiesAreUntouched()
	}

	/// Without the file, the reset can't tell whether it belongs to another vault.
	func testResetPassphraseFailsWithFailedDownloadOfMasterkeyFile() async throws {
		try setUpCurrentVaultFiles()
		let download = try XCTUnwrap(cloudProviderMock.downloadFileFromToClosure)
		cloudProviderMock.downloadFileFromToClosure = { cloudPath, localURL in
			guard cloudPath.lastPathComponent != "masterkey.cryptomator" else {
				throw CloudProviderError.noInternetConnection
			}
			return try await download(cloudPath, localURL)
		}

		await XCTAssertThrowsAsyncError(try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			XCTAssert(error.isTransientConnectivityError, "\(error)")
		}
		assertNothingIsWritten()
	}

	func testResetPassphraseLeavesMasterkeyFileOfOtherVault() async throws {
		try setUpCurrentVaultFiles()
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(Masterkey.createNew(), vaultVersion: 999))

		await XCTAssertThrowsAsyncError(try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			XCTAssertEqual(.keyNotVerified, error as? RecoveryKeyLoaderError)
		}
		assertNothingIsWritten()
	}

	func testResetPassphraseReplacesPasswordSetOnOtherDeviceMeanwhile() async throws {
		let masterkeyFileData = try setUpCurrentVaultFiles()
		let otherData = try exportMasterkey(masterkey, vaultVersion: 999, passphrase: "ChangedElsewhere")
		let otherVersion = VaultManagerTests.version(of: otherData)
		let testCases: [(currentData: Data?, expectedModes: [CloudUploadMode])] = [
			(masterkeyFileData, [.replaceVersion(VaultManagerTests.version(of: masterkeyFileData)), .replaceVersion(otherVersion)]),
			(nil, [.createOnly, .replaceVersion(otherVersion)])
		]
		for testCase in testCases {
			cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = nil
			if let currentData = testCase.currentData {
				serveVaultFile("masterkey.cryptomator", data: currentData)
			}
			cloudProviderMock.uploadFileFromToModeReceivedInvocations.removeAll()
			passwordManagerMock.savedPasswords[vaultUID] = passphrase
			serveUploads(replacingMasterkeyFileWith: otherData)

			try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)

			XCTAssertEqual(testCase.expectedModes, VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock))
			try assertLocalCopiesMatchCloud(password: "NewPassword")
		}
	}

	func testResetPassphraseLeavesMasterkeyFileOfOtherVaultStoredMeanwhile() async throws {
		try setUpCurrentVaultFiles()
		let otherData = try exportMasterkey(Masterkey.createNew(), vaultVersion: 999)
		serveUploads(replacingMasterkeyFileWith: otherData)

		await XCTAssertThrowsAsyncError(try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			XCTAssertEqual(.keyNotVerified, error as? RecoveryKeyLoaderError)
		}

		XCTAssertEqual(otherData, vaultFileInCloud("masterkey.cryptomator"))
		assertLocalCopiesAreUntouched()
	}

	func testRecoveryKeyHasToMatchVaultConfigInCloud() async throws {
		try setUpCurrentVaultFiles()
		let testCases: [(vaultConfigToken: Data?, isExpected: (Error) -> Bool)] = try [
			(createVaultConfigToken(masterkey: Masterkey.createNew()), { $0 as? RecoveryKeyError == .wrongVault }),
			(nil, { $0.isItemNotFoundError }),
			(Data("malformed".utf8), { $0 as? RecoveryKeyLoaderError == .keyNotVerified }),
			(Data(HubTestFixtures.vaultConfigToken.utf8), { $0 as? RecoveryKeyLoaderError == .keyNotVerified }),
			(createVaultConfigToken(format: 9), {
				guard case VaultProviderFactoryError.unsupportedVaultConfig = $0 else {
					return false
				}
				return true
			})
		]
		for testCase in testCases {
			cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("vault.cryptomator").path] = testCase.vaultConfigToken
			await XCTAssertThrowsAsyncError(try await manager.verifyRecoveryKey(masterkey, forVaultUID: vaultUID)) { error in
				XCTAssert(testCase.isExpected(error), "\(error)")
			}
			await XCTAssertThrowsAsyncError(try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
				XCTAssert(testCase.isExpected(error), "\(error)")
			}
		}
		assertNothingIsWritten()
	}

	func testResetPassphraseFailsWithVaultConfigReplacedAfterVerifyingRecoveryKey() async throws {
		try setUpCurrentVaultFiles()
		try await manager.verifyRecoveryKey(masterkey, forVaultUID: vaultUID)
		try serveVaultFile("vault.cryptomator", data: createVaultConfigToken(masterkey: Masterkey.createNew()))

		await XCTAssertThrowsAsyncError(try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
			XCTAssertEqual(.wrongVault, error as? RecoveryKeyError)
		}
		assertNothingIsWritten()
	}

	// MARK: - Stale Provider

	func testPasswordOperationsUseFilesReplacedOnOtherDevice() async throws {
		try setUpCurrentVaultFiles()
		let staleProviderMock = CloudProviderMock()
		let otherMasterkey = try Masterkey.createNew()
		staleProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = try exportMasterkey(otherMasterkey, vaultVersion: 999, passphrase: "Outdated")
		staleProviderMock.filesToDownload[vaultPath.appendingPathComponent("vault.cryptomator").path] = try createVaultConfigToken(masterkey: otherMasterkey)
		let operations: [(VaultDBManager) async throws -> Void] = [
			{ try await $0.verifyPassword(self.passphrase, forVaultUID: self.vaultUID) },
			{ try await $0.verifyRecoveryKey(self.masterkey, forVaultUID: self.vaultUID) },
			{ try await $0.changePassphrase(oldPassphrase: self.passphrase, newPassphrase: "NewPassword", forVaultUID: self.vaultUID) },
			{ try await $0.resetPassphrase(masterkey: self.masterkey, newPassphrase: "NewestPassword", forVaultUID: self.vaultUID) }
		]
		for operation in operations {
			let providerManager = StaleCloudProviderManagerMock(staleProvider: staleProviderMock, provider: cloudProviderMock, accountManager: providerAccountManager)
			try await operation(createManager(providerManager: providerManager, vaultAccountManager: accountManager))
		}
		try assertMasterkeyFileInCloud(opensWith: "NewestPassword")
		XCTAssertFalse(staleProviderMock.uploadFileFromToModeCalled)
	}

	// MARK: - Moved Vault Backstop

	func testUnlockThrowsVaultFolderNotFoundForMovedVault() throws {
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: nil)
		let kek = try MasterkeyFile.withContentFromData(data: masterkeyFileData).deriveKey(passphrase: passphrase)

		XCTAssertThrowsError(try manager.manualUnlockVault(withUID: vaultUID, kek: kek)) { error in
			XCTAssertVaultFolderNotFound(error)
		}
		XCTAssertThrowsError(try manager.createVaultProvider(withUID: vaultUID, masterkey: masterkey)) { error in
			XCTAssertVaultFolderNotFound(error)
		}
	}

	func testUnlockThrowsHubVaultFolderNotFoundForMovedHubVault() throws {
		try saveVaultAccount()
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: nil)

		XCTAssertThrowsError(try manager.createVaultProvider(withUID: vaultUID, masterkey: masterkey)) { error in
			XCTAssertEqual(.hubVaultFolderNotFound, error as? VaultManagerError)
		}
		XCTAssertThrowsError(try manager.manualUnlockVault(withUID: vaultUID, rawKey: masterkey.rawKey)) { error in
			XCTAssertEqual(.hubVaultFolderNotFound, error as? VaultManagerError)
		}
	}

	// MARK: - Relink Need

	func testRelinkNeedForMovedVault() throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: nil)
		XCTAssertEqual(.folderNotFound, manager.relinkNeed(forVaultUID: vaultUID))

		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 7), vaultConfigToken: nil, vaultFolderNotFound: true)
		XCTAssertEqual(.folderNotFound, manager.relinkNeed(forVaultUID: vaultUID))

		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: nil)
		XCTAssertEqual(.hubVaultFolderNotFound, manager.relinkNeed(forVaultUID: vaultUID))
	}

	func testNoRelinkNeedForHealthyOrLegacyVault() throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 7), vaultConfigToken: nil)
		XCTAssertNil(manager.relinkNeed(forVaultUID: vaultUID))

		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: createVaultConfigToken())
		XCTAssertNil(manager.relinkNeed(forVaultUID: vaultUID))

		cacheVault(masterkeyFileData: Data("neither JSON nor JWE".utf8), vaultConfigToken: nil)
		XCTAssertNil(manager.relinkNeed(forVaultUID: vaultUID))
	}

	// MARK: - Check Relink Target

	func testCheckRelinkTargetMatchesEqualConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		serveTargetFile("vault.cryptomator", data: vaultConfigToken)

		let target = try await checkRelinkTarget()
		XCTAssertEqual(.match, target.match)
		XCTAssertEqual(vaultConfigToken, target.configToken)
	}

	func testCheckRelinkTargetRefusesOtherOrMissingConfig() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: createVaultConfigToken())

		try serveTargetFile("vault.cryptomator", data: createVaultConfigToken(id: UUID().uuidString))
		var target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)

		serveTargetFile("vault.cryptomator", data: Data("not a token".utf8))
		target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)

		cloudProviderMock.filesToDownload.removeAll()
		target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)
	}

	func testCheckRelinkTargetMatchesSameKeyWithOtherPassword() async throws {
		try saveVaultAccount()
		let cachedMasterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 7, passphrase: "old")
		cacheVault(masterkeyFileData: cachedMasterkeyFileData, vaultConfigToken: nil)
		let targetMasterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 7, passphrase: "new")
		XCTAssertNotEqual(cachedMasterkeyFileData, targetMasterkeyFileData)
		serveTargetFile("masterkey.cryptomator", data: targetMasterkeyFileData)

		let target = try await checkRelinkTarget()
		XCTAssertEqual(.match, target.match)
		XCTAssertEqual(targetMasterkeyFileData, target.masterkeyFileData)
		XCTAssertEqual(["masterkey.cryptomator", "vault.cryptomator"], cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath.lastPathComponent))
		assertLocalFilesInRemovedScratchFolders(expectedFolderCount: 2)
	}

	func testCheckRelinkTargetRefusesLegacyMasterkeyNextToVaultConfig() async throws {
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 7)
		cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: nil)
		serveTargetFile("masterkey.cryptomator", data: masterkeyFileData)

		serveTargetFile("vault.cryptomator", data: Data("not a token".utf8))
		var target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)

		try serveTargetFile("vault.cryptomator", data: createVaultConfigToken())
		target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)
	}

	func testCheckRelinkTargetMatchesVersionMacWithoutPadding() async throws {
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 7)
		cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: nil)
		var content = try XCTUnwrap(JSONSerialization.jsonObject(with: masterkeyFileData) as? [String: Any])
		let versionMac = try XCTUnwrap(content["versionMac"] as? String)
		XCTAssert(versionMac.hasSuffix("="))
		content["versionMac"] = versionMac.trimmingCharacters(in: CharacterSet(charactersIn: "="))
		try serveTargetFile("masterkey.cryptomator", data: JSONSerialization.data(withJSONObject: content))

		let target = try await checkRelinkTarget()
		XCTAssertEqual(.match, target.match)
	}

	func testCheckRelinkTargetRefusesOtherOrIncompleteMasterkey() async throws {
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 7)
		cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: nil)

		try serveTargetFile("masterkey.cryptomator", data: exportMasterkey(Masterkey.createNew(), vaultVersion: 7))
		var target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)

		let content = try XCTUnwrap(JSONSerialization.jsonObject(with: masterkeyFileData) as? [String: Any])
		let incompleteContent: [String: Any] = try ["version": XCTUnwrap(content["version"]), "versionMac": XCTUnwrap(content["versionMac"])]
		try serveTargetFile("masterkey.cryptomator", data: JSONSerialization.data(withJSONObject: incompleteContent))
		target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)
	}

	func testCheckRelinkTargetRequiresMasterkeyFileConfigForFormat8() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "old"), vaultConfigToken: nil)
		try serveTargetFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "new"))

		var target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)

		try serveTargetFile("vault.cryptomator", data: createVaultConfigToken(keyId: "hub+https://example.com/vaults/1"))
		target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)

		try serveTargetFile("vault.cryptomator", data: createVaultConfigToken(keyId: "unknown"))
		target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)

		let vaultConfigToken = try createVaultConfigToken()
		serveTargetFile("vault.cryptomator", data: vaultConfigToken)
		target = try await checkRelinkTarget()
		XCTAssertEqual(.match, target.match)
		XCTAssertEqual(vaultConfigToken, target.configToken)
	}

	func testCheckRelinkTargetRefusesUnsupportedVaultConfigForFormat8() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: nil)
		try serveTargetFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999))
		try serveTargetFile("vault.cryptomator", data: createVaultConfigToken(format: 7))

		let target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)
	}

	func testCheckRelinkTargetRefusesHubVault() async throws {
		try saveVaultAccount()
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: nil)
		serveTargetFile("vault.cryptomator", data: Data(HubTestFixtures.vaultConfigToken.utf8))

		let target = try await checkRelinkTarget()
		XCTAssertEqual(.mismatch, target.match)
		XCTAssertFalse(cloudProviderMock.downloadFileFromToCalled)
	}

	func testCheckRelinkTargetRefusesFolderOfOtherVault() async throws {
		try saveVaultAccount()
		try accountManager.saveNewAccount(VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: delegateAccountUID, vaultPath: relinkTargetPath, vaultName: "Moved"))
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		serveTargetFile("vault.cryptomator", data: vaultConfigToken)

		await XCTAssertThrowsAsyncError(try await checkRelinkTarget()) { error in
			guard case VaultAccountManagerError.vaultAccountAlreadyExists = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(cloudProviderMock.downloadFileFromToCalled)
	}

	// MARK: - Credential Missing

	func testCredentialMissingChecksTheVaultsAccount() throws {
		try saveVaultAccount(cloudProviderType: .webDAV(type: .custom))
		let otherAccountUID = UUID().uuidString
		let otherVaultUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: otherAccountUID, cloudProviderType: .webDAV(type: .custom)))
		try accountManager.saveNewAccount(VaultAccount(vaultUID: otherVaultUID, delegateAccountUID: otherAccountUID, vaultPath: CloudPath("/Other"), vaultName: "Other"))
		let otherCredential = try WebDAVCredential(baseURL: XCTUnwrap(URL(string: "https://example.com")), username: "user", password: "pass", allowedCertificate: nil, identifier: otherAccountUID)
		providerManager.webDAVCredentialManagerMock.getCredentialWithClosure = { $0 == otherAccountUID ? otherCredential : nil }

		XCTAssertTrue(manager.credentialMissing(forVaultUID: vaultUID))
		XCTAssertFalse(manager.credentialMissing(forVaultUID: otherVaultUID))
		XCTAssertFalse(manager.credentialMissing(forVaultUID: UUID().uuidString))
	}

	// MARK: - Check Login Holds Account Vaults

	func testCheckLoginPassesForSameConfigAndMasterkey() async throws {
		try saveVaultAccount()
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "old"), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "new"))

		try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)
		XCTAssertEqual(["vault.cryptomator", "masterkey.cryptomator"].map { vaultPath.appendingPathComponent($0) }, cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath))
	}

	func testCheckLoginPassesForHubVaultWithSameConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = Data(HubTestFixtures.vaultConfigToken.utf8)
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)

		try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)
	}

	func testCheckLoginPassesForFormat7VaultWithSameMasterkey() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 7, passphrase: "old"), vaultConfigToken: nil)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 7, passphrase: "new"))

		try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)

		try serveVaultFile("vault.cryptomator", data: createVaultConfigToken())
		try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)
	}

	func testCheckLoginPassesForMissingVaultFolder() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: createVaultConfigToken())

		try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)
		XCTAssertEqual(["vault.cryptomator", "masterkey.cryptomator"].map { vaultPath.appendingPathComponent($0) }, cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath))
	}

	func testCheckLoginRefusesOtherMasterkeyNextToSameConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(Masterkey.createNew(), vaultVersion: 999))

		await assertLoginIsRefused(.loginHoldsOtherVaults, by: checkLoginHoldsAccountVaults)
	}

	func testCheckLoginPassesForMasterkeyFileNextToSameHubConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = Data(HubTestFixtures.vaultConfigToken.utf8)
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)

		for foundMasterkey in try [masterkey, Masterkey.createNew()] as [Masterkey] {
			try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(foundMasterkey, vaultVersion: 999))
			try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)
		}
	}

	/// The cache refreshes the config before the masterkey file, so the same config alone doesn't prove the vault.
	func testCheckLoginAsksForSameMasterkeyFileConfigWithoutComparableKeys() async throws {
		try saveVaultAccount()
		let vaultConfigToken = try createVaultConfigToken()
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)

		cacheVault(masterkeyFileData: Data("neither JSON nor JWE".utf8), vaultConfigToken: vaultConfigToken)
		try await assertLoginFindsChangedVaults(["Vault"], by: checkLoginHoldsAccountVaults)

		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: vaultConfigToken)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999))
		try await assertLoginFindsChangedVaults(["Vault"], by: checkLoginHoldsAccountVaults)
	}

	private struct VaultFiles {
		let vaultConfigToken: Data?
		let key: Data?
	}

	private struct VaultConversion {
		let name: String
		let cached: VaultFiles
		let found: VaultFiles
		let changedVaultNames: [String]
	}

	/// No conversion keeps the ID in the vault config, but all of them keep the key.
	func testCheckLoginAfterVaultWasConvertedOnAnotherDevice() async throws {
		try saveVaultAccount()
		let masterkeyFile = try exportMasterkey(masterkey, vaultVersion: 999)
		let hubKey = Data(HubTestFixtures.encryptedVaultKey.utf8)
		let hubConfig = Data(HubTestFixtures.vaultConfigToken.utf8)
		let passwordVault = try VaultFiles(vaultConfigToken: createVaultConfigToken(), key: masterkeyFile)
		let vaultWithNewConfig = try VaultFiles(vaultConfigToken: createVaultConfigToken(id: UUID().uuidString), key: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "new"))
		let conversions = try [
			VaultConversion(name: "to Hub with the old masterkey file left behind", cached: passwordVault, found: VaultFiles(vaultConfigToken: hubConfig, key: masterkeyFile), changedVaultNames: []),
			VaultConversion(name: "to Hub, unlocked here since", cached: VaultFiles(vaultConfigToken: hubConfig, key: masterkeyFile), found: VaultFiles(vaultConfigToken: hubConfig, key: nil), changedVaultNames: []),
			VaultConversion(name: "config restored", cached: passwordVault, found: vaultWithNewConfig, changedVaultNames: []),
			VaultConversion(name: "to Hub", cached: passwordVault, found: VaultFiles(vaultConfigToken: hubConfig, key: nil), changedVaultNames: ["Vault"]),
			VaultConversion(name: "to another Hub config", cached: VaultFiles(vaultConfigToken: hubConfig, key: hubKey), found: VaultFiles(vaultConfigToken: createVaultConfigToken(keyId: "hub+https://example.com/api/vaults/1"), key: nil), changedVaultNames: ["Vault"]),
			VaultConversion(name: "Hub to password", cached: VaultFiles(vaultConfigToken: hubConfig, key: hubKey), found: vaultWithNewConfig, changedVaultNames: ["Vault"]),
			VaultConversion(name: "format 7 to 8", cached: VaultFiles(vaultConfigToken: nil, key: exportMasterkey(masterkey, vaultVersion: 7)), found: passwordVault, changedVaultNames: ["Vault"])
		]
		for conversion in conversions {
			try cacheVault(masterkeyFileData: XCTUnwrap(conversion.cached.key), vaultConfigToken: conversion.cached.vaultConfigToken)
			cloudProviderMock.filesToDownload.removeAll()
			for (name, data) in ["vault.cryptomator": conversion.found.vaultConfigToken, "masterkey.cryptomator": conversion.found.key] {
				if let data {
					serveVaultFile(name, data: data)
				}
			}
			try await assertLoginFindsChangedVaults(conversion.changedVaultNames, conversion.name, by: checkLoginHoldsAccountVaults)
		}
	}

	func testCheckLoginRefusesWhenOnlySecondVaultMismatches() async throws {
		try saveVaultAccount()
		let secondVaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: delegateAccountUID, vaultPath: CloudPath("/Second"), vaultName: "Second")
		try accountManager.saveNewAccount(secondVaultAccount)
		let vaultConfigToken = try createVaultConfigToken()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		let secondMasterkey = try Masterkey.createNew()
		let secondVaultConfigToken = try createVaultConfigToken(id: UUID().uuidString, masterkey: secondMasterkey)
		let secondMasterkeyFileData = try exportMasterkey(secondMasterkey, vaultVersion: 999)
		vaultCacheMock.getCachedVaultWithVaultUIDClosure = { vaultUID in
			let isFirstVault = vaultUID == self.vaultUID
			return CachedVault(vaultUID: vaultUID, masterkeyFileData: isFirstVault ? masterkeyFileData : secondMasterkeyFileData, vaultConfigToken: isFirstVault ? vaultConfigToken : secondVaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		}
		for path in [vaultPath, secondVaultAccount.vaultPath] {
			cloudProviderMock.filesToDownload[path.appendingPathComponent("vault.cryptomator").path] = vaultConfigToken
			cloudProviderMock.filesToDownload[path.appendingPathComponent("masterkey.cryptomator").path] = masterkeyFileData
		}

		await assertLoginIsRefused(.loginHoldsOtherVaults, by: checkLoginHoldsAccountVaults)
		XCTAssertEqual(Set([vaultUID, secondVaultAccount.vaultUID]), Set(vaultCacheMock.getCachedVaultWithVaultUIDReceivedInvocations))
	}

	func testCheckLoginSkipsVaultsOfOtherAccounts() async throws {
		try saveVaultAccount()
		let otherAccountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: otherAccountUID, cloudProviderType: .dropbox))
		try accountManager.saveNewAccount(VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: otherAccountUID, vaultPath: CloudPath("/Other"), vaultName: "Other"))
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999))

		try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)
		XCTAssertEqual(["vault.cryptomator", "masterkey.cryptomator"].map { vaultPath.appendingPathComponent($0) }, cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath))
		XCTAssertEqual([vaultUID], vaultCacheMock.getCachedVaultWithVaultUIDReceivedInvocations)
	}

	func testCheckLoginPassesWithAnUnreadableVaultIfAnotherVaultMatches() async throws {
		let vaultConfigToken = try saveTwoVaultsWithSameConfig()

		for unreadableFileName in ["vault.cryptomator", "masterkey.cryptomator"] {
			for vaultConfigTokens in permutations(.success(vaultConfigToken), .failure(WebDAVError.httpError(statusCode: 503))) {
				try await assertLoginFindsChangedVaults([]) {
					try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, unreadableFileName: unreadableFileName)
				}
			}
		}
	}

	func testCheckLoginReturnsChangedVaultsOnlyWithoutASameOne() async throws {
		let sameFiles = try VaultFiles(vaultConfigToken: saveTwoVaultsWithSameConfig(), key: exportMasterkey(masterkey, vaultVersion: 999))
		let changedFiles = VaultFiles(vaultConfigToken: Data(HubTestFixtures.vaultConfigToken.utf8), key: nil)
		let otherFiles = try VaultFiles(vaultConfigToken: createVaultConfigToken(), key: exportMasterkey(Masterkey.createNew(), vaultVersion: 999))
		let paths = [vaultPath, CloudPath("/Second")]
		func serve(_ files: [VaultFiles]) {
			cloudProviderMock.filesToDownload.removeAll()
			for (path, files) in zip(paths, files) {
				cloudProviderMock.filesToDownload[path.appendingPathComponent("vault.cryptomator").path] = files.vaultConfigToken
				cloudProviderMock.filesToDownload[path.appendingPathComponent("masterkey.cryptomator").path] = files.key
			}
		}

		serve([changedFiles, changedFiles])
		let changedVaultNames = try await checkLoginHoldsAccountVaults()
		XCTAssertEqual(["Second", "Vault"], changedVaultNames.sorted())

		for files in [[changedFiles, sameFiles], [sameFiles, changedFiles]] {
			serve(files)
			try await assertLoginFindsChangedVaults([], by: checkLoginHoldsAccountVaults)
		}
		for files in [[changedFiles, otherFiles], [otherFiles, changedFiles]] {
			serve(files)
			await assertLoginIsRefused(.loginHoldsOtherVaults, by: checkLoginHoldsAccountVaults)
		}
	}

	func testCheckLoginReturnsAChangedVaultNextToAnUnreadableOne() async throws {
		_ = try saveTwoVaultsWithSameConfig()
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: Data(HubTestFixtures.vaultConfigToken.utf8))
		let vaultConfigToken = try createVaultConfigToken()

		for (vaultConfigTokens, changedVaultName) in zip(permutations(.success(vaultConfigToken), .failure(CloudProviderError.unauthorized)), ["Vault", "Second"]) {
			try await assertLoginFindsChangedVaults([changedVaultName]) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, readableFile: .success(nil))
			}
		}
	}

	func testCheckLoginRefusesOtherVaultNextToAnUnreadableOne() async throws {
		_ = try saveTwoVaultsWithSameConfig()
		let otherMasterkeyFileData = try exportMasterkey(Masterkey.createNew(), vaultVersion: 999)

		for vaultConfigTokens in try permutations(.success(createVaultConfigToken(id: UUID().uuidString)), .failure(CloudProviderError.unauthorized)) {
			await assertLoginIsRefused(.loginHoldsOtherVaults) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, readableFile: .success(nil), masterkeyFileData: otherMasterkeyFileData)
			}
		}
	}

	func testCheckLoginRefusesOtherMasterkeyFileNextToAnUnreadableConfig() async throws {
		let vaultConfigToken = try saveTwoVaultsWithSameConfig()
		let otherMasterkeyFileData = try exportMasterkey(Masterkey.createNew(), vaultVersion: 999)

		for vaultConfigTokens in permutations(.success(vaultConfigToken), .failure(CloudProviderError.unauthorized)) {
			await assertLoginIsRefused(.loginHoldsOtherVaults) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, readableFile: .success(otherMasterkeyFileData))
			}
		}
	}

	/// Another config doesn't prove another vault.
	func testCheckLoginCantReadVaultWithOtherConfigNextToAnUnreadableMasterkeyFile() async throws {
		_ = try saveTwoVaultsWithSameConfig()
		let otherVaultConfigToken = try createVaultConfigToken(id: UUID().uuidString)

		for vaultConfigTokens in permutations(.success(nil), .failure(CloudProviderError.unauthorized)) {
			await assertLoginIsRefused(.vaultsUnreadable) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, unreadableFileName: "masterkey.cryptomator", readableFile: .success(otherVaultConfigToken))
			}
		}
	}

	func testCheckLoginPassesWithAMissingFileNextToAnUnreadableOne() async throws {
		let vaultConfigToken = try saveTwoVaultsWithSameConfig()

		for unreadableFileName in ["vault.cryptomator", "masterkey.cryptomator"] {
			for vaultConfigTokens in permutations(.success(vaultConfigToken), .failure(CloudProviderError.unauthorized)) {
				try await assertLoginFindsChangedVaults([]) {
					try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, unreadableFileName: unreadableFileName, readableFile: .success(nil))
				}
			}
		}
	}

	func testCheckLoginPassesWithAnUnreadableVaultWithoutCachedFiles() async throws {
		let vaultConfigToken = try saveTwoVaultsWithSameConfig()
		let cachedVault = try XCTUnwrap(vaultCacheMock.getCachedVaultWithVaultUIDReturnValue)
		vaultCacheMock.getCachedVaultWithVaultUIDClosure = { vaultUID in
			guard vaultUID == self.vaultUID else {
				throw VaultCacheError.vaultNotFound
			}
			return cachedVault
		}

		try await assertLoginFindsChangedVaults([]) {
			try await self.checkLogin(findingVaultConfigTokens: [.success(vaultConfigToken), .failure(CloudProviderError.unauthorized)], readableFile: .success(nil))
		}
	}

	func testCheckLoginCantReadFormat7VaultWithConfigNextToAnUnreadableMasterkeyFile() async throws {
		let vaultConfigToken = try saveTwoVaultsWithSameConfig()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 7), vaultConfigToken: nil)

		for vaultConfigTokens in permutations(.success(nil), .failure(CloudProviderError.unauthorized)) {
			await assertLoginIsRefused(.vaultsUnreadable) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, unreadableFileName: "masterkey.cryptomator", readableFile: .success(vaultConfigToken))
			}
		}
	}

	func testCheckLoginComparesMovedVaultWithAnUnreadableFile() async throws {
		let vaultConfigToken = try saveTwoVaultsWithSameConfig()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: nil)

		for vaultConfigTokens in permutations(.success(vaultConfigToken), .failure(CloudProviderError.unauthorized)) {
			try await assertLoginFindsChangedVaults([]) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens)
			}
			for foundVaultConfigToken in [vaultConfigToken, Data(HubTestFixtures.vaultConfigToken.utf8)] {
				try await assertLoginFindsChangedVaults([]) {
					try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, unreadableFileName: "masterkey.cryptomator", readableFile: .success(foundVaultConfigToken))
				}
			}
		}
	}

	func testCheckLoginPassesWithAMasterkeyFileNextToAnUnreadableHubConfig() async throws {
		_ = try saveTwoVaultsWithSameConfig()
		let vaultConfigToken = Data(HubTestFixtures.vaultConfigToken.utf8)
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: vaultConfigToken)

		for vaultConfigTokens in permutations(.success(vaultConfigToken), .failure(CloudProviderError.unauthorized)) {
			try await assertLoginFindsChangedVaults([]) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, readableFile: .success(self.exportMasterkey(self.masterkey, vaultVersion: 999)))
			}
		}
	}

	/// A Hub vault normally has no masterkey file, and some servers refuse to read a missing file.
	func testCheckLoginPassesForSameHubConfigNextToAnUnreadableMasterkeyFile() async throws {
		_ = try saveTwoVaultsWithSameConfig()
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: Data(HubTestFixtures.vaultConfigToken.utf8))

		for vaultConfigTokens in permutations(.success(nil), .failure(CloudProviderError.unauthorized)) {
			try await assertLoginFindsChangedVaults([]) {
				try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, unreadableFileName: "masterkey.cryptomator")
			}
		}
	}

	func testCheckLoginNeedsReadableMasterkeyFileIfNoOtherVaultMatches() async throws {
		_ = try saveTwoVaultsWithSameConfig()

		for readError in [CloudProviderError.unauthorized, WebDAVError.httpError(statusCode: 405), URLError(.timedOut)] as [Error] {
			for vaultConfigTokens in permutations(.success(nil), .failure(readError)) {
				try await assertLoginFindsChangedVaults([]) {
					try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens)
				}
				await assertLoginIsRefused(.vaultsUnreadable) {
					try await self.checkLogin(findingVaultConfigTokens: vaultConfigTokens, unreadableFileName: "masterkey.cryptomator")
				}
			}
		}
	}

	func testCheckLoginCantReadVaultWithoutAReadableFile() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: createVaultConfigToken())

		for unreadableFileNames in [["vault.cryptomator"], ["masterkey.cryptomator"], ["vault.cryptomator", "masterkey.cryptomator"]] {
			cloudProviderMock.downloadFileFromToClosure = { cloudPath, _ in
				throw unreadableFileNames.contains(cloudPath.lastPathComponent) ? CloudProviderError.unauthorized : CloudProviderError.itemNotFound
			}
			await assertLoginIsRefused(.vaultsUnreadable, by: checkLoginHoldsAccountVaults)
		}
		XCTAssertFalse(vaultCacheMock.getCachedVaultWithVaultUIDCalled)
	}

	func testCheckLoginStopsWithoutConnectionAndAtAChangedServerKey() async throws {
		let vaultConfigToken = try saveTwoVaultsWithSameConfig()

		for vaultConfigTokens in permutations(.success(vaultConfigToken), .failure(CloudProviderError.noInternetConnection)) {
			await XCTAssertThrowsAsyncError(try await checkLogin(findingVaultConfigTokens: vaultConfigTokens)) { error in
				XCTAssert(error.isNoInternetConnectionError, "\(error)")
			}
		}
		for vaultConfigTokens in permutations(.success(vaultConfigToken), .failure(SFTPError.hostKeyMismatch)) {
			await XCTAssertThrowsAsyncError(try await checkLogin(findingVaultConfigTokens: vaultConfigTokens)) { error in
				XCTAssert(error.isServerKeyChangedError, "\(error)")
			}
		}
	}

	private func saveTwoVaultsWithSameConfig() throws -> Data {
		try saveVaultAccount()
		try accountManager.saveNewAccount(VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: delegateAccountUID, vaultPath: CloudPath("/Second"), vaultName: "Second"))
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		return vaultConfigToken
	}

	private func permutations(_ first: Result<Data?, Error>, _ second: Result<Data?, Error>) -> [[Result<Data?, Error>]] {
		return [[first, second], [second, first]]
	}

	/// - Parameter vaultConfigTokens: What the login finds for each of the two vaults. `nil` is a missing vault folder. A failure affects only the file named `unreadableFileName`.
	/// - Parameter readableFile: The other file of the vault with the failure. By default the cached vault config or `masterkeyFileData`, whatever key is cached.
	/// - Parameter masterkeyFileData: The masterkey file that the login finds. By default one with `masterkey`.
	private func checkLogin(findingVaultConfigTokens vaultConfigTokens: [Result<Data?, Error>], unreadableFileName: String = "vault.cryptomator", readableFile: Result<Data?, Error>? = nil, masterkeyFileData: Data? = nil) async throws -> [String] {
		let cachedVaultConfigToken = vaultCacheMock.getCachedVaultWithVaultUIDReturnValue?.vaultConfigToken
		let masterkeyFileData = try masterkeyFileData ?? exportMasterkey(masterkey, vaultVersion: 999)
		cloudProviderMock.downloadFileFromToClosure = { cloudPath, localURL in
			let isVaultConfig = cloudPath.lastPathComponent == "vault.cryptomator"
			let foundData: Data?
			switch vaultConfigTokens[cloudPath.path.hasPrefix("/Second") ? 1 : 0] {
			case let .success(vaultConfigToken):
				foundData = isVaultConfig || vaultConfigToken == nil ? vaultConfigToken : masterkeyFileData
			case let .failure(error) where cloudPath.lastPathComponent == unreadableFileName:
				throw error
			case .failure:
				if let readableFile {
					foundData = try readableFile.get()
				} else {
					foundData = isVaultConfig ? cachedVaultConfigToken : masterkeyFileData
				}
			}
			guard let data = foundData else {
				throw CloudProviderError.itemNotFound
			}
			try data.write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: data.count)
		}
		return try await checkLoginHoldsAccountVaults()
	}

	private func assertLoginFindsChangedVaults(_ expectedVaultNames: [String], _ message: String = "", by checkLogin: () async throws -> [String], file: StaticString = #filePath, line: UInt = #line) async throws {
		let changedVaultNames = try await checkLogin()
		XCTAssertEqual(expectedVaultNames, changedVaultNames, message, file: file, line: line)
	}

	private func assertLoginIsRefused(_ expectedError: CloudProviderAccountError, by checkLogin: () async throws -> [String], file: StaticString = #filePath, line: UInt = #line) async {
		await XCTAssertThrowsAsyncError(try await checkLogin(), file: file, line: line) { error in
			XCTAssertEqual(expectedError, error as? CloudProviderAccountError, file: file, line: line)
		}
	}

	// MARK: - Relink Cloud Vault

	func testRelinkCloudVault() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999, passphrase: "old"), vaultConfigToken: nil, vaultFolderNotFound: true)
		let targetMasterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999, passphrase: "new")
		let vaultConfigToken = try createVaultConfigToken()
		serveTargetFile("masterkey.cryptomator", data: targetMasterkeyFileData)
		serveTargetFile("vault.cryptomator", data: vaultConfigToken)
		let target = try await checkRelinkTarget()
		let downloadCallsCount = cloudProviderMock.downloadFileFromToCallsCount

		try await manager.relinkCloudVault(account: vaultAccount, to: relinkTargetPath, validated: target)
		let updatedAccount = try accountManager.getAccount(with: vaultUID)
		XCTAssertEqual(relinkTargetPath, updatedAccount.vaultPath)
		XCTAssertEqual("Moved", updatedAccount.vaultName)
		XCTAssertEqual(1, vaultCacheMock.cacheCallsCount)
		let cachedVault = try XCTUnwrap(vaultCacheMock.cacheReceivedEntry)
		XCTAssertEqual(vaultConfigToken, cachedVault.vaultConfigToken)
		XCTAssertEqual(targetMasterkeyFileData, cachedVault.masterkeyFileData)
		XCTAssertNil(cachedVault.masterkeyFileLastModifiedDate)
		XCTAssertNil(cachedVault.vaultConfigLastModifiedDate)
		XCTAssertFalse(cachedVault.vaultFolderNotFound)
		let managerMock = try XCTUnwrap(manager as? VaultManagerMock)
		XCTAssertEqual("Moved", managerMock.addedFileProviderDomainDisplayName[vaultUID])
		XCTAssertEqual(downloadCallsCount, cloudProviderMock.downloadFileFromToCallsCount)
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = cachedVault
		XCTAssertNil(manager.relinkNeed(forVaultUID: vaultUID))
	}

	func testRelinkCloudVaultKeepsCachedMasterkeyWithoutTargetMasterkey() async throws {
		try saveVaultAccount()
		let target = try cacheMovedVaultAndServeTarget()
		let cachedMasterkeyFileData = try XCTUnwrap(vaultCacheMock.getCachedVaultWithVaultUIDReturnValue).masterkeyFileData

		try await manager.relinkCloudVault(account: vaultAccount, to: relinkTargetPath, validated: target)
		XCTAssertEqual(cachedMasterkeyFileData, vaultCacheMock.cacheReceivedEntry?.masterkeyFileData)
	}

	func testRelinkCloudVaultIgnoresFailedDomainUpdate() async throws {
		try saveVaultAccount()
		let target = try cacheMovedVaultAndServeTarget()
		let managerMock = try XCTUnwrap(manager as? VaultManagerMock)
		managerMock.addFileProviderDomainError = CocoaError(.fileWriteUnknown)

		try await manager.relinkCloudVault(account: vaultAccount, to: relinkTargetPath, validated: target)
		XCTAssertEqual(relinkTargetPath, try accountManager.getAccount(with: vaultUID).vaultPath)
		XCTAssertEqual(1, vaultCacheMock.cacheCallsCount)
	}

	func testRelinkCloudVaultCopiesLockEntriesOnS3() async throws {
		try saveVaultAccount(cloudProviderType: .s3(type: .custom))
		let operationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		let target = try cacheMovedVaultAndServeTarget()

		try await manager.relinkCloudVault(account: vaultAccount, to: relinkTargetPath, validated: target)
		XCTAssertEqual([operationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: vaultPath))
		XCTAssertEqual([operationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: relinkTargetPath))
	}

	func testFailedAccountUpdateUndoesCopiedLockEntries() async throws {
		try saveVaultAccount(cloudProviderType: .s3(type: .custom))
		_ = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		let existingTargetOperationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: relinkTargetPath, receipt: Data("receipt".utf8))
		let target = try cacheMovedVaultAndServeTarget()
		let failingManager = createManager(vaultAccountManager: UpdateFailingVaultAccountManager(wrapped: accountManager))

		await XCTAssertThrowsAsyncError(try await failingManager.relinkCloudVault(account: vaultAccount, to: relinkTargetPath, validated: target))
		XCTAssertEqual([existingTargetOperationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: relinkTargetPath))
		XCTAssertEqual(vaultAccount, try accountManager.getAccount(with: vaultUID))
		XCTAssertFalse(vaultCacheMock.cacheCalled)
	}

	func testFailedCacheWriteUndoesEarlierWrites() async throws {
		try saveVaultAccount(cloudProviderType: .s3(type: .custom))
		_ = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		let target = try cacheMovedVaultAndServeTarget()
		vaultCacheMock.cacheThrowableError = CocoaError(.fileWriteUnknown)

		await XCTAssertThrowsAsyncError(try await manager.relinkCloudVault(account: vaultAccount, to: relinkTargetPath, validated: target))
		XCTAssertEqual(vaultAccount, try accountManager.getAccount(with: vaultUID))
		XCTAssert(try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: relinkTargetPath).isEmpty)
		XCTAssertFalse(vaultCacheMock.cacheCalled)
	}

	func testFailedUndoStopsUndoingEarlierWrites() async throws {
		try saveVaultAccount(cloudProviderType: .s3(type: .custom))
		let operationID = try moveLeftoverLockManager.addEntry(accountUID: delegateAccountUID, vaultPath: vaultPath, receipt: Data("receipt".utf8))
		let target = try cacheMovedVaultAndServeTarget()
		vaultCacheMock.cacheThrowableError = CocoaError(.fileWriteUnknown)
		let failingManager = createManager(vaultAccountManager: UpdateFailingVaultAccountManager(wrapped: accountManager, succeedingUpdates: 1))

		await XCTAssertThrowsAsyncError(try await failingManager.relinkCloudVault(account: vaultAccount, to: relinkTargetPath, validated: target))
		XCTAssertEqual(relinkTargetPath, try accountManager.getAccount(with: vaultUID).vaultPath)
		XCTAssertEqual([operationID], try moveLeftoverLockManager.entries(accountUID: delegateAccountUID, vaultPath: relinkTargetPath))
	}

	// MARK: Helper

	private let relinkTargetPath = CloudPath("/Moved")

	private func saveVaultAccount(cloudProviderType: CloudProviderType = .dropbox) throws {
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: cloudProviderType))
		try accountManager.saveNewAccount(vaultAccount)
	}

	private func cacheVault(masterkeyFileData: Data, vaultConfigToken: Data?, vaultFolderNotFound: Bool = false) {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil, vaultFolderNotFound: vaultFolderNotFound)
	}

	private func cacheMovedVaultAndServeTarget() throws -> VaultRelinkTarget {
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		return VaultRelinkTarget(match: .match, configToken: vaultConfigToken, masterkeyFileData: nil)
	}

	private func exportMasterkey(_ masterkey: Masterkey, vaultVersion: Int, passphrase: String = "PW") throws -> Data {
		return try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: vaultVersion, passphrase: passphrase, pepper: [UInt8](), scryptCostParam: 2)
	}

	private func createVaultConfigToken(keyId: String = "masterkeyfile:masterkey.cryptomator", id: String = "ABB9F673-F3E8-41A7-A43B-D29F5DA65068", format: Int = 8, masterkey: Masterkey? = nil) throws -> Data {
		let vaultConfig = VaultConfig(id: id, format: format, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		return try vaultConfig.toToken(keyId: keyId, rawKey: (masterkey ?? self.masterkey).rawKey)
	}

	private func serveTargetFile(_ name: String, data: Data) {
		cloudProviderMock.filesToDownload[relinkTargetPath.appendingPathComponent(name).path] = data
	}

	private func serveVaultFile(_ name: String, data: Data) {
		VaultManagerTests.serve(data, at: vaultPath.appendingPathComponent(name), in: cloudProviderMock)
	}

	private static func serve(_ data: Data, at cloudPath: CloudPath, in cloudProviderMock: CloudProviderMock) {
		cloudProviderMock.filesToDownload[cloudPath.path] = data
		cloudProviderMock.cloudMetadata[cloudPath.path] = CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: data.count, version: VaultManagerTests.version(of: data))
	}

	private static func version(of data: Data) -> CloudItemVersion {
		return CloudItemVersion(data.base64EncodedString())
	}

	private static func masterkeyFileUploadModes(in cloudProviderMock: CloudProviderMock) -> [CloudUploadMode] {
		return cloudProviderMock.uploadFileFromToModeReceivedInvocations.filter { $0.cloudPath.lastPathComponent == "masterkey.cryptomator" }.map(\.mode)
	}

	private static func masterkeyFileDownloadsCount(in cloudProviderMock: CloudProviderMock) -> Int {
		return cloudProviderMock.downloadFileFromToReceivedInvocations.filter { $0.cloudPath.lastPathComponent == "masterkey.cryptomator" }.count
	}

	private func vaultFileInCloud(_ name: String) -> Data? {
		return cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent(name).path]
	}

	/// The cache and the cloud hold the same masterkey file, and its password is saved for Face ID.
	@discardableResult
	private func setUpCurrentVaultFiles() throws -> Data {
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		let vaultConfigToken = try createVaultConfigToken()
		cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken)
		serveVaultFile("masterkey.cryptomator", data: masterkeyFileData)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)
		passwordManagerMock.savedPasswords[vaultUID] = passphrase
		serveUploads()
		return masterkeyFileData
	}

	/// By default, the mock keeps uploaded files apart from those to download and ignores the mode.
	private func serveUploads(beforeWriting: @escaping @Sendable (CloudPath) throws -> Void = { _ in }, afterWriting: @escaping @Sendable (CloudPath) throws -> Void = { _ in }) {
		let date = masterkeyFileLastModifiedDate
		cloudProviderMock.uploadFileFromToModeClosure = { [weak cloudProviderMock] localURL, cloudPath, mode in
			let cloudProviderMock = try XCTUnwrap(cloudProviderMock)
			try beforeWriting(cloudPath)
			let currentData = cloudProviderMock.filesToDownload[cloudPath.path]
			let isRefused = switch mode {
			case .createOnly:
				currentData != nil
			case .replace:
				false
			case let .replaceVersion(version):
				currentData.map(VaultManagerTests.version(of:)) != version
			}
			guard !isRefused else {
				throw CloudProviderError.itemAlreadyExists
			}
			try VaultManagerTests.serve(Data(contentsOf: localURL), at: cloudPath, in: cloudProviderMock)
			try afterWriting(cloudPath)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: date, size: nil)
		}
	}

	/// Another device stores the other file right before the first upload of the masterkey file reaches the cloud.
	private func serveUploads(replacingMasterkeyFileWith otherData: Data) {
		serveUploads(beforeWriting: { [weak cloudProviderMock] cloudPath in
			if let cloudProviderMock, cloudPath.lastPathComponent == "masterkey.cryptomator", VaultManagerTests.masterkeyFileUploadModes(in: cloudProviderMock).count == 1 {
				VaultManagerTests.serve(otherData, at: cloudPath, in: cloudProviderMock)
			}
		})
	}

	/// Like pCloud, serves the outdated contents without a version for the first downloads of the masterkey file, although a lookup reports the version of the current file.
	private func serveOutdatedMasterkeyFile(_ outdatedData: Data, downloads: Int) throws {
		let download = try XCTUnwrap(cloudProviderMock.downloadFileFromToClosure)
		cloudProviderMock.downloadFileFromToClosure = { [weak cloudProviderMock] cloudPath, localURL in
			guard let cloudProviderMock, cloudPath.lastPathComponent == "masterkey.cryptomator", VaultManagerTests.masterkeyFileDownloadsCount(in: cloudProviderMock) <= downloads else {
				return try await download(cloudPath, localURL)
			}
			try outdatedData.write(to: localURL)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: outdatedData.count)
		}
	}

	private func backupName(for masterkeyFileData: Data) -> String {
		let hash = SHA256.hash(data: masterkeyFileData).map { String(format: "%02X", $0) }.joined()
		return "masterkey.cryptomator.\(hash.prefix(8)).bkup"
	}

	private func assertPassphraseIsReset(file: StaticString = #filePath, line: UInt = #line) async throws {
		let replacedData = vaultFileInCloud("masterkey.cryptomator")
		let mode = replacedData.map { CloudUploadMode.replaceVersion(VaultManagerTests.version(of: $0)) } ?? .createOnly
		let replacedBackupName = replacedData.map(backupName)
		try await manager.verifyRecoveryKey(masterkey, forVaultUID: vaultUID)
		try await manager.resetPassphrase(masterkey: masterkey, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		let uploads = cloudProviderMock.uploadFileFromToModeReceivedInvocations
		XCTAssertEqual([replacedBackupName, "masterkey.cryptomator"].compactMap(\.self), uploads.map(\.cloudPath.lastPathComponent), file: file, line: line)
		XCTAssertEqual(mode, uploads.last?.mode, file: file, line: line)
		XCTAssertEqual(replacedData, replacedBackupName.flatMap(vaultFileInCloud), file: file, line: line)
		try assertLocalCopiesMatchCloud(password: "NewPassword", file: file, line: line)
		assertLocalFilesInRemovedScratchFolders(file: file, line: line)
	}

	private func assertPasswordIsRejected(_ password: String) async {
		await XCTAssertThrowsAsyncError(try await manager.verifyPassword(password, forVaultUID: vaultUID)) { error in
			XCTAssertEqual(.invalidPassphrase, error as? MasterkeyFileError)
		}
	}

	private func assertMasterkeyFileInCloud(opensWith password: String, file: StaticString = #filePath, line: UInt = #line) throws {
		let masterkeyFile = try MasterkeyFile.withContentFromData(data: XCTUnwrap(vaultFileInCloud("masterkey.cryptomator"), file: file, line: line))
		XCTAssertEqual(999, masterkeyFile.version, file: file, line: line)
		XCTAssertEqual(masterkey, try masterkeyFile.unlock(passphrase: password), file: file, line: line)
	}

	private func assertLocalCopiesMatchCloud(password: String, file: StaticString = #filePath, line: UInt = #line) throws {
		try assertMasterkeyFileInCloud(opensWith: password, file: file, line: line)
		let cachedMasterkeyFile = try XCTUnwrap(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateReceivedArguments, file: file, line: line)
		XCTAssertEqual(vaultFileInCloud("masterkey.cryptomator"), cachedMasterkeyFile.data, file: file, line: line)
		XCTAssertNil(cachedMasterkeyFile.lastModifiedDate, file: file, line: line)
		XCTAssertEqual(password, passwordManagerMock.savedPasswords[vaultUID], file: file, line: line)
	}

	private func assertLocalCopiesAreUntouched(file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertFalse(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateCalled, file: file, line: line)
		XCTAssertFalse(vaultCacheMock.cacheCalled, file: file, line: line)
		XCTAssertFalse(vaultCacheMock.refreshVaultCacheForWithCalled, file: file, line: line)
		XCTAssertEqual(passphrase, passwordManagerMock.savedPasswords[vaultUID], file: file, line: line)
	}

	private func assertNothingIsWritten(file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertFalse(cloudProviderMock.uploadFileFromToModeCalled, file: file, line: line)
		assertLocalCopiesAreUntouched(file: file, line: line)
	}

	private func XCTAssertItemNotFound(_ error: Error, name: String, file: StaticString = #filePath, line: UInt = #line) {
		guard case let LocalizedCloudProviderError.itemNotFound(cloudPath) = error else {
			XCTFail("Threw the wrong error: \(error)", file: file, line: line)
			return
		}
		XCTAssertEqual(name, cloudPath.lastPathComponent, file: file, line: line)
	}

	private func checkLoginHoldsAccountVaults() async throws -> [String] {
		return try await manager.checkLoginHoldsAccountVaults(accountUID: delegateAccountUID, provider: cloudProviderMock)
	}

	private func checkRelinkTarget() async throws -> VaultRelinkTarget {
		return try await manager.checkRelinkTarget(forVaultUID: vaultUID, provider: cloudProviderMock, vaultPath: relinkTargetPath, localRootURL: nil)
	}

	private func createManager(providerManager: CloudProviderDBManager? = nil, vaultAccountManager: VaultAccountManager) -> VaultDBManager {
		return VaultManagerMock(providerManager: providerManager ?? self.providerManager, vaultAccountManager: vaultAccountManager, vaultCache: vaultCacheMock, passwordManager: passwordManagerMock, masterkeyCacheManager: masterkeyCacheManagerMock, masterkeyCacheHelper: masterkeyCacheHelperMock, moveLeftoverLockManager: moveLeftoverLockManager)
	}

	private func XCTAssertVaultFolderNotFound(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
		guard case VaultManagerError.vaultFolderNotFound = error else {
			XCTFail("Throws the wrong error: \(error)", file: file, line: line)
			return
		}
	}

	private func manualUnlockVaultV8() throws {
		let kek = try setupManualUnlockTest(vaultVersion: 8)
		let decorator = try manager.manualUnlockVault(withUID: vaultUID, kek: kek)
		XCTAssert(decorator is VaultFormat8ProviderDecorator, "Decorator is not a VaultFormat8ProviderDecorator")
	}

	/**
	 Helper method to setup for manual unlock tests.

	 - returns the derived KEK from the masterkey file with the default passphrase
	 */
	private func setupManualUnlockTest(vaultVersion: Int) throws -> [UInt8] {
		let account = CloudProviderAccount(accountUID: delegateAccountUID, cloudProviderType: .dropbox)
		try providerAccountManager.saveNewAccount(account)
		try accountManager.saveNewAccount(vaultAccount)

		var vaultConfigToken: Data?
		var masterkeyFileVaultVersion = vaultVersion
		if !isLegacyVault(vaultVersion: vaultVersion) {
			let vaultConfig = VaultConfig(id: "ABB9F673-F3E8-41A7-A43B-D29F5DA65068", format: vaultVersion, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
			vaultConfigToken = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)
			masterkeyFileVaultVersion = 999
		}
		let masterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: masterkeyFileVaultVersion, passphrase: passphrase, pepper: [UInt8](), scryptCostParam: 2)
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		let masterkeyFile = try MasterkeyFile.withContentFromData(data: masterkeyFileData)
		return try masterkeyFile.deriveKey(passphrase: passphrase)
	}

	private func getCachedVaultFromMock(withVaultUID vaultUID: String) throws -> CachedVault {
		XCTAssertEqual(1, vaultCacheMock.cacheCallsCount)
		let cachedVault = try XCTUnwrap(vaultCacheMock.cacheReceivedEntry)
		XCTAssertEqual(vaultUID, cachedVault.vaultUID)
		return cachedVault
	}

	private func isLegacyVault(vaultVersion: Int) -> Bool {
		return vaultVersion < 8
	}

	private func assertUpdatedVaultCache(with expectedMasterkeyFileData: Data) throws {
		let receivedArguments = try XCTUnwrap(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateReceivedArguments)
		XCTAssertNil(receivedArguments.lastModifiedDate)
		XCTAssertEqual(expectedMasterkeyFileData, receivedArguments.data)
		XCTAssertEqual(vaultUID, receivedArguments.vaultUID)
		XCTAssertFalse(vaultCacheMock.refreshVaultCacheForWithCalled)
		XCTAssertFalse(vaultCacheMock.cacheCalled)
	}

	private func assertChangedPassphrase(from oldPassphrase: String, to newPassphrase: String) throws {
		let uploadedMasterkeyFileData = try getUploadedMasterkeyFileData()
		let uploadedMasterkeyFile = try MasterkeyFile.withContentFromData(data: uploadedMasterkeyFileData)
		let uploadedMasterkey = try uploadedMasterkeyFile.unlock(passphrase: newPassphrase)
		XCTAssertThrowsError(try uploadedMasterkeyFile.unlock(passphrase: oldPassphrase)) { error in
			XCTAssertEqual(.invalidPassphrase, error as? MasterkeyFileError)
		}
		XCTAssertEqual(masterkey.rawKey, uploadedMasterkey.rawKey)
		try assertUpdatedVaultCache(with: uploadedMasterkeyFileData)
	}

	private func assertLocalFilesInRemovedScratchFolders(expectedFolderCount: Int? = nil, file: StaticString = #filePath, line: UInt = #line) {
		let localURLs = cloudProviderMock.uploadFileFromToModeReceivedInvocations.map(\.localURL) + cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.localURL)
		XCTAssertFalse(localURLs.isEmpty, file: file, line: line)
		let scratchFolders = Set(localURLs.map { $0.deletingLastPathComponent() })
		if let expectedFolderCount {
			XCTAssertEqual(expectedFolderCount, scratchFolders.count, file: file, line: line)
		}
		for scratchFolder in scratchFolders {
			XCTAssertEqual(AppTemporaryDirectory.url().path, scratchFolder.deletingLastPathComponent().path, file: file, line: line)
			XCTAssertFalse(FileManager.default.fileExists(atPath: scratchFolder.path), file: file, line: line)
		}
	}

	private func getUploadedMasterkeyFileData() throws -> Data {
		return try getUploadedData(at: vaultPath.appendingPathComponent("masterkey.cryptomator"))
	}

	private func getUploadedVaultConfigData() throws -> Data {
		return try getUploadedData(at: vaultPath.appendingPathComponent("vault.cryptomator"))
	}

	private func getUploadedData(at cloudPath: CloudPath) throws -> Data {
		let uploadedFileURL = cloudProviderMock.uploadFileFromToModeReceivedInvocations
			.filter { $0.cloudPath == cloudPath }
			.map { cloudProviderMock.tmpDir.appending(cloudPath: $0.cloudPath) }
			.first
		return try Data(contentsOf: XCTUnwrap(uploadedFileURL))
	}
}

private final class UpdateFailingVaultAccountManager: VaultAccountManager {
	private let wrapped: VaultAccountManager
	private let succeedingUpdates: Int
	private var updateCallsCount = 0

	init(wrapped: VaultAccountManager, succeedingUpdates: Int = 0) {
		self.wrapped = wrapped
		self.succeedingUpdates = succeedingUpdates
	}

	func saveNewAccount(_ account: VaultAccount) throws {
		try wrapped.saveNewAccount(account)
	}

	func removeAccount(with vaultUID: String) throws {
		try wrapped.removeAccount(with: vaultUID)
	}

	func removeAccounts(with vaultUIDs: [String]) throws {
		try wrapped.removeAccounts(with: vaultUIDs)
	}

	func getAccount(with vaultUID: String) throws -> VaultAccount {
		return try wrapped.getAccount(with: vaultUID)
	}

	func getAllAccounts() throws -> [VaultAccount] {
		return try wrapped.getAllAccounts()
	}

	func updateAccount(_ account: VaultAccount) throws {
		updateCallsCount += 1
		guard updateCallsCount > succeedingUpdates else {
			try wrapped.updateAccount(account)
			return
		}
		throw CocoaError(.fileWriteUnknown)
	}
}

struct VaultDetails: VaultItem {
	let name: String
	let vaultPath: CloudPath
}

extension Masterkey: Equatable {
	public static func == (lhs: Masterkey, rhs: Masterkey) -> Bool {
		return lhs.rawKey == rhs.rawKey
	}
}

class VaultPasswordManagerMock: VaultPasswordManager {
	var savedPasswords = [String: String]()
	var removedPasswords = [String]()
	var setPasswordError: Error?

	func setPassword(_ password: String, forVaultUID vaultUID: String) throws {
		if let setPasswordError {
			throw setPasswordError
		}
		savedPasswords[vaultUID] = password
	}

	func getPassword(forVaultUID vaultUID: String, context _: LAContext) throws -> String {
		guard let password = savedPasswords[vaultUID] else {
			throw VaultPasswordManagerError.passwordNotFound
		}
		return password
	}

	func removePassword(forVaultUID vaultUID: String) throws {
		removedPasswords.append(vaultUID)
	}

	func hasPassword(forVaultUID vaultUID: String) throws -> Bool {
		return savedPasswords[vaultUID] != nil
	}
}
