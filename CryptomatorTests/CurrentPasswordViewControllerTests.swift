//
//  CurrentPasswordViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore
@testable import CryptomatorCryptoLib

@MainActor
class CurrentPasswordViewControllerTests: XCTestCase {
	private var window: UIWindow!
	private var vaultCacheMock: VaultCacheMock!
	private var viewModel: CurrentPasswordViewModel!
	private var viewController: CurrentPasswordViewController!
	private var coordinator: VaultPasswordChangingCoordinatorStub!

	override func setUp() async throws {
		try await super.setUp()
		vaultCacheMock = VaultCacheMock()
		let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
		try cacheVault(masterkeyFileData: MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 999, passphrase: "PW", pepper: [UInt8](), scryptCostParam: 2))
		viewModel = CurrentPasswordViewModel(vaultAccount: VaultAccount(vaultUID: "Vault1", delegateAccountUID: "1", vaultPath: CloudPath("/Vault"), vaultName: "Vault"), vaultCache: vaultCacheMock)
		coordinator = VaultPasswordChangingCoordinatorStub()
		viewController = CurrentPasswordViewController(viewModel: viewModel)
		viewController.coordinator = coordinator
		window = try showInWindow(UINavigationController(rootViewController: viewController))
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		vaultCacheMock = nil
		viewModel = nil
		viewController = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testCorrectPasswordContinues() {
		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		XCTAssertEqual(["PW"], coordinator.verifiedPasswords)
	}

	func testWrongPasswordShowsFooterUntilCorrectPasswordIsEntered() {
		viewModel.passwordCellViewModel.input.value = "wrong"
		viewController.confirm()
		XCTAssert(viewModel.showsIncorrectPasswordError)
		XCTAssert(coordinator.verifiedPasswords.isEmpty)

		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		XCTAssertFalse(viewModel.showsIncorrectPasswordError)
	}

	func testMalformedMasterkeyFileIsNoWrongPassword() async throws {
		cacheVault(masterkeyFileData: Data("malformed".utf8))
		viewModel.passwordCellViewModel.input.value = "PW"
		viewController.confirm()
		try await waitUntil { viewController.presentedViewController is UIAlertController }
		XCTAssertFalse(viewModel.showsIncorrectPasswordError)
		XCTAssert(coordinator.verifiedPasswords.isEmpty)
	}

	private func cacheVault(masterkeyFileData: Data) {
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: "Vault1", masterkeyFileData: masterkeyFileData, vaultConfigToken: nil, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
	}
}
