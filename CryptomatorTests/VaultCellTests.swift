//
//  VaultCellTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultCellTests: XCTestCase {
	func testSignInWarningTakesPrecedenceOverRelinkWarning() throws {
		let vault = createVault(cloudProviderType: .dropbox)
		vault.signInRequired.value = true
		vault.relinkNeed.value = .folderNotFound
		let cell = configuredCell(for: vault)
		try assertWarning(LocalizedString.getValue("vaultList.cell.signInRequired"), in: cell)

		vault.signInRequired.value = false
		try assertWarning(LocalizedString.getValue("vaultList.cell.vaultFolderNotFound"), in: cell)

		vault.relinkNeed.value = nil
		XCTAssertEqual("/Vault", cell.detailTextLabel?.text)
		XCTAssertEqual(.secondaryLabel, cell.detailTextLabel?.textColor)
	}

	func testCredentialMissingWarningTakesPrecedence() throws {
		let vault = createVault(cloudProviderType: .webDAV(type: .custom))
		vault.credentialMissing.value = true
		vault.signInRequired.value = true
		vault.relinkNeed.value = .folderNotFound
		let cell = configuredCell(for: vault)
		try assertWarning(LocalizedString.getValue("vaultList.cell.credentialMissing"), in: cell)

		vault.credentialMissing.value = false
		try assertWarning(LocalizedString.getValue("vaultList.cell.accountAccessDenied"), in: cell)
	}

	func testCredentialProviderShowsAccessDeniedWarning() throws {
		let vault = createVault(cloudProviderType: .webDAV(type: .custom))
		vault.signInRequired.value = true
		try assertWarning(LocalizedString.getValue("vaultList.cell.accountAccessDenied"), in: configuredCell(for: vault))
	}

	func testChangedServerKeyTakesPrecedenceOverADeniedLogin() throws {
		let vault = createVault(cloudProviderType: .sftp)
		vault.serverKeyChanged.value = true
		vault.signInRequired.value = true
		let cell = configuredCell(for: vault)
		try assertWarning(LocalizedString.getValue("vaultList.cell.serverKeyChanged"), in: cell)

		vault.serverKeyChanged.value = false
		try assertWarning(LocalizedString.getValue("vaultList.cell.accountAccessDenied"), in: cell)
	}

	func testPendingUploadsAreShownUnlessThereIsAWarning() throws {
		let vault = createVault(cloudProviderType: .smb)
		let cell = configuredCell(for: vault)
		XCTAssertEqual("/Vault", cell.detailTextLabel?.text)

		for (count, expectedText) in [(2, "2 uploads left"), (1, "1 upload left")] {
			vault.pendingUploads.value = PendingUploads(count: count, totalCount: count, progress: 0, isUploading: true, isVaultUnlocked: true)
			XCTAssertEqual(expectedText, cell.detailTextLabel?.text)
		}
		vault.signInRequired.value = true
		try assertWarning(LocalizedString.getValue("vaultList.cell.accountAccessDenied"), in: cell)
		vault.signInRequired.value = false
		XCTAssertEqual("1 upload left", cell.detailTextLabel?.text)

		vault.pendingUploads.value = nil
		XCTAssertEqual("/Vault", cell.detailTextLabel?.text)
	}

	// MARK: - Helpers

	private func createVault(cloudProviderType: CloudProviderType) -> VaultInfo {
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: "account-1", vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		return VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType), vaultListPosition: VaultListPosition(position: 0, vaultUID: vaultAccount.vaultUID))
	}

	private func configuredCell(for vault: VaultInfo) -> VaultCell {
		let cell = VaultCell(style: .subtitle, reuseIdentifier: nil)
		cell.configure(with: VaultCellViewModel(vault: vault))
		return cell
	}

	private func assertWarning(_ warning: String, in cell: VaultCell, file: StaticString = #filePath, line: UInt = #line) throws {
		let attributedText = try XCTUnwrap(cell.detailTextLabel?.attributedText, file: file, line: line)
		XCTAssert(attributedText.string.hasSuffix(" \(warning)"), "Unexpected subtitle: \(attributedText.string)", file: file, line: line)
		XCTAssertEqual(UIColor.systemOrange, attributedText.attribute(.foregroundColor, at: attributedText.length - 1, effectiveRange: nil) as? UIColor, file: file, line: line)
	}
}
