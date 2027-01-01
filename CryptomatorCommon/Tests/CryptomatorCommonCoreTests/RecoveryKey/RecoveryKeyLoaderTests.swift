//
//  RecoveryKeyLoaderTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import XCTest
@testable import CryptomatorCommonCore

class RecoveryKeyLoaderTests: XCTestCase {
	private let vaultUID = "VaultUID-12345"
	private let masterkeyPath = CloudPath("/Vault/masterkey.cryptomator")
	private var masterkey: Masterkey!
	private var vaultCacheMock: VaultCacheMock!
	private var cloudProviderMock: CloudProviderMock!
	private var vaultAccountManager: VaultAccountManager!
	private var providerAccountManager: CloudProviderAccountDBManager!
	private var loader: RecoveryKeyLoader!
	private var expectedRecoveryKey: String!

	override func setUp() async throws {
		try await super.setUp()
		masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		expectedRecoveryKey = await RecoveryKeyEncoder.encode(rawKey: masterkey.rawKey)
		vaultCacheMock = VaultCacheMock()
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old"))
		cloudProviderMock = CloudProviderMock()

		providerAccountManager = CloudProviderAccountDBManager()
		let account = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .dropbox)
		try providerAccountManager.saveNewAccount(account)
		vaultAccountManager = VaultAccountDBManager()
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault"))
		loader = RecoveryKeyLoader(vaultCache: vaultCacheMock, vaultAccountManager: vaultAccountManager, providerManager: CloudProviderManagerMock(provider: cloudProviderMock, accountManager: providerAccountManager))
	}

	func testLoadRecoveryKeyFromCacheWithVaultConfig() async throws {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old"), vaultConfigToken: createVaultConfigToken())
		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "old")
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
		XCTAssertEqual(0, cloudProviderMock.downloadFileFromToCallsCount)
	}

	func testLoadRecoveryKeyFromCache() async throws {
		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "old")
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
		XCTAssertEqual(0, cloudProviderMock.downloadFileFromToCallsCount)
	}

	func testLoadRecoveryKeyWithPasswordChangedOnAnotherDevice() async throws {
		try uploadMasterkeyFile(createMasterkeyFile(password: "new"))
		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "new")
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
		assertCacheIsUntouched()
	}

	func testLoadRecoveryKeyWithProviderThatStillServesReplacedMasterkeyFile() async throws {
		let staleProviderMock = CloudProviderMock()
		staleProviderMock.filesToDownload[masterkeyPath.path] = try createMasterkeyFile(password: "old")
		try uploadMasterkeyFile(createMasterkeyFile(password: "new"))
		loader = RecoveryKeyLoader(vaultCache: vaultCacheMock, vaultAccountManager: vaultAccountManager, providerManager: StaleCloudProviderManagerMock(staleProvider: staleProviderMock, provider: cloudProviderMock, accountManager: providerAccountManager))

		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "new")

		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
	}

	/// The desktop app always writes version 999 when it resets a password with the recovery key.
	func testLoadRecoveryKeyWithPasswordAndVersionChangedOnAnotherDevice() async throws {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old", vaultVersion: 7))
		try uploadMasterkeyFile(createMasterkeyFile(password: "new"))
		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "new")
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
	}

	func testLoadRecoveryKeyWithWrongPassword() async throws {
		try uploadMasterkeyFile(createMasterkeyFile(password: "old"))
		await assertInvalidPassphrase(password: "wrong")
		XCTAssertEqual(1, cloudProviderMock.downloadFileFromToCallsCount)
	}

	func testLoadRecoveryKeyWithPasswordOfAnotherVaultAtTheSamePath() async throws {
		try uploadMasterkeyFile(createMasterkeyFile(createMasterkeyOfAnotherVault(), password: "other"))
		await assertKeyNotVerified(password: "other")
		assertCacheIsUntouched()
	}

	/// A cache refresh stores the config first, so it can end with the config of another vault next to the vault's own masterkey file.
	func testLoadRecoveryKeyWithVaultConfigOfAnotherVaultInCache() async throws {
		let otherMasterkey = try createMasterkeyOfAnotherVault()
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old"), vaultConfigToken: createVaultConfigToken(otherMasterkey))
		try uploadMasterkeyFile(createMasterkeyFile(otherMasterkey, password: "other"))
		await assertKeyNotVerified(password: "other")
		await assertKeyNotVerified(password: "old")
		await assertInvalidPassphrase(password: "wrong")
		assertCacheIsUntouched()
	}

	func testLoadRecoveryKeyWithMismatchingVaultConfigWhileOffline() async throws {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old"), vaultConfigToken: createVaultConfigToken(createMasterkeyOfAnotherVault()))
		cloudProviderMock.downloadFileFromToThrowableError = CloudProviderError.noInternetConnection
		await assertKeyNotVerified(password: "old")
	}

	func testLoadRecoveryKeyWithMismatchingVaultConfigAndUnchangedMasterkeyFile() async throws {
		let masterkeyFileData = try createMasterkeyFile(password: "old")
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: createVaultConfigToken(createMasterkeyOfAnotherVault()))
		uploadMasterkeyFile(masterkeyFileData)
		await assertKeyNotVerified(password: "old")
	}

	func testLoadRecoveryKeyWithVaultConfigAndPasswordChangedOnAnotherDevice() async throws {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old"), vaultConfigToken: createVaultConfigToken())
		try uploadMasterkeyFile(createMasterkeyFile(password: "new"))
		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "new")
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
	}

	/// The version MAC only covers the second half of the key.
	func testLoadRecoveryKeyWithSwappedEncryptionKeyInCloud() async throws {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old"), vaultConfigToken: createVaultConfigToken())
		try uploadMasterkeyFile(createMasterkeyFile(createMasterkeyWithSwappedEncryptionKey(), password: "new"))
		await assertKeyNotVerified(password: "new")
	}

	func testLoadRecoveryKeyWithSwappedEncryptionKeyInCache() async throws {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(createMasterkeyWithSwappedEncryptionKey(), password: "old"), vaultConfigToken: createVaultConfigToken())
		try uploadMasterkeyFile(createMasterkeyFile(password: "old"))
		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "old")
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
	}

	/// The recovery key is what restores a vault whose config is damaged.
	func testLoadRecoveryKeyWithDamagedVaultConfig() async throws {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: createMasterkeyFile(password: "old"), vaultConfigToken: Data("truncated".utf8))
		let recoveryKey = try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "old")
		XCTAssertEqual(expectedRecoveryKey, recoveryKey)
	}

	func testLoadRecoveryKeyWithDamagedMasterkeyFileInCloud() async {
		uploadMasterkeyFile(Data("{".utf8))
		await assertInvalidPassphrase(password: "new")
		assertCacheIsUntouched()
	}

	/// A cache refresh doesn't notice a damaged salt, and app versions up to 3.3.0 cached any masterkey file.
	func testLoadRecoveryKeyWithDamagedMasterkeyFileInCache() async throws {
		var masterkeyFile = try XCTUnwrap(JSONSerialization.jsonObject(with: createMasterkeyFile(password: "old")) as? [String: Any])
		masterkeyFile["scryptSalt"] = "#"
		for masterkeyFileData in try [Data("{".utf8), JSONSerialization.data(withJSONObject: masterkeyFile)] {
			vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try createCachedVault(masterkeyFileData: masterkeyFileData, vaultConfigToken: createVaultConfigToken())
			uploadMasterkeyFile(masterkeyFileData)
			await assertKeyNotVerified(password: "old")
		}
	}

	func testLoadRecoveryKeyWithWrongPasswordWhileOffline() async {
		cloudProviderMock.downloadFileFromToThrowableError = CloudProviderError.noInternetConnection
		await assertInvalidPassphrase(password: "wrong")
	}

	func testLoadRecoveryKeyWithExpiredLogin() async {
		cloudProviderMock.downloadFileFromToThrowableError = CloudProviderError.unauthorized
		await XCTAssertThrowsAsyncError(try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "new")) { error in
			XCTAssert(error.isUnauthorizedError)
		}
	}

	func testLoadRecoveryKeyWithChangedServerKey() async {
		cloudProviderMock.downloadFileFromToThrowableError = serverKeyChangedErrorMock
		await XCTAssertThrowsAsyncError(try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "new")) { error in
			XCTAssert(error.isServerKeyChangedError)
		}
	}

	func testLoadRecoveryKeyWithMissingCredential() async {
		let providerManagerMock = CloudProviderManagerMock(provider: cloudProviderMock, accountManager: providerAccountManager)
		providerManagerMock.getProviderError = CloudProviderAccountError.credentialMissing
		loader = RecoveryKeyLoader(vaultCache: vaultCacheMock, vaultAccountManager: vaultAccountManager, providerManager: providerManagerMock)
		await XCTAssertThrowsAsyncError(try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: "new")) { error in
			XCTAssert(error.isCredentialMissingError)
		}
	}

	private func assertInvalidPassphrase(password: String) async {
		await XCTAssertThrowsAsyncError(try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: password)) { error in
			guard case MasterkeyFileError.invalidPassphrase = error else {
				XCTFail("Threw wrong error: \(error)")
				return
			}
		}
	}

	private func assertKeyNotVerified(password: String) async {
		await XCTAssertThrowsAsyncError(try await loader.loadRecoveryKey(forVaultUID: vaultUID, password: password)) { error in
			guard case RecoveryKeyLoaderError.keyNotVerified = error else {
				XCTFail("Threw wrong error: \(error)")
				return
			}
		}
	}

	private func assertCacheIsUntouched() {
		XCTAssert(cloudProviderMock.downloadFileFromToCalled)
		XCTAssertFalse(vaultCacheMock.cacheCalled)
		XCTAssertFalse(vaultCacheMock.refreshVaultCacheForWithCalled)
		XCTAssertFalse(vaultCacheMock.setMasterkeyFileDataForVaultUIDLastModifiedDateCalled)
	}

	private func uploadMasterkeyFile(_ data: Data) {
		cloudProviderMock.filesToDownload[masterkeyPath.path] = data
	}

	private func createMasterkeyFile(_ masterkey: Masterkey? = nil, password: String, vaultVersion: Int = 999) throws -> Data {
		return try MasterkeyFile.lock(masterkey: masterkey ?? self.masterkey, vaultVersion: vaultVersion, passphrase: password, pepper: [UInt8](), scryptCostParam: 2)
	}

	private func createMasterkeyWithSwappedEncryptionKey() throws -> Masterkey {
		return try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x77, count: 64))
	}

	private func createMasterkeyOfAnotherVault() throws -> Masterkey {
		return try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x78, count: 32))
	}

	private func createVaultConfigToken(_ masterkey: Masterkey? = nil) throws -> Data {
		return try VaultConfig.createNew(format: 8, cipherCombo: .sivGcm, shorteningThreshold: 220).toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: (masterkey ?? self.masterkey).rawKey)
	}

	private func createCachedVault(masterkeyFileData: Data, vaultConfigToken: Data? = nil) -> CachedVault {
		return CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
	}
}
