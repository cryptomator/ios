//
//  OAuthLogins.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

public enum OAuthLoginsError: Error {
	case unsupportedCloudProviderType
}

public enum OAuthLogins {
	public static func cachedUsername(for cloudProviderType: CloudProviderType, accountUID: String) throws -> String? {
		return try storedLogin(for: cloudProviderType, accountUID: accountUID).cachedUsername()
	}

	public static func fetchUsername(for cloudProviderType: CloudProviderType, accountUID: String) async throws -> String {
		return try await storedLogin(for: cloudProviderType, accountUID: accountUID).getUsername()
	}

	public static func hasStoredLogin(for cloudProviderType: CloudProviderType, accountUID: String) throws -> Bool {
		return try storedLogin(for: cloudProviderType, accountUID: accountUID).hasStoredLogin()
	}

	public static func deauthenticate(for cloudProviderType: CloudProviderType, accountUID: String) async throws {
		try await storedLogin(for: cloudProviderType, accountUID: accountUID).deauthenticate()
	}

	private static func storedLogin(for cloudProviderType: CloudProviderType, accountUID: String) throws -> any StoredOAuthLogin {
		switch cloudProviderType {
		case .box:
			return try BoxCredential(userID: accountUID, setup: CloudAccessSetups.box)
		case .dropbox:
			return try DropboxCredential(userID: accountUID, setup: CloudAccessSetups.dropbox)
		case .googleDrive:
			return try GoogleDriveCredential(userID: accountUID, setup: CloudAccessSetups.googleDrive)
		case .pCloud:
			return try PCloudCredential(userID: accountUID, setup: CloudAccessSetups.pCloud)
		default:
			throw OAuthLoginsError.unsupportedCloudProviderType
		}
	}
}

/// The OAuth credentials of cloud-access-swift share these methods without declaring a common protocol.
private protocol StoredOAuthLogin: Sendable {
	func hasStoredLogin() throws -> Bool
	func cachedUsername() throws -> String?
	@concurrent func getUsername() async throws -> String
	@concurrent func deauthenticate() async throws
}

extension BoxCredential: StoredOAuthLogin {}
extension DropboxCredential: StoredOAuthLogin {}
extension GoogleDriveCredential: StoredOAuthLogin {}
extension PCloudCredential: StoredOAuthLogin {}
