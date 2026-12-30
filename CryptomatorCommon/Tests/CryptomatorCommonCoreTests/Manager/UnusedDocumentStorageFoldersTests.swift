//
//  UnusedDocumentStorageFoldersTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import Foundation
import GRDB
import XCTest
@testable import CryptomatorCommonCore

class UnusedDocumentStorageFoldersTests: XCTestCase {
	private var documentStorageURL: URL!
	private var manager: VaultDBManager!
	private var vaultAccountManager: VaultAccountDBManager!
	@Dependency(\.database) private var database

	override func setUpWithError() throws {
		documentStorageURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: documentStorageURL, withIntermediateDirectories: true)
		vaultAccountManager = VaultAccountDBManager()
		manager = VaultDBManager(providerManager: CloudProviderManagerMock(provider: CloudProviderMock(), accountManager: CloudProviderAccountDBManager()),
		                         vaultAccountManager: vaultAccountManager,
		                         vaultCache: VaultCacheMock(),
		                         passwordManager: VaultPasswordManagerMock(),
		                         masterkeyCacheManager: MasterkeyCacheManagerMock(),
		                         masterkeyCacheHelper: MasterkeyCacheHelperMock())
	}

	override func tearDownWithError() throws {
		try documentStorageURL.removeWithImmutableFiles()
	}

	func testRemovesOnlyFoldersWithoutVaultAndDomain() async throws {
		let unusedFolder = try createFolder()
		let vaultFolder = try createFolder()
		try saveVault(withUID: vaultFolder.lastPathComponent)
		let domainFolder = try createFolder()

		try await removeUnusedFolders(domainIdentifiers: [domainFolder.lastPathComponent])

		XCTAssertFalse(FileManager.default.fileExists(atPath: unusedFolder.path))
		XCTAssert(FileManager.default.fileExists(atPath: vaultFolder.path))
		XCTAssert(FileManager.default.fileExists(atPath: domainFolder.path))
	}

	/// A cached file is immutable without the full version.
	func testRemovesFolderWithImmutableFile() async throws {
		let unusedFolder = try createFolder()
		try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: unusedFolder.appendingPathComponent("file").path)

		try await removeUnusedFolders()

		XCTAssertFalse(FileManager.default.fileExists(atPath: unusedFolder.path))
	}

	func testKeepsItemsThatAreNoVaultFolders() async throws {
		let otherFolder = try createFolder(named: "Other")
		let file = documentStorageURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
		try Data("content".utf8).write(to: file)

		try await removeUnusedFolders()

		XCTAssert(FileManager.default.fileExists(atPath: otherFolder.path))
		XCTAssert(FileManager.default.fileExists(atPath: file.path))
	}

	func testKeepsFolderOfVaultThatIsAddedMeanwhile() async throws {
		let unusedFolder = try createFolder()
		let addedFolder = documentStorageURL.appendingPathComponent(UUID().uuidString, isDirectory: true)

		try await manager.removeAllUnusedDocumentStorageFolders(in: documentStorageURL) {
			try FileManager.default.createDirectory(at: addedFolder, withIntermediateDirectories: false)
			return []
		}

		XCTAssertFalse(FileManager.default.fileExists(atPath: unusedFolder.path))
		XCTAssert(FileManager.default.fileExists(atPath: addedFolder.path))
	}

	func testKeepsEveryFolderWithoutTheDomains() async throws {
		let unusedFolder = try createFolder()

		await XCTAssertThrowsAsyncError(try await manager.removeAllUnusedDocumentStorageFolders(in: documentStorageURL) {
			throw NSFileProviderError(.providerNotFound)
		})

		XCTAssert(FileManager.default.fileExists(atPath: unusedFolder.path))
	}

	func testKeepsEveryFolderWithUnreadableDatabase() async throws {
		let unusedFolder = try createFolder()
		try await database.write { db in
			try db.execute(sql: "ALTER TABLE vaultAccounts RENAME TO unreadable")
		}

		await XCTAssertThrowsAsyncError(try await removeUnusedFolders())

		XCTAssert(FileManager.default.fileExists(atPath: unusedFolder.path))
	}

	func testIgnoresMissingDocumentStorage() async throws {
		try await manager.removeAllUnusedDocumentStorageFolders(in: documentStorageURL.appendingPathComponent("Missing")) {
			XCTFail("Reads the domains without a folder to check")
			return []
		}
	}

	private func removeUnusedFolders(domainIdentifiers: [String] = []) async throws {
		try await manager.removeAllUnusedDocumentStorageFolders(in: documentStorageURL) {
			domainIdentifiers.map { NSFileProviderDomain(vaultUID: $0, displayName: "Vault") }
		}
	}

	private func createFolder(named name: String = UUID().uuidString) throws -> URL {
		let url = documentStorageURL.appendingPathComponent(name, isDirectory: true)
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
		try Data("content".utf8).write(to: url.appendingPathComponent("file"))
		return url
	}

	private func saveVault(withUID vaultUID: String) throws {
		let accountUID = UUID().uuidString
		try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .dropbox))
		try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: vaultUID, delegateAccountUID: accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault"))
	}
}
