//
//  OpenExistingVaultPasswordViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Dependencies
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class OpenExistingVaultPasswordViewControllerTests: XCTestCase {
	private var window: UIWindow!
	private var viewModel: OpenExistingVaultPasswordViewModelStub!
	private var viewController: OpenExistingVaultPasswordViewController!
	private var coordinator: VaultInstallingCoordinatorStub!
	private var passwordSaverMock: PasswordSaverMock!

	override func setUp() async throws {
		try await super.setUp()
		viewModel = OpenExistingVaultPasswordViewModelStub()
		viewModel.passwordCellViewModel.input.value = "PW"
		coordinator = VaultInstallingCoordinatorStub()
		passwordSaverMock = PasswordSaverMock()
		viewController = withDependencies {
			$0.passwordSaver = passwordSaverMock
		} operation: {
			OpenExistingVaultPasswordViewController(viewModel: viewModel)
		}
		viewController.coordinator = coordinator
		window = try showInWindow(UINavigationController(rootViewController: viewController))
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		viewModel = nil
		viewController = nil
		coordinator = nil
		passwordSaverMock = nil
		try await super.tearDown()
	}

	func testEnteredPasswordIsSavedBeforeSuccessScreen() async throws {
		passwordSaverMock.saveClosure = { [unowned self] in
			XCTAssert(coordinator.addedVaultUIDs.isEmpty)
		}

		viewController.confirm()

		try await waitUntil { coordinator.addedVaultUIDs == [viewModel.vaultUID] }
		XCTAssertEqual(["PW"], passwordSaverMock.saveReceivedInvocations.map(\.password))
		XCTAssertEqual([viewModel.passwordManagerEntry], passwordSaverMock.saveReceivedInvocations.map(\.entry))
	}

	func testPasswordEntryHasIDOfVaultConfig() throws {
		let account = CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox)
		let vaultPath = CloudPath("/Vault")
		let masterkeyFileData = try MasterkeyFile.lock(masterkey: Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64)), vaultVersion: 999, passphrase: "PW", pepper: [UInt8](), scryptCostParam: 2)
		let downloadedMasterkeyFile = try DownloadedMasterkeyFile(masterkeyFile: MasterkeyFile.withContentFromData(data: masterkeyFileData), metadata: CloudItemMetadata(name: "masterkey.cryptomator", cloudPath: CloudPath("/Vault/masterkey.cryptomator"), itemType: .file, lastModifiedDate: nil, size: nil), masterkeyFileData: masterkeyFileData)
		let viewModel = OpenExistingLegacyVaultPasswordViewModel(provider: CryptomatorCommonCore.CloudProviderMock(), account: account, vault: VaultDetailItem(name: "Vault", vaultPath: vaultPath, isLegacyVault: false), vaultUID: "Vault1", downloadedMasterkeyFile: downloadedMasterkeyFile)

		try withCachedVault(VaultAccount(vaultUID: "Vault1", delegateAccountUID: "1", vaultPath: vaultPath, vaultName: "Vault")) { vaultConfig in
			XCTAssertEqual(.password(vaultName: "Vault", vaultID: vaultConfig.id), viewModel.passwordManagerEntry)
		}
	}

	func testFailedSaveStillShowsSuccessScreen() async throws {
		passwordSaverMock.saveThrowableError = CocoaError(.featureUnsupported)

		viewController.confirm()

		try await waitUntil { !coordinator.addedVaultUIDs.isEmpty }
	}

	func testScreenTakesNoInputUntilSaveReturns() async throws {
		let pendingSave = OneShotSignal<Void>()
		passwordSaverMock.saveClosure = { try await pendingSave.value }

		viewController.confirm()

		try await waitUntil { !passwordSaverMock.saveReceivedInvocations.isEmpty }
		let navigationController = try XCTUnwrap(viewController.navigationController)
		XCTAssertFalse(navigationController.view.isUserInteractionEnabled)
		XCTAssert(coordinator.addedVaultUIDs.isEmpty)

		pendingSave.fulfill(())
		try await waitUntil { !coordinator.addedVaultUIDs.isEmpty }
		XCTAssert(navigationController.view.isUserInteractionEnabled)
	}

	func testWrongPasswordSavesNothing() async throws {
		viewModel.addVaultError = MasterkeyFileError.invalidPassphrase

		viewController.confirm()

		try await waitUntil { viewModel.showsIncorrectPasswordError }
		XCTAssert(passwordSaverMock.saveReceivedInvocations.isEmpty)
		XCTAssert(coordinator.addedVaultUIDs.isEmpty)
	}
}

private class OpenExistingVaultPasswordViewModelStub: SinglePasswordViewModel, OpenExistingVaultPasswordViewModelProtocol {
	let vaultName = "Vault"
	let vaultUID = UUID().uuidString
	let passwordManagerEntry = PasswordManagerEntry.password(vaultName: "Vault", vaultID: "3F2A")
	var addVaultError: Error?

	func addVault() async throws {
		if let addVaultError {
			throw addVaultError
		}
	}
}

@MainActor
private class VaultInstallingCoordinatorStub: Coordinator, VaultInstalling {
	var navigationController = UINavigationController()
	var childCoordinators = [Coordinator]()
	private(set) var addedVaultUIDs = [String]()

	func start() {}

	func showSuccessfullyAddedVault(withName name: String, vaultUID: String) {
		addedVaultUIDs.append(vaultUID)
	}
}
