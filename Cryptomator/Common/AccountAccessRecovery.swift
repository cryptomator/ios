//
//  AccountAccessRecovery.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation

extension Notification.Name {
	/// The notification's object is the UID of the account.
	static let accountAccessWasDenied = Notification.Name("AccountAccessWasDenied")
	/// The notification's object is the UID of the account.
	static let accountAccessDidRecover = Notification.Name("AccountAccessDidRecover")
	/// The notification's object is the UID of the vault, and its `userInfo` holds whether the lock succeeded under `AccountAccessRecovery.vaultLockSucceededKey`.
	static let accountAccessRecoveryVaultLockDidSettle = Notification.Name("AccountAccessRecoveryVaultLockDidSettle")
}

/**
 Restores the access to a cloud account after the user signed in again, edited its credential or checked the key of its server.

 The File Provider extension keeps providers built from the old credential. Thus each vault of the account is locked gracefully, so that its next unlock builds a new one. A vault that is busy or doesn't answer keeps its provider until its next lock.
 */
final class AccountAccessRecovery: CloudProviderUpdating {
	static let shared = AccountAccessRecovery()
	static let vaultLockSucceededKey = "vaultLockSucceeded"

	private let providerManager: CloudProviderUpdating
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let vaultAccountManager: VaultAccountManager
	private let microsoftGraphAccountManager: MicrosoftGraphAccountManager
	private let vaultLockTimeout: Duration
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	init(providerManager: CloudProviderUpdating = CloudProviderDBManager.shared,
	     signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	     vaultAccountManager: VaultAccountManager = VaultAccountDBManager.shared,
	     microsoftGraphAccountManager: MicrosoftGraphAccountManager = MicrosoftGraphAccountDBManager.shared,
	     vaultLockTimeout: Duration = .seconds(60)) {
		self.providerManager = providerManager
		self.signInStatusManager = signInStatusManager
		self.vaultAccountManager = vaultAccountManager
		self.microsoftGraphAccountManager = microsoftGraphAccountManager
		self.vaultLockTimeout = vaultLockTimeout
	}

	/// Also restores the other Microsoft accounts that share the login. Their vaults need no new provider, because Microsoft's tokens are read anew for each request. Only those of a denied account are locked, because the lock makes Files list them again.
	func providerShouldUpdate(with accountUID: String) {
		restoreAccess(toAccountWithUID: accountUID, locksVaults: true)
		for siblingAccountUID in getAccountUIDs(sharingLoginWith: accountUID) {
			restoreAccess(toAccountWithUID: siblingAccountUID, locksVaults: signInStatusManager.isSignInRequired(forAccountUID: siblingAccountUID))
		}
	}

	private func getAccountUIDs(sharingLoginWith accountUID: String) -> [String] {
		do {
			return try microsoftGraphAccountManager.getAccountUIDs(sharingLoginWith: accountUID)
		} catch {
			DDLogError("Reading the accounts that share the login of account \(accountUID) failed with error: \(error)")
			return []
		}
	}

	/// Clears the markers before any lock, so that a busy or unreachable extension never keeps a warning up.
	private func restoreAccess(toAccountWithUID accountUID: String, locksVaults: Bool) {
		providerManager.providerShouldUpdate(with: accountUID)
		signInStatusManager.clearSignInRequired(forAccountUID: accountUID)
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: accountUID)
		guard locksVaults else {
			return
		}
		let vaultUIDs: [String]
		do {
			vaultUIDs = try vaultAccountManager.getVaultUIDs(forAccountUID: accountUID)
		} catch {
			DDLogError("Reading the vaults of account \(accountUID) failed with error: \(error)")
			return
		}
		for vaultUID in vaultUIDs {
			Task {
				let succeeded = await gracefulLockVault(withUID: vaultUID)
				NotificationCenter.default.post(name: .accountAccessRecoveryVaultLockDidSettle, object: vaultUID, userInfo: [Self.vaultLockSucceededKey: succeeded])
			}
		}
	}

	private func gracefulLockVault(withUID vaultUID: String) async -> Bool {
		let domainIdentifier = NSFileProviderDomainIdentifier(vaultUID)
		return await fileProviderConnector.callWithDeadline(serviceName: .vaultLocking, domainIdentifier: domainIdentifier, timeout: vaultLockTimeout, fallback: false) { (proxy: VaultLocking, reply) in
			proxy.gracefulLockVault(domainIdentifier: domainIdentifier) { @Sendable error in
				if let error {
					DDLogError("Locking vault \(vaultUID) after restoring its account access failed with error: \(error)")
				}
				reply(error == nil)
			}
		}
	}
}
