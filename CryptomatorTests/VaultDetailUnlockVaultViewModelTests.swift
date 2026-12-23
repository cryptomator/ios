//
//  VaultDetailUnlockVaultViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultDetailUnlockVaultViewModelTests: XCTestCase {
	func testOnlyCorrectPasswordIsSavedForFaceID() throws {
		let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
		let masterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 999, passphrase: "PW", pepper: [UInt8](), scryptCostParam: 2)
		let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: "1", vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		let vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox), vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: "Vault1"))
		let passwordManagerMock = CryptomatorCommonCore.VaultPasswordManagerMock()
		let viewModel = VaultDetailUnlockVaultViewModel(vault: vaultInfo, biometryTypeName: "Face ID", passwordManager: passwordManagerMock)

		try withCachedVault(vaultAccount, masterkeyFileData: masterkeyFileData) { _ in
			viewModel.passwordCellViewModel.input.value = "wrong"
			XCTAssertThrowsError(try viewModel.unlockVault()) { error in
				XCTAssertEqual(.invalidPassphrase, error as? MasterkeyFileError)
			}
			XCTAssertNil(passwordManagerMock.setPasswordForVaultUIDReceivedArguments)

			viewModel.passwordCellViewModel.input.value = "PW"
			try viewModel.unlockVault()
			XCTAssertEqual("PW", passwordManagerMock.setPasswordForVaultUIDReceivedArguments?.password)
			XCTAssertEqual("Vault1", passwordManagerMock.setPasswordForVaultUIDReceivedArguments?.vaultUID)
		}
	}
}
