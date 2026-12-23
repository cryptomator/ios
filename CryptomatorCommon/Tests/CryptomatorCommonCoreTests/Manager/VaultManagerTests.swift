//
//  VaultManagerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Philipp Schmid on 02.11.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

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
	let webDAVCredentialManagerMock: WebDAVCredentialManagerMock
	private let provider: CloudProvider

	init(provider: CloudProvider, accountManager: CloudProviderAccountDBManager) {
		let webDAVCredentialManagerMock = WebDAVCredentialManagerMock()
		self.webDAVCredentialManagerMock = webDAVCredentialManagerMock
		self.provider = provider
		super.init(accountManager: accountManager, s3CredentialManager: S3CredentialManagerTypeMock(), webDAVCredentialManager: webDAVCredentialManagerMock)
	}

	override func getProvider(with accountUID: String) throws -> CloudProvider {
		return provider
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
		cloudProviderMock.uploadFileLastModifiedDate["/Vault/masterkey.cryptomator"] = masterkeyFileLastModifiedDate
		let newPassphrase = "NewPassword"

		try await manager.changePassphrase(oldPassphrase: oldPassphrase, newPassphrase: newPassphrase, forVaultUID: vaultUID)
		try assertChangedPassphrase(from: oldPassphrase, to: newPassphrase)
		XCTAssertEqual(1, passwordManagerMock.savedPasswords.count)
		XCTAssertEqual(newPassphrase, passwordManagerMock.savedPasswords[vaultUID])
	}

	func testChangePassphraseSucceedsWithFailedCacheWrite() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: nil)
		passwordManagerMock.savedPasswords[vaultUID] = passphrase
		vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateThrowableError = CocoaError(.fileWriteUnknown)

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		XCTAssertNoThrow(try MasterkeyFile.withContentFromData(data: getUploadedMasterkeyFileData()).unlock(passphrase: "NewPassword"))
		XCTAssertEqual(passphrase, passwordManagerMock.savedPasswords[vaultUID])
	}

	func testChangePassphraseSucceedsWithFailedPasswordManager() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: nil)
		passwordManagerMock.savedPasswords[vaultUID] = passphrase
		passwordManagerMock.setPasswordError = CocoaError(.fileWriteUnknown)

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		let cachedMasterkeyFileData = try XCTUnwrap(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateReceivedArguments).data
		XCTAssertNoThrow(try MasterkeyFile.withContentFromData(data: cachedMasterkeyFileData).unlock(passphrase: "NewPassword"))
	}

	func testChangePassphraseSucceedsWithUploadThatFailedAfterReachingCloud() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: nil)
		passwordManagerMock.savedPasswords[vaultUID] = passphrase
		let masterkeyPath = vaultPath.appendingPathComponent("masterkey.cryptomator")
		cloudProviderMock.cloudMetadata[masterkeyPath.path] = CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: masterkeyPath, itemType: .file, lastModifiedDate: masterkeyFileLastModifiedDate, size: nil)
		cloudProviderMock.uploadFileFromToReplaceExistingClosure = { [cloudProviderMock] localURL, cloudPath, _ in
			cloudProviderMock?.filesToDownload[cloudPath.path] = try Data(contentsOf: localURL)
			throw CloudProviderError.noInternetConnection
		}

		try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)

		let cachedMasterkeyFile = try XCTUnwrap(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateReceivedArguments)
		XCTAssertEqual(cloudProviderMock.filesToDownload[masterkeyPath.path], cachedMasterkeyFile.data)
		XCTAssertEqual(masterkeyFileLastModifiedDate, cachedMasterkeyFile.lastModifiedDate)
		XCTAssertEqual("NewPassword", passwordManagerMock.savedPasswords[vaultUID])
		assertLocalFilesInRemovedScratchFolders()
	}

	func testChangePassphraseFailsWithFailedUpload() async throws {
		try saveVaultAccount()
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		cacheVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: nil)
		passwordManagerMock.savedPasswords[vaultUID] = passphrase
		cloudProviderMock.uploadFileFromToReplaceExistingThrowableError = CloudProviderError.quotaInsufficient

		// The cloud holds either no masterkey file, so that the check for the uploaded one fails too, or still the old one.
		for cloudMasterkeyFileData in [nil, masterkeyFileData] {
			cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent("masterkey.cryptomator").path] = cloudMasterkeyFileData
			await XCTAssertThrowsAsyncError(try await manager.changePassphrase(oldPassphrase: passphrase, newPassphrase: "NewPassword", forVaultUID: vaultUID)) { error in
				guard case LocalizedCloudProviderError.quotaInsufficient = error else {
					XCTFail("Threw the wrong error: \(error)")
					return
				}
			}
		}

		XCTAssertEqual(2, cloudProviderMock.downloadFileFromToCallsCount)
		XCTAssertNil(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateReceivedArguments)
		XCTAssertEqual(passphrase, passwordManagerMock.savedPasswords[vaultUID])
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
		providerManager.webDAVCredentialManagerMock.getCredentialFromKeychainWithClosure = { $0 == otherAccountUID ? otherCredential : nil }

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

		try await checkLoginHoldsAccountVaults()
		XCTAssertEqual(["vault.cryptomator", "masterkey.cryptomator"].map { vaultPath.appendingPathComponent($0) }, cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath))
	}

	func testCheckLoginPassesForHubVaultWithSameConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = Data(HubTestFixtures.vaultConfigToken.utf8)
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)

		try await checkLoginHoldsAccountVaults()
	}

	func testCheckLoginComparesFormat7VaultLikeRelink() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 7, passphrase: "old"), vaultConfigToken: nil)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 7, passphrase: "new"))

		try await checkLoginHoldsAccountVaults()

		try serveVaultFile("vault.cryptomator", data: createVaultConfigToken())
		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssertEqual(.loginHoldsOtherVaults, error as? CloudProviderAccountError)
		}
	}

	func testCheckLoginPassesForMissingVaultFolder() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: createVaultConfigToken())

		try await checkLoginHoldsAccountVaults()
		XCTAssertEqual(["vault.cryptomator", "masterkey.cryptomator"].map { vaultPath.appendingPathComponent($0) }, cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath))
	}

	func testCheckLoginRefusesOtherMasterkeyNextToSameConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = try createVaultConfigToken()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(Masterkey.createNew(), vaultVersion: 999))

		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssertEqual(.loginHoldsOtherVaults, error as? CloudProviderAccountError)
		}
	}

	func testCheckLoginRefusesHubKeyNextToSameMasterkeyFileConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = try createVaultConfigToken()
		cacheVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999))

		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssertEqual(.loginHoldsOtherVaults, error as? CloudProviderAccountError)
		}
	}

	func testCheckLoginRefusesMasterkeyFileNextToSameHubConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = Data(HubTestFixtures.vaultConfigToken.utf8)
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)
		try serveVaultFile("masterkey.cryptomator", data: exportMasterkey(masterkey, vaultVersion: 999))

		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssertEqual(.loginHoldsOtherVaults, error as? CloudProviderAccountError)
		}
	}

	func testCheckLoginRefusesUnreadableCachedKeyNextToSameConfig() async throws {
		try saveVaultAccount()
		let vaultConfigToken = try createVaultConfigToken()
		cacheVault(masterkeyFileData: Data("neither JSON nor JWE".utf8), vaultConfigToken: vaultConfigToken)
		serveVaultFile("vault.cryptomator", data: vaultConfigToken)

		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssertEqual(.loginHoldsOtherVaults, error as? CloudProviderAccountError)
		}
	}

	func testCheckLoginRefusesWhenOnlySecondVaultMismatches() async throws {
		try saveVaultAccount()
		let secondVaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: delegateAccountUID, vaultPath: CloudPath("/Second"), vaultName: "Second")
		try accountManager.saveNewAccount(secondVaultAccount)
		let vaultConfigToken = try createVaultConfigToken()
		let secondVaultConfigToken = try createVaultConfigToken(id: UUID().uuidString)
		let masterkeyFileData = try exportMasterkey(masterkey, vaultVersion: 999)
		vaultCacheMock.getCachedVaultWithVaultUIDClosure = { vaultUID in
			CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultUID == self.vaultUID ? vaultConfigToken : secondVaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		}
		for path in [vaultPath, secondVaultAccount.vaultPath] {
			cloudProviderMock.filesToDownload[path.appendingPathComponent("vault.cryptomator").path] = vaultConfigToken
			cloudProviderMock.filesToDownload[path.appendingPathComponent("masterkey.cryptomator").path] = masterkeyFileData
		}

		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssertEqual(.loginHoldsOtherVaults, error as? CloudProviderAccountError)
		}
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

		try await checkLoginHoldsAccountVaults()
		XCTAssertEqual(["vault.cryptomator", "masterkey.cryptomator"].map { vaultPath.appendingPathComponent($0) }, cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.cloudPath))
		XCTAssertEqual([vaultUID], vaultCacheMock.getCachedVaultWithVaultUIDReceivedInvocations)
	}

	func testCheckLoginPropagatesProviderErrors() async throws {
		try saveVaultAccount()
		try cacheVault(masterkeyFileData: exportMasterkey(masterkey, vaultVersion: 999), vaultConfigToken: createVaultConfigToken())

		cloudProviderMock.downloadFileFromToThrowableError = CloudProviderError.unauthorized
		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssert(error.isUnauthorizedError, "\(error)")
		}

		cloudProviderMock.downloadFileFromToThrowableError = CloudProviderError.noInternetConnection
		await XCTAssertThrowsAsyncError(try await checkLoginHoldsAccountVaults()) { error in
			XCTAssert(error.isNoInternetConnectionError, "\(error)")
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

	private func createVaultConfigToken(keyId: String = "masterkeyfile:masterkey.cryptomator", id: String = "ABB9F673-F3E8-41A7-A43B-D29F5DA65068", format: Int = 8) throws -> Data {
		let vaultConfig = VaultConfig(id: id, format: format, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		return try vaultConfig.toToken(keyId: keyId, rawKey: masterkey.rawKey)
	}

	private func serveTargetFile(_ name: String, data: Data) {
		cloudProviderMock.filesToDownload[relinkTargetPath.appendingPathComponent(name).path] = data
	}

	private func serveVaultFile(_ name: String, data: Data) {
		cloudProviderMock.filesToDownload[vaultPath.appendingPathComponent(name).path] = data
	}

	private func checkLoginHoldsAccountVaults() async throws {
		try await manager.checkLoginHoldsAccountVaults(accountUID: delegateAccountUID, provider: cloudProviderMock)
	}

	private func checkRelinkTarget() async throws -> VaultRelinkTarget {
		return try await manager.checkRelinkTarget(forVaultUID: vaultUID, provider: cloudProviderMock, vaultPath: relinkTargetPath, localRootURL: nil)
	}

	private func createManager(vaultAccountManager: VaultAccountManager) -> VaultDBManager {
		return VaultManagerMock(providerManager: providerManager, vaultAccountManager: vaultAccountManager, vaultCache: vaultCacheMock, passwordManager: passwordManagerMock, masterkeyCacheManager: masterkeyCacheManagerMock, masterkeyCacheHelper: masterkeyCacheHelperMock, moveLeftoverLockManager: moveLeftoverLockManager)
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
		XCTAssertEqual(masterkeyFileLastModifiedDate, receivedArguments.lastModifiedDate)
		XCTAssertEqual(expectedMasterkeyFileData, receivedArguments.data)
		XCTAssertEqual(vaultUID, receivedArguments.vaultUID)
		XCTAssertFalse(vaultCacheMock.refreshVaultCacheForWithCalled)
		XCTAssertFalse(vaultCacheMock.cacheCalled)
	}

	private func assertChangedPassphrase(from oldPassphrase: String, to newPassphrase: String) throws {
		XCTAssertEqual(1, cloudProviderMock.uploadFileFromToReplaceExistingCallsCount)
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
		let localURLs = cloudProviderMock.uploadFileFromToReplaceExistingReceivedInvocations.map(\.localURL) + cloudProviderMock.downloadFileFromToReceivedInvocations.map(\.localURL)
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
		let uploadedFileURL = cloudProviderMock.uploadFileFromToReplaceExistingReceivedInvocations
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

	func getPassword(forVaultUID vaultUID: String, context: LAContext) throws -> String {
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
