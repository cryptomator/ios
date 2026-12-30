//
//  XCTest+AccountAccess.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
extension XCTestCase {
	func createDropboxVault(vaultUID: String = "Vault1") -> VaultInfo {
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: "1", vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		return VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox), vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: vaultUID))
	}

	func assertSignInIsRequested(for vault: VaultInfo, by viewController: UIViewController, signInStatusManagerMock: CloudAccountSignInStatusManagerMock, after operation: () async throws -> Void) async throws {
		var deniedAccountUIDs = [String?]()
		let subscriber = NotificationCenter.default.publisher(for: .accountAccessWasDenied).sink { deniedAccountUIDs.append($0.object as? String) }
		defer {
			subscriber.cancel()
		}
		try await operation()
		let expectedAlert = VaultAccountAccess(vault: vault, signInStatusManager: signInStatusManagerMock).deniedAlert
		try await waitUntil { (viewController.presentedViewController as? UIAlertController)?.title == expectedAlert.title }
		XCTAssertEqual(expectedAlert.message, (viewController.presentedViewController as? UIAlertController)?.message)
		XCTAssertEqual([vault.vaultUID], signInStatusManagerMock.markSignInRequiredForVaultUIDReceivedInvocations)
		XCTAssertEqual([vault.delegateAccountUID], deniedAccountUIDs)
	}
}

extension MissingLoginCheck {
	/// Doesn't look into the keychain, which holds none of the tests' logins.
	static let noneMissing = MissingLoginCheck(hasStoredLogin: { _ in true }, hasMicrosoftGraphLogin: { _ in true })
}
