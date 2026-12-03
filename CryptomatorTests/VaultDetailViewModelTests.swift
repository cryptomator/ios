//
//  VaultDetailViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Dependencies
import GRDB
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultDetailViewModelTests: XCTestCase {
	/// Copy of `HubTestFixtures.encryptedVaultKey` from CryptomatorCommonCoreTests, which this target can't import.
	private let hubVaultKey = Data("eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6ImNZdlVFZm9LYkJjenZySE5zQjUxOGpycUxPMGJDOW5lZjR4NzFFMUQ5dk95MXRqd1piZzV3cFI0OE5nU1RQdHgiLCJ5IjoiaWRJekhCWERzSzR2NTZEeU9yczJOcDZsSG1zb29fMXV0VTlzX3JNdVVkbkxuVXIzUXdLZkhYMWdaVXREM1RKayJ9LCJhcHUiOiIiLCJhcHYiOiIifQ..0VZqu5ei9U3blGtq.eDvhU6drw7mIwvXu6Q.f05QnhI7JWG3IYHvexwdFQ".utf8)
	private var database: DatabaseWriter!
	private var vaultManagerMock: VaultManagerMock!
	private var vaultInfo: VaultInfo!
	private var masterkey: Masterkey!

	override func setUp() async throws {
		try await super.setUp()
		let inMemoryDB = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(inMemoryDB)
		database = inMemoryDB
		vaultManagerMock = VaultManagerMock()
		masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
		let cloudProviderAccount = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .dropbox)
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		try withTestDatabase {
			try CloudProviderAccountDBManager().saveNewAccount(cloudProviderAccount)
			try VaultAccountDBManager().saveNewAccount(vaultAccount)
		}
		vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: vaultAccount.vaultUID))
	}

	func testRelinkSectionOffersLocateWithFooterPerNeed() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: nil)
		for (relinkNeed, footerKey) in [(VaultRelinkNeed.folderNotFound, "vaultDetail.relinkVault.folderNotFound.footer"), (.folderAccessLost, "vaultDetail.relinkVault.folderAccessLost.footer")] {
			vaultInfo.relinkNeed.value = relinkNeed
			try withTestDatabase {
				let viewModel = createViewModel()
				XCTAssertEqual(["relinkVault"], actions(viewModel, in: 0))
				XCTAssertEqual(LocalizedString.getValue(footerKey), try footerTitle(viewModel, in: 0))
			}
		}
	}

	func testMovedHubVaultShowsHubGuidanceWithoutLocateRenameMoveOrShare() throws {
		try cacheVault(masterkeyFileData: hubVaultKey, vaultConfigToken: nil)
		vaultInfo.relinkNeed.value = .hubVaultFolderNotFound
		try withTestDatabase {
			let viewModel = createViewModel()
			XCTAssertEqual(0, viewModel.numberOfRows(in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.relinkVault.hubVaultFolderNotFound.footer"), try footerTitle(viewModel, in: 0))
			let offeredActions = allActions(viewModel)
			XCTAssertFalse(offeredActions.contains("showRenameVault"))
			XCTAssertFalse(offeredActions.contains("showMoveVault"))
			XCTAssertFalse(offeredActions.contains("shareVault"))
		}
	}

	func testMovedMasterkeyVaultOffersRenameMoveAndShareWithoutChangePassword() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: nil)
		vaultInfo.relinkNeed.value = .folderNotFound
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
			XCTAssert(offeredActions.contains("shareVault"))
			XCTAssertFalse(offeredActions.contains("showChangeVaultPassword"))
		}
	}

	func testLegacyVaultIsNotTreatedAsHubVault() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 7), vaultConfigToken: nil)
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssertFalse(offeredActions.contains("relinkVault"))
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
			XCTAssertFalse(offeredActions.contains("showChangeVaultPassword"))
		}
	}

	func testHealthyVaultOffersChangePassword() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: createVaultConfigToken())
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssertFalse(offeredActions.contains("relinkVault"))
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
			XCTAssert(offeredActions.contains("shareVault"))
			XCTAssert(offeredActions.contains("showChangeVaultPassword"))
		}
	}

	func testMalformedConfigWithHubKeyIsNotTreatedAsHubVault() throws {
		try cacheVault(masterkeyFileData: hubVaultKey, vaultConfigToken: Data("truncated".utf8))
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
		}
	}

	func testRelinkDidFinishRefreshesOnlyItsOwnVault() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: nil)
		vaultInfo.relinkNeed.value = .folderNotFound
		try withTestDatabase {
			let viewModel = createViewModel()
			var sectionsDidChangeCount = 0
			let subscriber = viewModel.sectionsDidChange.sink { sectionsDidChangeCount += 1 }
			try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: createVaultConfigToken())
			vaultManagerMock.relinkNeedForVaultUIDReturnValue = nil

			NotificationCenter.default.post(name: .vaultRelinkDidFinish, object: UUID().uuidString)
			XCTAssertEqual(0, sectionsDidChangeCount)
			XCTAssert(allActions(viewModel).contains("relinkVault"))

			NotificationCenter.default.post(name: .vaultRelinkDidFinish, object: vaultInfo.vaultUID)
			XCTAssertEqual(1, sectionsDidChangeCount)
			let offeredActions = allActions(viewModel)
			XCTAssertFalse(offeredActions.contains("relinkVault"))
			XCTAssert(offeredActions.contains("showChangeVaultPassword"))
			subscriber.cancel()
		}
	}

	// MARK: - Helpers

	private func cacheVault(masterkeyFileData: Data, vaultConfigToken: Data?) throws {
		let cachedVault = CachedVault(vaultUID: vaultInfo.vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		try withTestDatabase {
			try VaultDBCache().cache(cachedVault)
		}
	}

	private func exportMasterkey(vaultVersion: Int) throws -> Data {
		return try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: vaultVersion, passphrase: "PW", pepper: [UInt8](), scryptCostParam: 2)
	}

	private func createVaultConfigToken() throws -> Data {
		let vaultConfig = VaultConfig.createNew(format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		return try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)
	}

	private func withTestDatabase(_ operation: () throws -> Void) throws {
		try withDependencies {
			$0.database = database
		} operation: {
			try operation()
		}
	}

	private func createViewModel() -> VaultDetailViewModel {
		let passwordManagerMock = VaultPasswordManagerMock()
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = false
		let vaultKeepUnlockedSettingsMock = VaultKeepUnlockedSettingsMock()
		vaultKeepUnlockedSettingsMock.getKeepUnlockedDurationForVaultUIDReturnValue = .auto
		return VaultDetailViewModel(vaultInfo: vaultInfo, vaultManager: vaultManagerMock, passwordManager: passwordManagerMock, dbManager: DatabaseManager(), vaultKeepUnlockedSettings: vaultKeepUnlockedSettingsMock)
	}

	/// The case names of the button actions in a section, without associated values.
	private func actions(_ viewModel: VaultDetailViewModel, in section: Int) -> [String] {
		return (0 ..< viewModel.numberOfRows(in: section)).compactMap {
			(viewModel.cellViewModel(for: IndexPath(row: $0, section: section)) as? ButtonCellViewModel<VaultDetailButtonAction>).map { String(describing: $0.action).components(separatedBy: "(")[0] }
		}
	}

	private func allActions(_ viewModel: VaultDetailViewModel) -> [String] {
		return (0 ..< viewModel.numberOfSections).flatMap { actions(viewModel, in: $0) }
	}

	private func footerTitle(_ viewModel: VaultDetailViewModel, in section: Int) throws -> String? {
		return try XCTUnwrap(viewModel.footerViewModel(for: section) as? BaseHeaderFooterViewModel).title.value
	}
}
