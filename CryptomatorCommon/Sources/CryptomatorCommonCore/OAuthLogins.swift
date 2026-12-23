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

public struct OAuthLoginInfo: Sendable {
	public let username: String
	public let teamName: String?

	public init(username: String, teamName: String? = nil) {
		self.username = username
		self.teamName = teamName
	}
}

public enum OAuthLogins {
	public static func cachedLoginInfo(for cloudProviderType: CloudProviderType, accountUID: String) throws -> OAuthLoginInfo? {
		return try storedLogin(for: cloudProviderType, accountUID: accountUID).cachedLoginInfo()
	}

	public static func fetchLoginInfo(for cloudProviderType: CloudProviderType, accountUID: String) async throws -> OAuthLoginInfo {
		return try await storedLogin(for: cloudProviderType, accountUID: accountUID).getLoginInfo()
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

/// The OAuth credentials of cloud-access-swift declare no common protocol. They share all of these methods except the two for the login info, which the app adds.
private protocol StoredOAuthLogin: Sendable {
	func hasStoredLogin() throws -> Bool
	func cachedUsername() throws -> String?
	@concurrent func getUsername() async throws -> String
	func cachedLoginInfo() throws -> OAuthLoginInfo?
	@concurrent func getLoginInfo() async throws -> OAuthLoginInfo
	@concurrent func deauthenticate() async throws
}

private extension StoredOAuthLogin {
	func cachedLoginInfo() throws -> OAuthLoginInfo? {
		return try cachedUsername().map { OAuthLoginInfo(username: $0) }
	}

	@concurrent func getLoginInfo() async throws -> OAuthLoginInfo {
		return try await OAuthLoginInfo(username: getUsername())
	}
}

extension BoxCredential: StoredOAuthLogin {}

extension DropboxCredential: StoredOAuthLogin {
	fileprivate func cachedLoginInfo() throws -> OAuthLoginInfo? {
		return try cachedAccountInfo().map { OAuthLoginInfo(username: $0.email, teamName: $0.teamName) }
	}

	@concurrent fileprivate func getLoginInfo() async throws -> OAuthLoginInfo {
		let accountInfo = try await getAccountInfo()
		return OAuthLoginInfo(username: accountInfo.email, teamName: accountInfo.teamName)
	}
}

extension GoogleDriveCredential: StoredOAuthLogin {}
extension PCloudCredential: StoredOAuthLogin {}
