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
	private let vaultLockTimeout: Duration
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	init(providerManager: CloudProviderUpdating = CloudProviderDBManager.shared,
	     signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	     vaultAccountManager: VaultAccountManager = VaultAccountDBManager.shared,
	     vaultLockTimeout: Duration = .seconds(60)) {
		self.providerManager = providerManager
		self.signInStatusManager = signInStatusManager
		self.vaultAccountManager = vaultAccountManager
		self.vaultLockTimeout = vaultLockTimeout
	}

	/// Clears the markers before any lock, so that a busy or unreachable extension never keeps a warning up.
	func providerShouldUpdate(with accountUID: String) {
		providerManager.providerShouldUpdate(with: accountUID)
		let vaultUIDs: [String]
		do {
			vaultUIDs = try vaultAccountManager.getVaultUIDs(forAccountUID: accountUID)
		} catch {
			DDLogError("Reading the vaults of account \(accountUID) failed with error: \(error)")
			vaultUIDs = []
		}
		guard !vaultUIDs.isEmpty || signInStatusManager.isSignInRequired(forAccountUID: accountUID) || signInStatusManager.isServerKeyChanged(forAccountUID: accountUID) else {
			return
		}
		signInStatusManager.clearSignInRequired(forAccountUID: accountUID)
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: accountUID)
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
