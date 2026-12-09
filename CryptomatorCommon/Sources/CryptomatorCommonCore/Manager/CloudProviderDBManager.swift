//
//  CloudProviderDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 20.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Foundation
import os

public protocol CloudProviderManager {
	func getProvider(with accountUID: String) throws -> CloudProvider
	func getBackgroundSessionProvider(with accountUID: String, sessionIdentifier: String) throws -> CloudProvider
}

public protocol CloudProviderUpdating {
	func providerShouldUpdate(with accountUID: String)
}

struct CachedProvider {
	let accountUID: String
	let provider: CloudProvider
	let backgroundSessionIdentifier: String?
	var isBackgroundSession: Bool {
		backgroundSessionIdentifier != nil
	}
}

/// @unchecked Sendable: all stored properties are immutable and Sendable; the class is only subclassed by test doubles
public class CloudProviderDBManager: CloudProviderManager, CloudProviderUpdating, @unchecked Sendable {
	static let cachedProvider = OSAllocatedUnfairLock(initialState: [CachedProvider]())
	public static let shared = CloudProviderDBManager(accountManager: CloudProviderAccountDBManager.shared)
	let accountManager: CloudProviderAccountDBManager

	private let maxPageSizeForFileProvider = 500

	init(accountManager: CloudProviderAccountDBManager) {
		self.accountManager = accountManager
	}

	public func getProvider(with accountUID: String) throws -> CloudProvider {
		if let entry = CloudProviderDBManager.cachedProvider.withLock({ $0.first(where: {
			$0.accountUID == accountUID && !$0.isBackgroundSession
		}) }) {
			return entry.provider
		}
		return try createProvider(for: accountUID)
	}

	public func getBackgroundSessionProvider(with accountUID: String, sessionIdentifier: String) throws -> any CloudProvider {
		if let entry = CloudProviderDBManager.cachedProvider.withLock({ $0.first(where: {
			$0.accountUID == accountUID && $0.backgroundSessionIdentifier == sessionIdentifier
		}) }) {
			return entry.provider
		}
		return try createBackgroundSessionProvider(for: accountUID, sessionIdentifier: sessionIdentifier)
	}

	/**
	 Creates and returns a cloud provider for the given `accountUID`.
	 */
	func createProvider(for accountUID: String) throws -> CloudProvider {
		let account = try accountManager.getAccount(for: accountUID)
		let provider: CloudProvider
		switch account.cloudProviderType {
		case .box:
			let credential = try BoxCredential(userID: accountUID, setup: CloudAccessSetups.box)
			provider = try BoxCloudProvider(credential: credential, maxPageSize: .max)
		case .dropbox:
			let credential = try DropboxCredential(userID: accountUID, setup: CloudAccessSetups.dropbox)
			provider = DropboxCloudProvider(credential: credential, maxPageSize: .max)
		case .googleDrive:
			let credential = try GoogleDriveCredential(userID: accountUID, setup: CloudAccessSetups.googleDrive)
			provider = try GoogleDriveCloudProvider(credential: credential, maxPageSize: .max)
		case .localFileSystem:
			let rootURL = try LocalFileSystemBookmarkManager.getBookmarkedRootURL(for: accountUID)
			provider = try LocalFileSystemProvider(rootURL: rootURL, maxPageSize: .max)
		case let .microsoftGraph(type):
			let account = try MicrosoftGraphAccountDBManager.shared.getAccount(for: accountUID)
			let credential = try MicrosoftGraphCredential(identifier: account.credentialID, type: type, setup: CloudAccessSetups.microsoftGraph())
			provider = try MicrosoftGraphCloudProvider(credential: credential, driveIdentifier: account.driveID, maxPageSize: .max)
		case .pCloud:
			let credential = try PCloudCredential(userID: accountUID, setup: CloudAccessSetups.pCloud)
			provider = try PCloudCloudProvider(credential: credential, maxPageSize: .max)
		case .s3:
			let credential = try getS3Credential(for: accountUID)
			provider = try S3CloudProvider(credential: credential)
		case .webDAV:
			let credential = try getWebDAVCredential(for: accountUID)
			provider = try WebDAVCloudProvider(credential: credential, maxPageSize: .max)
		}
		CloudProviderDBManager.cachedProvider.withLock { $0.append(
			.init(
				accountUID: accountUID,
				provider: provider,
				backgroundSessionIdentifier: nil
			)
		) }
		return provider
	}

	/**
	 Creates and returns a cloud provider for the given `accountUID` using a background URLSession with the given `sessionIdentifier`.

	 The number of returned items from a `fetchItemList(forFolderAt:pageToken:)` call is limited to 500.
	 This is necessary because otherwise memory limit problems can occur with folders with many items in the `FileProviderExtension` where a background `URLSession` is used.
	 */
	func createBackgroundSessionProvider(for accountUID: String, sessionIdentifier: String) throws -> CloudProvider {
		let account = try accountManager.getAccount(for: accountUID)
		let provider: CloudProvider
		switch account.cloudProviderType {
		case .box:
			let credential = try BoxCredential(userID: accountUID, setup: CloudAccessSetups.box)
			provider = try BoxCloudProvider.withBackgroundSession(credential: credential, maxPageSize: maxPageSizeForFileProvider, sessionIdentifier: sessionIdentifier, sharedContainerIdentifier: CryptomatorConstants.appGroupName)
		case .dropbox:
			let credential = try DropboxCredential(userID: accountUID, setup: CloudAccessSetups.dropbox)
			provider = DropboxCloudProvider.withBackgroundSession(credential: credential, maxPageSize: maxPageSizeForFileProvider, sessionIdentifier: sessionIdentifier, sharedContainerIdentifier: CryptomatorConstants.appGroupName)
		case .googleDrive:
			let credential = try GoogleDriveCredential(userID: accountUID, setup: CloudAccessSetups.googleDrive)
			provider = try GoogleDriveCloudProvider.withBackgroundSession(credential: credential, maxPageSize: maxPageSizeForFileProvider, sessionIdentifier: sessionIdentifier, sharedContainerIdentifier: CryptomatorConstants.appGroupName)
		case .localFileSystem:
			let rootURL = try LocalFileSystemBookmarkManager.getBookmarkedRootURL(for: accountUID)
			provider = try LocalFileSystemProvider(rootURL: rootURL, maxPageSize: maxPageSizeForFileProvider)
		case let .microsoftGraph(type):
			let account = try MicrosoftGraphAccountDBManager.shared.getAccount(for: accountUID)
			let credential = try MicrosoftGraphCredential(identifier: account.credentialID, type: type, setup: CloudAccessSetups.microsoftGraph())
			provider = try MicrosoftGraphCloudProvider.withBackgroundSession(credential: credential, driveIdentifier: account.driveID, maxPageSize: maxPageSizeForFileProvider, sessionIdentifier: sessionIdentifier, sharedContainerIdentifier: CryptomatorConstants.appGroupName)
		case .pCloud:
			let credential = try PCloudCredential(userID: accountUID, setup: CloudAccessSetups.pCloud)
			provider = try PCloudCloudProvider.withBackgroundSession(credential: credential, maxPageSize: maxPageSizeForFileProvider, sessionIdentifier: sessionIdentifier, sharedContainerIdentifier: CryptomatorConstants.appGroupName)
		case .s3:
			let credential = try getS3Credential(for: accountUID)
			provider = try S3CloudProvider.withBackgroundSession(credential: credential, maxPageSize: maxPageSizeForFileProvider, sessionIdentifier: sessionIdentifier, sharedContainerIdentifier: CryptomatorConstants.appGroupName)
		case .webDAV:
			let credential = try getWebDAVCredential(for: accountUID)
			provider = try WebDAVCloudProvider.withBackgroundSession(credential: credential, maxPageSize: maxPageSizeForFileProvider, sessionIdentifier: sessionIdentifier, sharedContainerIdentifier: CryptomatorConstants.appGroupName)
		}
		CloudProviderDBManager.cachedProvider.withLock { $0.append(
			.init(
				accountUID: accountUID,
				provider: provider,
				backgroundSessionIdentifier: sessionIdentifier
			)
		) }
		return provider
	}

	private func getS3Credential(for accountUID: String) throws -> S3Credential {
		guard let credential = S3CredentialManager.shared.getCredential(with: accountUID) else {
			DDLogError("No readable S3 credential in keychain for account \(accountUID)")
			throw CloudProviderAccountError.accountNotFoundError
		}
		return credential
	}

	private func getWebDAVCredential(for accountUID: String) throws -> WebDAVCredential {
		guard let credential = WebDAVCredentialManager.shared.getCredentialFromKeychain(with: accountUID) else {
			DDLogError("No readable WebDAV credential in keychain for account \(accountUID)")
			throw CloudProviderAccountError.accountNotFoundError
		}
		return credential
	}

	public func providerShouldUpdate(with accountUID: String) {
		CloudProviderDBManager.cachedProvider.withLock { $0.removeAll(where: { $0.accountUID == accountUID }) }
	}
}
