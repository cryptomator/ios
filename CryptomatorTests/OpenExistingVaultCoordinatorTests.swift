//
//  OpenExistingVaultCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class OpenExistingVaultCoordinatorTests: XCTestCase {
	private var window: UIWindow!
	private var navigationController: UINavigationController!
	private var vaultManagerStub: VaultDBManagerStub!
	private var coordinator: OpenExistingVaultCoordinator!
	private var folderChooser: UIViewController!
	private var vaultCoordinator: (FolderChoosing & Coordinator)!

	override func setUp() async throws {
		try await super.setUp()
		vaultManagerStub = VaultDBManagerStub(providerManager: CloudProviderDBManager(accountManager: CloudProviderAccountDBManager()), vaultAccountManager: VaultAccountDBManager(), vaultCache: VaultDBCache(), passwordManager: VaultPasswordKeychainManager(), masterkeyCacheManager: MasterkeyCacheManagerMock(), masterkeyCacheHelper: MasterkeyCacheHelperMock())
		navigationController = UINavigationController(rootViewController: UIViewController())
		window = try showInWindow(navigationController)
		let provider = CryptomatorCommonCore.CloudProviderMock()
		provider.fetchItemListForFolderAtWithPageTokenReturnValue = CloudItemList(items: [], nextPageToken: nil)
		coordinator = OpenExistingVaultCoordinator(navigationController: navigationController, vaultManager: vaultManagerStub)
		coordinator.proceedWithValidatedAccount(provider: provider, account: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox))
		try await waitUntil { navigationController.transitionCoordinator == nil }
		folderChooser = navigationController.topViewController
		vaultCoordinator = try XCTUnwrap(coordinator.childCoordinators.last as? FolderChoosing & Coordinator)
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		navigationController = nil
		vaultManagerStub = nil
		coordinator = nil
		folderChooser = nil
		vaultCoordinator = nil
		try await super.tearDown()
	}

	func testDownloadedMasterkeyFileLeadsToPassword() async throws {
		vaultManagerStub.pendingMasterkeyFile.fulfill(())

		chooseVault()

		try await waitUntil { navigationController.topViewController is OpenExistingVaultPasswordViewController && navigationController.presentedViewController == nil }
	}

	func testFailedMasterkeyDownloadIsShownAfterProgress() async throws {
		chooseVault()
		try await waitUntil { vaultManagerStub.isDownloadingMasterkeyFile }
		let progress = try XCTUnwrap(navigationController.presentedViewController)
		XCTAssertFalse(progress.isBeingDismissed)

		vaultManagerStub.pendingMasterkeyFile.reject(CocoaError(.fileReadCorruptFile))

		try await waitForError(CocoaError(.fileReadCorruptFile))
		XCTAssertIdentical(folderChooser, navigationController.topViewController)
	}

	func testFailedVaultConfigDownloadIsShown() async throws {
		vaultManagerStub.vaultConfigError = VaultConfigFileError.unreadable

		chooseVault()

		try await waitForError(VaultConfigFileError.unreadable)
		XCTAssertIdentical(folderChooser, navigationController.topViewController)
		XCTAssertFalse(vaultManagerStub.isDownloadingMasterkeyFile)
	}

	func testHubVaultLeadsToHub() async throws {
		vaultManagerStub.keyId = "hub+https://example.com/api/vaults/1"

		chooseVault()

		try await waitUntil { vaultCoordinator.childCoordinators.last is AddHubVaultCoordinator }
		// The Hub coordinator may already show an alert, but the progress has to be gone.
		XCTAssert(navigationController.presentedViewController == nil || navigationController.presentedViewController is UIAlertController)
		XCTAssertFalse(vaultManagerStub.isDownloadingMasterkeyFile)
	}

	func testUnknownVaultTypeIsShown() async throws {
		vaultManagerStub.keyId = "unknown:1"

		chooseVault()

		try await waitForError(VaultProviderFactoryError.unsupportedVaultConfig)
		XCTAssertNotIdentical(folderChooser, navigationController.topViewController)
		XCTAssertFalse(vaultManagerStub.isDownloadingMasterkeyFile)
	}

	private func chooseVault() {
		vaultCoordinator.chooseItem(VaultDetailItem(name: "Vault", vaultPath: CloudPath("/Vault"), isLegacyVault: false))
	}

	private func waitForError(_ error: Error) async throws {
		try await waitUntil { (navigationController.presentedViewController as? UIAlertController)?.message == error.localizedDescription }
	}
}

/// @unchecked Sendable: test double, never touched concurrently
private final class VaultDBManagerStub: VaultDBManager, @unchecked Sendable {
	private let rawKey = [UInt8](repeating: 0x55, count: 64)
	let pendingMasterkeyFile = OneShotSignal<Void>()
	var keyId = "masterkeyfile:masterkey.cryptomator"
	var vaultConfigError: Error?
	private(set) var isDownloadingMasterkeyFile = false

	override func getUnverifiedVaultConfig(delegateAccountUID _: String, vaultItem: VaultItem) async throws -> DownloadedVaultConfig {
		if let vaultConfigError = vaultConfigError {
			throw vaultConfigError
		}
		let token = try VaultConfig.createNew(format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220).toToken(keyId: keyId, rawKey: rawKey)
		return try DownloadedVaultConfig(vaultConfig: UnverifiedVaultConfig(token: token), token: token, metadata: createMetadata(name: "vault.cryptomator", vaultItem: vaultItem))
	}

	override func downloadMasterkeyFile(delegateAccountUID _: String, vaultItem: VaultItem) async throws -> DownloadedMasterkeyFile {
		isDownloadingMasterkeyFile = true
		try await pendingMasterkeyFile.value
		let masterkeyFileData = try MasterkeyFile.lock(masterkey: Masterkey.createFromRaw(rawKey: rawKey), vaultVersion: 999, passphrase: "PW", pepper: [UInt8](), scryptCostParam: 2)
		return try DownloadedMasterkeyFile(masterkeyFile: MasterkeyFile.withContentFromData(data: masterkeyFileData), metadata: createMetadata(name: "masterkey.cryptomator", vaultItem: vaultItem), masterkeyFileData: masterkeyFileData)
	}

	private func createMetadata(name: String, vaultItem: VaultItem) -> CloudItemMetadata {
		return CloudItemMetadata(name: name, cloudPath: vaultItem.vaultPath.appendingPathComponent(name), itemType: .file, lastModifiedDate: nil, size: nil)
	}
}
