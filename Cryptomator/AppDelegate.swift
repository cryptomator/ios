//
//  AppDelegate.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 27.04.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCommon
import CryptomatorCommonCore
import Dependencies
import StoreKit
import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
	func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
		// Set up logger
		LoggerSetup.oneTimeSetup()

		// Set up IAP Checker
		setupIAP()

		// Set up database
		DatabaseManager.shared = DatabaseManager()

		Task {
			do {
				try await VaultDBManager.shared.recoverMissingFileProviderDomains()
			} catch {
				DDLogError("Recover missing FileProvider domains failed with error: \(error)")
			}
		}
		cleanup()

		// Set up cloud storage services
		CloudAccessSetups.setUpMicrosoftGraph(redirectURI: CloudAccessSecrets.microsoftGraphRedirectURI)

		// Set up purchase observers
		PremiumManager.shared.startObservingTransactionUpdates()
		SKPaymentQueue.default().add(StoreObserver.shared)
		return true
	}

	func applicationWillTerminate(_: UIApplication) {
		SKPaymentQueue.default().remove(StoreObserver.shared)
	}

	private func cleanup() {
		Task {
			try? await VaultDBManager.shared.removeAllUnusedFileProviderDomains()
			do {
				try await VaultDBManager.shared.removeAllUnusedDocumentStorageFolders()
			} catch {
				DDLogError("Clean up unused document storage folders failed with error: \(error)")
			}
		}
		Task {
			await AppTemporaryDirectory.runAtStartup()
		}
		do {
			try WebDAVCredentialManager.shared.removeCredentialsWithoutAccount(accountManager: CloudProviderAccountDBManager.shared)
		} catch {
			DDLogError("Clean up unused WebDAV Credentials failed with error: \(error)")
		}
		do {
			try ServerCredentialManager<SFTPCredential>.shared.removeCredentialsWithoutAccount(accountManager: CloudProviderAccountDBManager.shared)
		} catch {
			DDLogError("Clean up unused SFTP Credentials failed with error: \(error)")
		}
		do {
			try ServerCredentialManager<SMBCredential>.shared.removeCredentialsWithoutAccount(accountManager: CloudProviderAccountDBManager.shared)
		} catch {
			DDLogError("Clean up unused SMB Credentials failed with error: \(error)")
		}
		do {
			try LocalFileSystemBookmarkManager.removeAccountsWithoutVault(accountManager: CloudProviderAccountDBManager.shared, vaultAccountManager: VaultAccountDBManager.shared)
		} catch {
			DDLogError("Clean up unused local file system accounts failed with error: \(error)")
		}
	}

	private func setupIAP() {
		#if ALWAYS_PREMIUM
		DDLogDebug("Always activated premium")
		CryptomatorUserDefaults.shared.fullVersionUnlocked = true
		#else
		DDLogDebug("Freemium version")
		#endif
	}
}

/**
 Define the liveValue in the main target since compilation flags do not work on Swift Package Manager level.
 Be aware that it is needed to set the default value once per app launch (+ also when launching the FileProviderExtension).
 */
nonisolated extension FullVersionCheckerKey: DependencyKey {
	public static var liveValue: FullVersionChecker {
		#if ALWAYS_PREMIUM
		return AlwaysActivatedPremium.default
		#else
		return UserDefaultsFullVersionChecker.default
		#endif
	}
}
