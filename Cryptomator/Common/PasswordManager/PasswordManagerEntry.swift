//
//  PasswordManagerEntry.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Foundation
import JOSESwift

/// Saved entries can't be migrated, so a changed user name leaves the old entry behind and lets the next save add another one.
struct PasswordManagerEntry: Equatable {
	let userName: String
	let title: String

	private static let shortIDLength = 4

	static func password(vaultName: String, vaultUID: String, vaultCache: VaultCache = VaultDBCache()) -> PasswordManagerEntry {
		return password(vaultName: vaultName, vaultID: vaultID(forVaultUID: vaultUID, vaultCache: vaultCache))
	}

	static func password(vaultName: String, vaultID: String) -> PasswordManagerEntry {
		return PasswordManagerEntry(userName: "\(vaultName) (\(shortID(of: vaultID)))", title: "Cryptomator – \(vaultName)")
	}

	static func recoveryKey(vaultName: String, vaultUID: String, vaultCache: VaultCache = VaultDBCache()) -> PasswordManagerEntry {
		return recoveryKey(vaultName: vaultName, vaultID: vaultID(forVaultUID: vaultUID, vaultCache: vaultCache))
	}

	static func recoveryKey(vaultName: String, vaultID: String) -> PasswordManagerEntry {
		let passwordEntry = password(vaultName: vaultName, vaultID: vaultID)
		let suffix = LocalizedString.getValue("recoveryKey.title")
		return PasswordManagerEntry(userName: "\(passwordEntry.userName) – \(suffix)", title: "\(passwordEntry.title) – \(suffix)")
	}

	/// Falls back to the `vaultUID` for a vault without a readable config. The `vaultUID` changes each time the vault is added.
	private static func vaultID(forVaultUID vaultUID: String, vaultCache: VaultCache) -> String {
		do {
			guard let vaultConfigToken = try vaultCache.getCachedVault(withVaultUID: vaultUID).vaultConfigToken else {
				return vaultUID
			}
			let payload = try JWS(compactSerialization: vaultConfigToken).payload.data()
			return try JSONDecoder().decode(VaultConfigID.self, from: payload).jti
		} catch {
			DDLogError("Reading the ID of vault \(vaultUID) from its config failed with error: \(error)")
			return vaultUID
		}
	}

	/// iOS writes the ID in upper case, the other platforms in lower case.
	private static func shortID(of vaultID: String) -> String {
		return vaultID.prefix(shortIDLength).uppercased()
	}
}

private nonisolated struct VaultConfigID: Decodable {
	let jti: String
}
