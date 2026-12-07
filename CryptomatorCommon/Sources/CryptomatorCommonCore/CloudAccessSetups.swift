//
//  CloudAccessSetups.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Foundation
import MSAL
import os

public enum CloudAccessSetupsError: Error {
	case microsoftGraphNotSetUp
}

public enum CloudAccessSetups {
	/// The app and every extension must build this with equal values, so they share the logins and the token refresh lock. The services are the ones the app and the Box, Dropbox and pCloud SDKs used before cloud-access-swift 5.0, so existing logins stay signed in.
	public static let oauth: OAuthPersistence = {
		let tokenLockDirectory = tokenLockContainerURL().appendingPathComponent("OAuthTokenLocks", isDirectory: true)
		let services: [OAuthProvider: String] = [
			.box: CryptomatorKeychain.box.prefixedService,
			.dropbox: OAuthPersistence.legacyDropboxService(keychainService: CryptomatorConstants.mainAppBundleId),
			.pCloud: CryptomatorKeychain.pCloud.prefixedService
		]
		do {
			return try OAuthPersistence.keychain(accessGroup: nil, tokenLockDirectory: tokenLockDirectory, services: services)
		} catch {
			fatalError("Creating the OAuth persistence failed with error: \(error)")
		}
	}()

	/// The App Group is missing in package tests, which run without a host app, so this falls back to the temporary directory.
	private static func tokenLockContainerURL() -> URL {
		guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CryptomatorConstants.appGroupName) else {
			DDLogError("App Group container \(CryptomatorConstants.appGroupName) is unavailable, so OAuth token refreshes are not coordinated with other processes")
			return FileManager.default.temporaryDirectory
		}
		return containerURL
	}

	public static let box = BoxSetup(clientID: CloudAccessSecrets.boxClientId, clientSecret: CloudAccessSecrets.boxClientSecret, oauth: oauth)
	public static let dropbox = DropboxSetup(appKey: CloudAccessSecrets.dropboxAppKey, oauth: oauth)
	public static let googleDrive = GoogleDriveSetup(clientID: CloudAccessSecrets.googleDriveClientId, redirectURL: CloudAccessSecrets.googleDriveRedirectURL!, oauth: oauth)
	public static let pCloud = PCloudSetup(appKey: CloudAccessSecrets.pCloudAppKey, oauth: oauth)

	private static let microsoftGraphSetup = OSAllocatedUnfairLock<Result<MicrosoftGraphSetup, Error>?>(initialState: nil)

	/// Each process registers its own MSAL application, because the redirect URI contains the process's bundle identifier.
	public static func setUpMicrosoftGraph(redirectURI: String = "msauth.\(Bundle.main.bundleIdentifier!)://auth") {
		let result = Result {
			let configuration = MSALPublicClientApplicationConfig(clientId: CloudAccessSecrets.microsoftGraphClientId, redirectUri: redirectURI, authority: nil)
			configuration.cacheConfig.keychainSharingGroup = CryptomatorConstants.mainAppBundleId
			return try MicrosoftGraphSetup(clientApplication: MSALPublicClientApplication(configuration: configuration))
		}
		if case let .failure(error) = result {
			DDLogError("Setting up Microsoft Graph failed with error: \(error)")
		}
		microsoftGraphSetup.withLock { $0 = result }
	}

	public static func microsoftGraph() throws -> MicrosoftGraphSetup {
		guard let result = microsoftGraphSetup.withLock({ $0 }) else {
			throw CloudAccessSetupsError.microsoftGraphNotSetUp
		}
		return try result.get()
	}
}
