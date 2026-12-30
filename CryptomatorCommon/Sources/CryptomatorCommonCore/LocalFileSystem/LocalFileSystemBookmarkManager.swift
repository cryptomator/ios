//
//  LocalFileSystemBookmarkManager.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 23.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Foundation

public enum LocalFileSystemBookmarkError: Error {
	case bookmarkNotFound
}

public enum LocalFileSystemBookmarkManager {
	private static let iCloudDrivePrefix = "/private/var/mobile/Library/Mobile Documents/"

	public static func getBookmarkedRootURL(for accountUID: String) throws -> URL {
		let (url, isStale) = try resolveBookmark(for: accountUID)
		if isStale {
			try saveBookmarkForRootURL(url, for: accountUID)
		}
		return url
	}

	/**
	 Never renews a stale bookmark, thus never writes to the keychain.
	 */
	public static func resolveBookmarkedRootURL(for accountUID: String) throws -> URL {
		return try resolveBookmark(for: accountUID).url
	}

	public static func saveBookmarkForRootURL(_ url: URL, for accountUID: String) throws {
		let stopAccess = url.startAccessingSecurityScopedResource()
		defer {
			if stopAccess {
				url.stopAccessingSecurityScopedResource()
			}
		}
		let bookmarkData = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
		try CryptomatorKeychain.localFileSystem.set(accountUID, value: bookmarkData)
	}

	public static func removeBookmarkedRootURL(for accountUID: String) throws {
		try CryptomatorKeychain.localFileSystem.delete(accountUID)
	}

	/// Picking a folder saves an account before the vault is added, and the account stays when the vault is removed. Call this only while no vault is being added, because that vault would lose its account.
	public static func removeAccountsWithoutVault(accountManager: CloudProviderAccountManager, vaultAccountManager: VaultAccountManager) throws {
		let usedAccountUIDs = try Set(vaultAccountManager.getAllAccounts().map(\.delegateAccountUID))
		for type in LocalFileSystemType.allCases {
			for accountUID in try accountManager.getAllAccountUIDs(for: .localFileSystem(type: type)) where !usedAccountUIDs.contains(accountUID) {
				try removeBookmarkedRootURL(for: accountUID)
				try accountManager.removeAccount(with: accountUID)
			}
		}
	}

	public static func getLocalFileSystemType(for url: URL) -> LocalFileSystemType {
		if url.path.hasPrefix(iCloudDrivePrefix) {
			return .iCloudDrive
		} else {
			return .custom
		}
	}

	static func getBookmarkData(for accountUID: String) throws -> Data? {
		return try CryptomatorKeychain.localFileSystem.getAsDataThrowing(accountUID)
	}

	static func restoreBookmarkData(_ bookmarkData: Data, for accountUID: String) throws {
		try CryptomatorKeychain.localFileSystem.set(accountUID, value: bookmarkData)
	}

	private static func resolveBookmark(for accountUID: String) throws -> (url: URL, isStale: Bool) {
		guard let bookmarkData = try getBookmarkData(for: accountUID) else {
			throw LocalFileSystemBookmarkError.bookmarkNotFound
		}
		var isStale = false
		do {
			let url = try URL(resolvingBookmarkData: bookmarkData, bookmarkDataIsStale: &isStale)
			return (url, isStale)
		} catch {
			DDLogError("Resolving the bookmark for local account \(accountUID) failed with error: \(error)")
			throw LocalFileSystemBookmarkError.bookmarkNotFound
		}
	}
}
