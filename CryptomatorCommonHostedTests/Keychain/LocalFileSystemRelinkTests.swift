//
//  LocalFileSystemRelinkTests.swift
//  CryptomatorCommonHostedTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import os
import XCTest
@testable import CryptomatorCommonCore

class LocalFileSystemRelinkTests: XCTestCase {
	private var tmpDirURL: URL!
	private var providerAccountManager: CloudProviderAccountDBManager!
	private var vaultAccountManager: VaultAccountDBManager!
	private var vaultCacheMock: VaultCacheMock!
	private var manager: VaultDBManager!
	private var accountUIDs = [String]()

	override func setUpWithError() throws {
		tmpDirURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: tmpDirURL, withIntermediateDirectories: true)
		providerAccountManager = CloudProviderAccountDBManager()
		vaultAccountManager = VaultAccountDBManager()
		vaultCacheMock = VaultCacheMock()
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: "", masterkeyFileData: Data(), vaultConfigToken: Data("cached".utf8), lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		manager = createManager(vaultAccountManager: vaultAccountManager)
	}

	override func tearDownWithError() throws {
		for accountUID in accountUIDs {
			try LocalFileSystemBookmarkManager.removeBookmarkedRootURL(for: accountUID)
		}
		CloudProviderDBManager.cachedProvider.withLock { $0.removeAll() }
		try FileManager.default.removeItem(at: tmpDirURL)
	}

	func testCreateProviderThrowsBookmarkNotFoundWithoutBookmark() throws {
		let accountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .localFileSystem(type: .custom)))
		let providerManager = CloudProviderDBManager(accountManager: providerAccountManager)

		XCTAssertThrowsError(try providerManager.createProvider(for: accountUID)) { error in
			XCTAssertEqual(.bookmarkNotFound, error as? LocalFileSystemBookmarkError)
		}
	}

	func testRelinkLocalVaultRebasesVaultCreatedInApp() async throws {
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: "Storage", vaultPath: CloudPath("/Vault"), type: .iCloudDrive)
		let vaultURL = try createFolder("Storage/Vault")

		try await manager.relinkLocalVault(account: vaultAccount, rootURL: vaultURL, validated: VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil))
		let updatedVaultAccount = try vaultAccountManager.getAccount(with: vaultAccount.vaultUID)
		XCTAssertEqual(CloudPath("/"), updatedVaultAccount.vaultPath)
		XCTAssertEqual("Vault", updatedVaultAccount.vaultName)
		XCTAssertEqual(.localFileSystem(type: .custom), try providerAccountManager.getAccount(for: vaultAccount.delegateAccountUID).cloudProviderType)
		XCTAssertEqual(vaultURL.resolvingSymlinksInPath().path, try LocalFileSystemBookmarkManager.resolveBookmarkedRootURL(for: vaultAccount.delegateAccountUID).resolvingSymlinksInPath().path)
	}

	func testRelinkLocalVaultEvictsCachedProvider() async throws {
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: "Storage", vaultPath: CloudPath("/Vault"))
		let vaultURL = try createFolder("Storage/Vault")
		seedCachedProviders(for: [vaultAccount.delegateAccountUID])

		try await manager.relinkLocalVault(account: vaultAccount, rootURL: vaultURL, validated: VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil))
		XCTAssertFalse(cachedProviderAccountUIDs().contains(vaultAccount.delegateAccountUID))
	}

	func testFailedAccountUpdateRestoresPreviousBookmark() async throws {
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: "Storage", vaultPath: CloudPath("/Vault"))
		let vaultURL = try createFolder("Storage/Vault")
		let previousBookmarkData = try LocalFileSystemBookmarkManager.getBookmarkData(for: vaultAccount.delegateAccountUID)
		let failingAccountManager = UpdateFailingVaultAccountManager(wrapped: vaultAccountManager)
		let failingManager = createManager(vaultAccountManager: failingAccountManager)

		do {
			try await failingManager.relinkLocalVault(account: vaultAccount, rootURL: vaultURL, validated: VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil))
			XCTFail("Relink did not fail")
		} catch {
			XCTAssert(error is InjectedError, "Throws the wrong error: \(error)")
		}
		XCTAssertEqual(1, failingAccountManager.updateCallsCount)
		XCTAssertEqual(previousBookmarkData, try LocalFileSystemBookmarkManager.getBookmarkData(for: vaultAccount.delegateAccountUID))
		XCTAssertEqual(vaultAccount, try vaultAccountManager.getAccount(with: vaultAccount.vaultUID))
	}

	func testFailedCacheWriteDeletesNewBookmarkAndRestoresAccount() async throws {
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/Vault"))
		let vaultURL = try createFolder("Vault")
		vaultCacheMock.cacheClosure = { _ in
			throw InjectedError()
		}

		do {
			try await manager.relinkLocalVault(account: vaultAccount, rootURL: vaultURL, validated: VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil))
			XCTFail("Relink did not fail")
		} catch {
			XCTAssert(error is InjectedError, "Throws the wrong error: \(error)")
		}
		XCTAssertEqual(1, vaultCacheMock.cacheCallsCount)
		XCTAssertNil(try LocalFileSystemBookmarkManager.getBookmarkData(for: vaultAccount.delegateAccountUID))
		XCTAssertEqual(vaultAccount, try vaultAccountManager.getAccount(with: vaultAccount.vaultUID))
	}

	func testRelinkNeedForLocalVaultWithoutBookmark() throws {
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/"))
		XCTAssertEqual(.folderAccessLost, manager.relinkNeed(forVaultUID: vaultAccount.vaultUID))
	}

	func testUnlockThrowsBookmarkNotFoundForLocalVaultWithoutBookmark() throws {
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/"))
		let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))

		XCTAssertThrowsError(try manager.manualUnlockVault(withUID: vaultAccount.vaultUID, kek: [UInt8](repeating: 0x77, count: 32))) { error in
			XCTAssertEqual(.bookmarkNotFound, error as? LocalFileSystemBookmarkError)
		}
		XCTAssertThrowsError(try manager.manualUnlockVault(withUID: vaultAccount.vaultUID, rawKey: masterkey.rawKey)) { error in
			XCTAssertEqual(.bookmarkNotFound, error as? LocalFileSystemBookmarkError)
		}
		XCTAssertThrowsError(try manager.createVaultProvider(withUID: vaultAccount.vaultUID, masterkey: masterkey)) { error in
			XCTAssertEqual(.bookmarkNotFound, error as? LocalFileSystemBookmarkError)
		}
	}

	func testProviderShouldUpdateEvictsOnlyTheVaultsAccountProviders() throws {
		let localVaultAccount = try saveLocalVault(bookmarkedFolderName: "Storage", vaultPath: CloudPath("/"))
		let dropboxVaultAccount = try saveDropboxVault()
		seedCachedProviders(for: [localVaultAccount.delegateAccountUID, dropboxVaultAccount.delegateAccountUID])

		manager.providerShouldUpdate(forVaultUID: dropboxVaultAccount.vaultUID)
		XCTAssert(cachedProviderAccountUIDs().contains(localVaultAccount.delegateAccountUID))
		XCTAssertFalse(cachedProviderAccountUIDs().contains(dropboxVaultAccount.delegateAccountUID))

		seedCachedProviders(for: [dropboxVaultAccount.delegateAccountUID])
		manager.providerShouldUpdate(forVaultUID: localVaultAccount.vaultUID)
		XCTAssertFalse(cachedProviderAccountUIDs().contains(localVaultAccount.delegateAccountUID))
		XCTAssert(cachedProviderAccountUIDs().contains(dropboxVaultAccount.delegateAccountUID))
	}

	func testCheckRelinkTargetRefusesFolderOfOtherLocalVault() async throws {
		let otherVaultAccount = try saveLocalVault(bookmarkedFolderName: "Other", vaultPath: CloudPath("/"))
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/"))
		let otherVaultURL = try LocalFileSystemBookmarkManager.resolveBookmarkedRootURL(for: otherVaultAccount.delegateAccountUID)

		do {
			_ = try await manager.checkRelinkTarget(forVaultUID: vaultAccount.vaultUID, provider: LocalFileSystemProvider(rootURL: otherVaultURL), vaultPath: CloudPath("/"), localRootURL: otherVaultURL)
			XCTFail("Check did not fail")
		} catch {
			XCTAssertEqual(.vaultAccountAlreadyExists, error as? VaultAccountManagerError)
		}
	}

	func testCheckRelinkTargetRefusesVaultFolderInsideOtherLocalAccount() async throws {
		_ = try saveLocalVault(bookmarkedFolderName: "Storage", vaultPath: CloudPath("/Vault"))
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/"))
		let pickedURL = try createFolder("Storage/Vault")

		do {
			_ = try await manager.checkRelinkTarget(forVaultUID: vaultAccount.vaultUID, provider: LocalFileSystemProvider(rootURL: pickedURL), vaultPath: CloudPath("/"), localRootURL: pickedURL)
			XCTFail("Check did not fail")
		} catch {
			XCTAssertEqual(.vaultAccountAlreadyExists, error as? VaultAccountManagerError)
		}
	}

	func testCheckRelinkTargetSkipsOtherLocalVaultWithoutBookmark() async throws {
		_ = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/"))
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/"))
		let pickedURL = try createFolder("Picked")

		_ = try await manager.checkRelinkTarget(forVaultUID: vaultAccount.vaultUID, provider: LocalFileSystemProvider(rootURL: pickedURL), vaultPath: CloudPath("/"), localRootURL: pickedURL)
	}

	func testDetectionAndDuplicateCheckKeepStaleBookmark() async throws {
		let staleVaultAccount = try saveLocalVault(bookmarkedFolderName: "Before", vaultPath: CloudPath("/"))
		try FileManager.default.moveItem(at: tmpDirURL.appendingPathComponent("Before"), to: tmpDirURL.appendingPathComponent("After"))
		let staleBookmarkData = try XCTUnwrap(LocalFileSystemBookmarkManager.getBookmarkData(for: staleVaultAccount.delegateAccountUID))
		var isStale = false
		_ = try URL(resolvingBookmarkData: staleBookmarkData, bookmarkDataIsStale: &isStale)
		XCTAssert(isStale)
		let vaultAccount = try saveLocalVault(bookmarkedFolderName: nil, vaultPath: CloudPath("/"))
		let pickedURL = try createFolder("Picked")

		XCTAssertNil(manager.relinkNeed(forVaultUID: staleVaultAccount.vaultUID))
		_ = try await manager.checkRelinkTarget(forVaultUID: vaultAccount.vaultUID, provider: LocalFileSystemProvider(rootURL: pickedURL), vaultPath: CloudPath("/"), localRootURL: pickedURL)
		XCTAssertEqual(staleBookmarkData, try LocalFileSystemBookmarkManager.getBookmarkData(for: staleVaultAccount.delegateAccountUID))
	}

	// MARK: - Helper

	/**
	 `bookmarkedFolderName` is created in the temporary directory, and `nil` saves no bookmark.
	 */
	private func saveLocalVault(bookmarkedFolderName: String?, vaultPath: CloudPath, type: LocalFileSystemType = .custom) throws -> VaultAccount {
		let accountUID = UUID().uuidString
		accountUIDs.append(accountUID)
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .localFileSystem(type: type)))
		if let bookmarkedFolderName {
			try LocalFileSystemBookmarkManager.saveBookmarkForRootURL(createFolder(bookmarkedFolderName), for: accountUID)
		}
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: accountUID, vaultPath: vaultPath, vaultName: vaultPath.lastPathComponent)
		try vaultAccountManager.saveNewAccount(vaultAccount)
		return vaultAccount
	}

	private func saveDropboxVault() throws -> VaultAccount {
		let accountUID = UUID().uuidString
		try providerAccountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .dropbox))
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		try vaultAccountManager.saveNewAccount(vaultAccount)
		return vaultAccount
	}

	private func seedCachedProviders(for accountUIDs: [String]) {
		let entries = accountUIDs.map { CachedProvider(accountUID: $0, provider: CloudProviderMock(), backgroundSessionIdentifier: nil) }
		CloudProviderDBManager.cachedProvider.withLock { $0.append(contentsOf: entries) }
	}

	private func cachedProviderAccountUIDs() -> [String] {
		return CloudProviderDBManager.cachedProvider.withLock { $0.map { $0.accountUID } }
	}

	private func createFolder(_ relativePath: String) throws -> URL {
		let url = tmpDirURL.appendingPathComponent(relativePath, isDirectory: true)
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		return url
	}

	private func createManager(vaultAccountManager: VaultAccountManager) -> VaultDBManager {
		return DomainlessVaultDBManager(providerManager: CloudProviderDBManager(accountManager: providerAccountManager),
		                                vaultAccountManager: vaultAccountManager,
		                                vaultCache: vaultCacheMock,
		                                passwordManager: VaultPasswordManagerMock(),
		                                masterkeyCacheManager: MasterkeyCacheManagerMock(),
		                                masterkeyCacheHelper: MasterkeyCacheHelperMock())
	}
}

/// @unchecked Sendable: test double, never touched concurrently
private final class DomainlessVaultDBManager: VaultDBManager, @unchecked Sendable {
	override func addFileProviderDomain(forVaultUID vaultUID: String, displayName: String) async throws {}
}

private struct InjectedError: Error {}

private final class UpdateFailingVaultAccountManager: VaultAccountManager {
	private(set) var updateCallsCount = 0
	private let wrapped: VaultAccountManager

	init(wrapped: VaultAccountManager) {
		self.wrapped = wrapped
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
		throw InjectedError()
	}
}
