//
//  VaultDBCacheTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Philipp Schmid on 10.07.21.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import Dependencies
import Foundation
import GRDB
import os
import XCTest
@testable import CryptomatorCloudAccessCore
@testable import CryptomatorCommonCore
@testable import CryptomatorCryptoLib

class VaultDBCacheTests: XCTestCase {
	private var vaultCache: VaultDBCache!
	private let vaultUID = UUID().uuidString
	private lazy var account: CloudProviderAccount = .init(accountUID: UUID().uuidString, cloudProviderType: .dropbox)
	private let vaultPath = CloudPath("/Vault")
	private lazy var vaultAccount: VaultAccount = .init(vaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: vaultPath, vaultName: "Vault")
	private let cloudProviderMock = CloudProviderMock()
	private var masterkeyFileData: Data!
	private var updatedMasterkeyFileData: Data!
	private var masterkey: Masterkey!
	private var updatedMasterkey: Masterkey!
	private var vaultConfigData: Data!
	private var updatedVaultConfigData: Data!
	private let vaultConfig = VaultConfig(id: "ABB9F673-F3E8-41A7-A43B-D29F5DA65068", format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
	private var defaultCachedVault: CachedVault!
	private let updatedMasterkeyFileLastModifiedDate = Date(timeIntervalSince1970: 100)
	private let updatedVaultConfigLastModifiedDate = Date(timeIntervalSince1970: 200)

	override func setUpWithError() throws {
		masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 32) + [UInt8](repeating: 0x77, count: 32))
		updatedMasterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x56, count: 32) + [UInt8](repeating: 0x78, count: 32))
		let password = "PW"
		masterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 999, passphrase: password, scryptCostParam: 2)
		updatedMasterkeyFileData = try MasterkeyFile.lock(masterkey: updatedMasterkey, vaultVersion: 999, passphrase: password, scryptCostParam: 2)
		vaultConfigData = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)
		updatedVaultConfigData = try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: updatedMasterkey.rawKey)
		defaultCachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigData, lastUpToDateCheck: Date(timeIntervalSince1970: 0), masterkeyFileLastModifiedDate: Date(timeIntervalSince1970: 0), vaultConfigLastModifiedDate: Date(timeIntervalSince1970: 0))

		vaultCache = VaultDBCache()
		try prepareDatabase()
	}

	func testCacheVault() throws {
		try vaultCache.cache(defaultCachedVault)
		let fetchedCachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		XCTAssertEqual(defaultCachedVault, fetchedCachedVault)
	}

	func testCacheVaultSettingVaultConfigLastModifiedDateWithoutVaultConfigData() throws {
		let invalidCachedVault = CachedVault(vaultUID: defaultCachedVault.vaultUID,
		                                     masterkeyFileData: defaultCachedVault.masterkeyFileData,
		                                     vaultConfigToken: nil,
		                                     lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck,
		                                     masterkeyFileLastModifiedDate: nil,
		                                     vaultConfigLastModifiedDate: Date())
		XCTAssertThrowsError(try vaultCache.cache(invalidCachedVault)) { error in
			guard let error = error as? DatabaseError, error.message == "CHECK constraint failed: NOT (vaultConfigLastModifiedDate IS NOT NULL AND vaultConfigToken IS NULL)" else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testCascadeOnVaultAccountDeletion() throws {
		@Dependency(\.database) var database

		try vaultCache.cache(defaultCachedVault)

		_ = try database.write { db in
			try vaultAccount.delete(db)
		}
		XCTAssertThrowsError(try vaultCache.getCachedVault(withVaultUID: vaultUID)) { error in
			guard case VaultCacheError.vaultNotFound = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	// MARK: Refresh Vault Cache

	func testRefreshVaultCache() async throws {
		try vaultCache.cache(defaultCachedVault)
		cloudProviderMock.fetchItemMetadataAtClosure = defaultFetchItemMetadataMock()
		cloudProviderMock.downloadFileFromToClosure = downloadMock()
		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

		let expectedCachedVault = CachedVault(vaultUID: vaultUID,
		                                      masterkeyFileData: updatedMasterkeyFileData,
		                                      vaultConfigToken: updatedVaultConfigData,
		                                      lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck,
		                                      masterkeyFileLastModifiedDate: updatedMasterkeyFileLastModifiedDate,
		                                      vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate)
		let fetchedCachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		XCTAssertEqual(expectedCachedVault, fetchedCachedVault)
		XCTAssertEqual(2, cloudProviderMock.downloadFileFromToCallsCount)
		assertFetchItemMetadataCalledForVaultConfigAndMasterkey()
		assertDownloadedVaultConfigAndMasterkey()
		assertDownloadsInRemovedScratchFolders()
	}

	func testRefreshCacheUpdatedMasterkeyMissingVaultConfig() async throws {
		try vaultCache.cache(defaultCachedVault)
		let updatedMasterkeyFileLastModifiedDate = updatedMasterkeyFileLastModifiedDate
		let updatedMasterkeyFileData: Data = updatedMasterkeyFileData
		cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				return CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: updatedMasterkeyFileLastModifiedDate, size: 100)
			} else {
				throw CloudProviderError.itemNotFound
			}
		}
		cloudProviderMock.downloadFileFromToClosure = { cloudPath, downloadDestination in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				do {
					try updatedMasterkeyFileData.write(to: downloadDestination)
				} catch {
					XCTFail("Write to downloadDestination \(downloadDestination) failed with error: \(error)")
				}
			}
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: nil)
		}
		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)
		let fetchedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let expectedCachedVault = CachedVault(vaultUID: vaultUID,
		                                      masterkeyFileData: updatedMasterkeyFileData,
		                                      vaultConfigToken: nil,
		                                      lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck,
		                                      masterkeyFileLastModifiedDate: updatedMasterkeyFileLastModifiedDate,
		                                      vaultConfigLastModifiedDate: nil)
		XCTAssertEqual(expectedCachedVault, fetchedVault)
		assertFetchItemMetadataCalledForVaultConfigAndMasterkey()
		assertDownloadedOnlyMasterkey()
	}

	func testRefreshCacheMissingVaultConfigKeepsCacheForStaleVaultAccount() async throws {
		try vaultCache.cache(defaultCachedVault)
		let staleVaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: CloudPath("/OldVault"), vaultName: "OldVault")
		let masterkeyFileLastModifiedDate = defaultCachedVault.masterkeyFileLastModifiedDate
		cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				return CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: masterkeyFileLastModifiedDate, size: 100)
			} else {
				throw CloudProviderError.itemNotFound
			}
		}
		try await vaultCache.refreshVaultCache(for: staleVaultAccount, with: cloudProviderMock)
		let fetchedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		XCTAssertEqual(defaultCachedVault, fetchedVault)
		XCTAssertFalse(cloudProviderMock.downloadFileFromToCalled)
	}

	func testRefreshVaultCacheOnlyMasterkeyUpdated() async throws {
		try vaultCache.cache(defaultCachedVault)
		let updatedMasterkeyFileLastModifiedDate = updatedMasterkeyFileLastModifiedDate
		let vaultConfigLastModifiedDate = try XCTUnwrap(defaultCachedVault.vaultConfigLastModifiedDate)
		cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
			let metadata: CloudItemMetadata
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				metadata = CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: updatedMasterkeyFileLastModifiedDate, size: 100)
			} else {
				metadata = CloudItemMetadata(name: "vault.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: vaultConfigLastModifiedDate, size: 50)
			}
			return metadata
		}
		cloudProviderMock.downloadFileFromToClosure = downloadMock()
		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)
		let actualCachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let expectedCachedVault = CachedVault(vaultUID: vaultUID,
		                                      masterkeyFileData: updatedMasterkeyFileData,
		                                      vaultConfigToken: vaultConfigData,
		                                      lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck,
		                                      masterkeyFileLastModifiedDate: updatedMasterkeyFileLastModifiedDate,
		                                      vaultConfigLastModifiedDate: defaultCachedVault.vaultConfigLastModifiedDate)
		XCTAssertEqual(expectedCachedVault, actualCachedVault)
		assertFetchItemMetadataCalledForVaultConfigAndMasterkey()
		assertDownloadedOnlyMasterkey()
	}

	func testRefreshVaultCacheOnlyVaultConfigUpdated() async throws {
		let masterkeyFileLastModifiedDate = Date(timeIntervalSince1970: 0)
		let cachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigData, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: masterkeyFileLastModifiedDate, vaultConfigLastModifiedDate: defaultCachedVault.vaultConfigLastModifiedDate)
		try vaultCache.cache(cachedVault)
		let updatedVaultConfigLastModifiedDate = updatedVaultConfigLastModifiedDate
		let updatedVaultConfigData: Data = updatedVaultConfigData
		cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
			let metadata: CloudItemMetadata
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				metadata = CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: masterkeyFileLastModifiedDate, size: 100)
			} else {
				metadata = CloudItemMetadata(name: "vault.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: updatedVaultConfigLastModifiedDate, size: 50)
			}
			return metadata
		}
		cloudProviderMock.downloadFileFromToClosure = { cloudPath, downloadDestination in
			do {
				try updatedVaultConfigData.write(to: downloadDestination)
			} catch {
				XCTFail("Write to downloadDestination \(downloadDestination) failed with error: \(error)")
			}
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: nil)
		}
		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)
		let actualCachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let expectedCachedVault = CachedVault(vaultUID: vaultUID,
		                                      masterkeyFileData: masterkeyFileData,
		                                      vaultConfigToken: updatedVaultConfigData,
		                                      lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck,
		                                      masterkeyFileLastModifiedDate: masterkeyFileLastModifiedDate,
		                                      vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate)
		XCTAssertEqual(expectedCachedVault, actualCachedVault)
		assertFetchItemMetadataCalledForVaultConfigAndMasterkey()
		assertDownloadedOnlyVaultConfig()
	}

	func testRefreshUpToDateCache() async throws {
		let upToDateCachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: updatedMasterkeyFileData, vaultConfigToken: updatedVaultConfigData, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: updatedMasterkeyFileLastModifiedDate, vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate)
		try vaultCache.cache(upToDateCachedVault)
		cloudProviderMock.fetchItemMetadataAtClosure = defaultFetchItemMetadataMock()
		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)
		let fetchedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		XCTAssertEqual(upToDateCachedVault, fetchedVault)
		assertFetchItemMetadataCalledForVaultConfigAndMasterkey()
		XCTAssertFalse(cloudProviderMock.downloadFileFromToCalled)
	}

	func testRefreshCacheLastModifiedDateNotSetInCache() async throws {
		let cachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigData, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		try vaultCache.cache(cachedVault)
		cloudProviderMock.fetchItemMetadataAtClosure = defaultFetchItemMetadataMock()
		cloudProviderMock.downloadFileFromToClosure = downloadMock()
		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)
		let actualCachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let upToDateCachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: updatedMasterkeyFileData, vaultConfigToken: updatedVaultConfigData, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: updatedMasterkeyFileLastModifiedDate, vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate)
		XCTAssertEqual(upToDateCachedVault, actualCachedVault)
		assertFetchItemMetadataCalledForVaultConfigAndMasterkey()
		assertDownloadedVaultConfigAndMasterkey()
	}

	func testRefreshCacheMissingVaultConfigAndMasterkey() async throws {
		cloudProviderMock.fetchItemMetadataAtThrowableError = CloudProviderError.itemNotFound
		try vaultCache.cache(defaultCachedVault)
		await XCTAssertThrowsAsyncError(try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)) { error in
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
		}
		let actualCachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let expectedCachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: defaultCachedVault.masterkeyFileData, vaultConfigToken: nil, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: defaultCachedVault.masterkeyFileLastModifiedDate, vaultConfigLastModifiedDate: nil)
		XCTAssertEqual(expectedCachedVault, actualCachedVault)
		XCTAssertFalse(cloudProviderMock.downloadFileFromToCalled)
	}

	func testRefreshCacheMissingMasterkeyUpdatedVaultConfig() async throws {
		let updatedVaultConfigLastModifiedDate = updatedVaultConfigLastModifiedDate
		cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
			let metadata: CloudItemMetadata
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				throw CloudProviderError.itemNotFound
			} else {
				metadata = CloudItemMetadata(name: "vault.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: updatedVaultConfigLastModifiedDate, size: 50)
			}
			return metadata
		}
		cloudProviderMock.downloadFileFromToClosure = downloadMock()
		try vaultCache.cache(defaultCachedVault)
		await XCTAssertThrowsAsyncError(try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)) { error in
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
		}
		let actualCachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		let expectedCachedVault = CachedVault(vaultUID: vaultUID, masterkeyFileData: defaultCachedVault.masterkeyFileData, vaultConfigToken: updatedVaultConfigData, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: defaultCachedVault.masterkeyFileLastModifiedDate, vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate)
		XCTAssertEqual(expectedCachedVault, actualCachedVault)
		assertFetchItemMetadataCalledForVaultConfigAndMasterkey()
		assertDownloadedOnlyVaultConfig()
	}

	func testRefreshCacheMarksMissingLegacyVaultFolder() async throws {
		cloudProviderMock.fetchItemMetadataAtClosure = { _ in
			throw CloudProviderError.itemNotFound
		}
		try vaultCache.cache(createLegacyCachedVault(vaultFolderNotFound: false))
		await XCTAssertThrowsAsyncError(try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)) { error in
			XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
		}
		XCTAssertTrue(try vaultCache.getCachedVault(withVaultUID: vaultUID).vaultFolderNotFound)
	}

	func testRefreshCacheLeavesLegacyVaultFolderUnmarkedUnlessFolderIsMissing() async throws {
		for folderError in [nil, CloudProviderError.noInternetConnection] {
			let vaultPath = vaultPath
			cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
				guard cloudPath == vaultPath else {
					throw CloudProviderError.itemNotFound
				}
				if let folderError {
					throw folderError
				}
				return CloudItemMetadata(name: "Vault", cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
			}
			try vaultCache.cache(createLegacyCachedVault(vaultFolderNotFound: false))
			await XCTAssertThrowsAsyncError(try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)) { error in
				XCTAssertEqual(.itemNotFound, error as? CloudProviderError)
			}
			XCTAssertFalse(try vaultCache.getCachedVault(withVaultUID: vaultUID).vaultFolderNotFound, "Folder error: \(String(describing: folderError))")
		}
	}

	func testRefreshCacheClearsVaultFolderNotFound() async throws {
		cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
			guard cloudPath.lastPathComponent == "masterkey.cryptomator" else {
				throw CloudProviderError.itemNotFound
			}
			return CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 100)
		}
		cloudProviderMock.downloadFileFromToClosure = downloadMock()
		try vaultCache.cache(createLegacyCachedVault(vaultFolderNotFound: true))
		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)
		XCTAssertFalse(try vaultCache.getCachedVault(withVaultUID: vaultUID).vaultFolderNotFound)
	}

	// MARK: Converted Vaults

	func testRefreshLeavesKeyOfHubVaultAlone() async throws {
		let hubConfig = Data(HubTestFixtures.vaultConfigToken.utf8)
		let hubKey = Data(HubTestFixtures.encryptedVaultKey.utf8)
		let upToDateVault = createCachedVault(masterkeyFileData: hubKey, vaultConfigToken: hubConfig, vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate)
		let outdatedVault = createCachedVault(masterkeyFileData: hubKey, vaultConfigToken: hubConfig, vaultConfigLastModifiedDate: nil)
		for cachedVault in [upToDateVault, outdatedVault] {
			for leftoverMasterkeyFile in [nil, updatedMasterkeyFileData] {
				try vaultCache.cache(cachedVault)
				cloudProviderMock.fetchItemMetadataAtReceivedInvocations.removeAll()
				serveCloudFiles(vaultConfig: hubConfig, masterkeyFile: leftoverMasterkeyFile)

				try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

				XCTAssertEqual(upToDateVault, try vaultCache.getCachedVault(withVaultUID: vaultUID))
				XCTAssertEqual([CloudPath("/Vault/vault.cryptomator")], cloudProviderMock.fetchItemMetadataAtReceivedInvocations)
			}
		}
	}

	func testRefreshKeepsMasterkeyFileOfVaultConvertedToHub() async throws {
		try vaultCache.cache(defaultCachedVault)
		let hubConfig = Data(HubTestFixtures.vaultConfigToken.utf8)
		serveCloudFiles(vaultConfig: hubConfig, masterkeyFile: updatedMasterkeyFileData)

		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		XCTAssertEqual(hubConfig, cachedVault.vaultConfigToken)
		XCTAssertEqual(masterkeyFileData, cachedVault.masterkeyFileData)
		XCTAssertEqual(defaultCachedVault.masterkeyFileLastModifiedDate, cachedVault.masterkeyFileLastModifiedDate)
	}

	func testRefreshDeletesHubSubscriptionOfVaultConvertedToPassword() async throws {
		try cacheHubVaultWithSubscription()
		serveCloudFiles(vaultConfig: updatedVaultConfigData, masterkeyFile: updatedMasterkeyFileData)

		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		XCTAssertEqual(updatedVaultConfigData, cachedVault.vaultConfigToken)
		XCTAssertEqual(updatedMasterkeyFileData, cachedVault.masterkeyFileData)
		XCTAssertNil(try HubDBRepository().getHubVault(vaultID: vaultUID))
	}

	/// App versions up to 3.3.0 kept the subscription when they cached the password config.
	func testRefreshDeletesHubSubscriptionNextToUpToDatePasswordConfig() async throws {
		try vaultCache.cache(createCachedVault(masterkeyFileData: updatedMasterkeyFileData, vaultConfigToken: updatedVaultConfigData, vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate))
		try HubDBRepository().save(HubVault(vaultUID: vaultUID, subscriptionState: .active))
		serveCloudFiles(vaultConfig: updatedVaultConfigData, masterkeyFile: updatedMasterkeyFileData)

		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

		XCTAssertFalse(cloudProviderMock.downloadFileFromToReceivedInvocations.contains { $0.cloudPath.lastPathComponent == "vault.cryptomator" })
		XCTAssertNil(try HubDBRepository().getHubVault(vaultID: vaultUID))

		// An unlock goes on with the cached files if only the masterkey file is missing.
		try HubDBRepository().save(HubVault(vaultUID: vaultUID, subscriptionState: .active))
		serveCloudFiles(vaultConfig: updatedVaultConfigData, masterkeyFile: nil)
		await XCTAssertThrowsAsyncError(try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)) { error in
			XCTAssert(error.isItemNotFoundError, "\(error)")
		}
		XCTAssertNil(try HubDBRepository().getHubVault(vaultID: vaultUID))
	}

	func testRefreshStoresPasswordConfigOnlyIfHubSubscriptionIsDeleted() async throws {
		@Dependency(\.database) var database
		try await database.write { db in
			try db.execute(sql: "CREATE TRIGGER keepHubVaults BEFORE DELETE ON hubVaultAccount BEGIN SELECT RAISE(ABORT, 'kept'); END")
		}
		try cacheHubVaultWithSubscription()
		serveCloudFiles(vaultConfig: updatedVaultConfigData, masterkeyFile: updatedMasterkeyFileData)

		await XCTAssertThrowsAsyncError(try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)) { error in
			XCTAssertEqual(.SQLITE_CONSTRAINT_TRIGGER, (error as? DatabaseError)?.extendedResultCode)
		}

		XCTAssertEqual(Data(HubTestFixtures.vaultConfigToken.utf8), try vaultCache.getCachedVault(withVaultUID: vaultUID).vaultConfigToken)
	}

	/// The shared database doesn't wait for a lock of another process, so a needless write could make the unlock fail.
	func testRefreshOfUpToDateHubVaultOpensNoWriteTransaction() async throws {
		@Dependency(\.database) var database
		let writeTransactionsCount = OSAllocatedUnfairLock(initialState: 0)
		try await database.write { db in
			db.trace { event in
				if event.description.hasPrefix("BEGIN IMMEDIATE") {
					writeTransactionsCount.withLock { $0 += 1 }
				}
			}
		}
		let hubConfig = Data(HubTestFixtures.vaultConfigToken.utf8)
		try vaultCache.cache(createCachedVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: hubConfig, vaultConfigLastModifiedDate: updatedVaultConfigLastModifiedDate))
		try HubDBRepository().save(HubVault(vaultUID: vaultUID, subscriptionState: .active))
		XCTAssertEqual(2, writeTransactionsCount.withLock { $0 })
		serveCloudFiles(vaultConfig: hubConfig, masterkeyFile: nil)

		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

		XCTAssertEqual(2, writeTransactionsCount.withLock { $0 })
	}

	func testRefreshKeepsHubSubscriptionAndKeyWithoutPasswordConfig() async throws {
		let hubConfig = Data(HubTestFixtures.vaultConfigToken.utf8)
		let staleVaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: CloudPath("/OldVault"), vaultName: "OldVault")
		for (account, vaultConfig) in [(vaultAccount, hubConfig), (vaultAccount, Data("damaged".utf8)), (staleVaultAccount, updatedVaultConfigData)] as [(VaultAccount, Data)] {
			try cacheHubVaultWithSubscription()
			serveCloudFiles(vaultConfig: vaultConfig, masterkeyFile: updatedMasterkeyFileData)

			try await vaultCache.refreshVaultCache(for: account, with: cloudProviderMock)

			XCTAssertEqual(.active, try HubDBRepository().getHubVault(vaultID: vaultUID)?.subscriptionState)
			let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
			XCTAssertEqual(hubConfig, cachedVault.vaultConfigToken)
			XCTAssertEqual(Data(HubTestFixtures.encryptedVaultKey.utf8), cachedVault.masterkeyFileData)
		}
	}

	// MARK: Damaged Files

	/// The dates have to stay as well, so that the next refresh tries again.
	func testRefreshKeepsUsableFilesInsteadOfDamagedOnes() async throws {
		let damagedFile = Data("damaged".utf8)
		let hubKey = Data(HubTestFixtures.encryptedVaultKey.utf8)
		for (vaultConfig, masterkeyFile) in [(damagedFile, damagedFile), (damagedFile, hubKey), (Data(), Data())] {
			try vaultCache.cache(defaultCachedVault)
			serveCloudFiles(vaultConfig: vaultConfig, masterkeyFile: masterkeyFile)

			try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

			XCTAssertEqual(defaultCachedVault, try vaultCache.getCachedVault(withVaultUID: vaultUID))
		}
	}

	func testRefreshStoresDamagedFilesWithoutUsableOnes() async throws {
		try vaultCache.cache(createCachedVault(masterkeyFileData: Data("old key".utf8), vaultConfigToken: Data("old config".utf8), vaultConfigLastModifiedDate: nil))
		serveCloudFiles(vaultConfig: Data("new config".utf8), masterkeyFile: Data("new key".utf8))

		try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

		let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
		XCTAssertEqual(Data("new config".utf8), cachedVault.vaultConfigToken)
		XCTAssertEqual(Data("new key".utf8), cachedVault.masterkeyFileData)
	}

	// MARK: Relink During Refresh

	func testRefreshStoresNothingFromPreviousPathAfterRelinkDuringDownload() async throws {
		@Dependency(\.database) var database
		let relinkedVaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: account.accountUID, vaultPath: CloudPath("/Moved"), vaultName: "Moved")
		for relinkingFileName in ["vault.cryptomator", "masterkey.cryptomator"] {
			try vaultCache.cache(defaultCachedVault)
			try await database.write { [vaultAccount] in try vaultAccount.save($0) }
			serveCloudFiles(vaultConfig: updatedVaultConfigData, masterkeyFile: updatedMasterkeyFileData)
			let download = try XCTUnwrap(cloudProviderMock.downloadFileFromToClosure)
			cloudProviderMock.downloadFileFromToClosure = { [database] cloudPath, localURL in
				if cloudPath.lastPathComponent == relinkingFileName {
					try await database.write { try relinkedVaultAccount.save($0) }
				}
				return try await download(cloudPath, localURL)
			}

			try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)

			let cachedVault = try vaultCache.getCachedVault(withVaultUID: vaultUID)
			XCTAssertEqual(relinkingFileName == "vault.cryptomator" ? vaultConfigData : updatedVaultConfigData, cachedVault.vaultConfigToken)
			XCTAssertEqual(masterkeyFileData, cachedVault.masterkeyFileData)
			XCTAssertEqual(defaultCachedVault.masterkeyFileLastModifiedDate, cachedVault.masterkeyFileLastModifiedDate)
		}
	}

	func testRefreshForNonCachedVault() async {
		await XCTAssertThrowsAsyncError(try await vaultCache.refreshVaultCache(for: vaultAccount, with: cloudProviderMock)) { error in
			guard case VaultCacheError.vaultNotFound = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	private func createLegacyCachedVault(vaultFolderNotFound: Bool) throws -> CachedVault {
		let legacyMasterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 7, passphrase: "PW", scryptCostParam: 2)
		return CachedVault(vaultUID: vaultUID, masterkeyFileData: legacyMasterkeyFileData, vaultConfigToken: nil, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil, vaultFolderNotFound: vaultFolderNotFound)
	}

	private func createCachedVault(masterkeyFileData: Data, vaultConfigToken: Data, vaultConfigLastModifiedDate: Date?) -> CachedVault {
		return CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: defaultCachedVault.lastUpToDateCheck, masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: vaultConfigLastModifiedDate)
	}

	private func cacheHubVaultWithSubscription() throws {
		try vaultCache.cache(createCachedVault(masterkeyFileData: Data(HubTestFixtures.encryptedVaultKey.utf8), vaultConfigToken: Data(HubTestFixtures.vaultConfigToken.utf8), vaultConfigLastModifiedDate: nil))
		try HubDBRepository().save(HubVault(vaultUID: vaultUID, subscriptionState: .active))
	}

	/// Serves the files with the updated dates, whatever the path of the vault is.
	private func serveCloudFiles(vaultConfig: Data, masterkeyFile: Data?) {
		let fetchItemMetadata = defaultFetchItemMetadataMock()
		cloudProviderMock.fetchItemMetadataAtClosure = { cloudPath in
			guard masterkeyFile != nil || cloudPath.lastPathComponent != "masterkey.cryptomator" else {
				throw CloudProviderError.itemNotFound
			}
			return try await fetchItemMetadata(cloudPath)
		}
		cloudProviderMock.downloadFileFromToClosure = { cloudPath, downloadDestination in
			let data = try XCTUnwrap(cloudPath.lastPathComponent == "masterkey.cryptomator" ? masterkeyFile : vaultConfig)
			try data.write(to: downloadDestination)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: data.count)
		}
	}

	private func downloadMock() -> @Sendable (CloudPath, URL) async throws -> CloudItemMetadata {
		let updatedMasterkeyFileData: Data = updatedMasterkeyFileData
		let updatedVaultConfigData: Data = updatedVaultConfigData
		return { cloudPath, downloadDestination in
			let data: Data
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				data = updatedMasterkeyFileData
			} else {
				data = updatedVaultConfigData
			}
			try data.write(to: downloadDestination)
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: data.count)
		}
	}

	private func defaultFetchItemMetadataMock() -> @Sendable (CloudPath) async throws -> CloudItemMetadata {
		let updatedMasterkeyFileLastModifiedDate = updatedMasterkeyFileLastModifiedDate
		let updatedVaultConfigLastModifiedDate = updatedVaultConfigLastModifiedDate
		return { cloudPath in
			if cloudPath.lastPathComponent == "masterkey.cryptomator" {
				return CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: updatedMasterkeyFileLastModifiedDate, size: 100)
			} else {
				return CloudItemMetadata(name: "vault.cryptomator", cloudPath: cloudPath, itemType: .file, lastModifiedDate: updatedVaultConfigLastModifiedDate, size: 50)
			}
		}
	}

	private func assertFetchItemMetadataCalledForVaultConfigAndMasterkey() {
		XCTAssertEqual([CloudPath("/Vault/vault.cryptomator"), CloudPath("/Vault/masterkey.cryptomator")], cloudProviderMock.fetchItemMetadataAtReceivedInvocations)
	}

	private func assertDownloadedVaultConfigAndMasterkey() {
		XCTAssertEqual([CloudPath("/Vault/vault.cryptomator"), CloudPath("/Vault/masterkey.cryptomator")], cloudProviderMock.downloadFileFromToReceivedInvocations.map { $0.cloudPath })
	}

	private func assertDownloadedOnlyVaultConfig() {
		XCTAssertEqual([CloudPath("/Vault/vault.cryptomator")], cloudProviderMock.downloadFileFromToReceivedInvocations.map { $0.cloudPath })
	}

	private func assertDownloadsInRemovedScratchFolders() {
		let scratchFolders = cloudProviderMock.downloadFileFromToReceivedInvocations.map { $0.localURL.deletingLastPathComponent() }
		XCTAssertEqual(2, Set(scratchFolders).count)
		for scratchFolder in scratchFolders {
			XCTAssertEqual(AppTemporaryDirectory.url().path, scratchFolder.deletingLastPathComponent().path)
			XCTAssertFalse(FileManager.default.fileExists(atPath: scratchFolder.path))
		}
	}

	private func assertDownloadedOnlyMasterkey() {
		XCTAssertEqual([CloudPath("/Vault/masterkey.cryptomator")], cloudProviderMock.downloadFileFromToReceivedInvocations.map { $0.cloudPath })
	}

	private func prepareDatabase() throws {
		@Dependency(\.database) var database
		try database.write { db in
			try account.save(db)
			try vaultAccount.save(db)
		}
	}
}
