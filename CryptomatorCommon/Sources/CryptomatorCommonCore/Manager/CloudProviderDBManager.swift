//
//  CloudProviderDBManager.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 20.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import Foundation
import os

public protocol CloudProviderManager {
	func getProvider(with accountUID: String) throws -> CloudProvider
	func getBackgroundSessionProvider(with accountUID: String, sessionIdentifier: String) throws -> CloudProvider
}

public protocol CloudProviderUpdating {
	func providerShouldUpdate(with accountUID: String)
}

extension CloudProviderManager where Self: CloudProviderUpdating {
	/// A provider that has read a file before can keep downloading that version after another device has replaced the file.
	func getUpdatedProvider(with accountUID: String) throws -> CloudProvider {
		providerShouldUpdate(with: accountUID)
		return try LocalizedCloudProviderDecorator(delegate: getProvider(with: accountUID))
	}
}

struct CachedProvider {
	let accountUID: String
	let provider: CloudProvider
	let backgroundSessionIdentifier: String?
	var isBackgroundSession: Bool {
		backgroundSessionIdentifier != nil
	}
}

/// @unchecked Sendable: all stored properties are immutable, and Sendable apart from the credential manager doubles that tests inject. Only test doubles subclass the class.
public class CloudProviderDBManager: CloudProviderManager, CloudProviderUpdating, @unchecked Sendable {
	static let cachedProvider = OSAllocatedUnfairLock(initialState: [CachedProvider]())
	public static let shared = CloudProviderDBManager(accountManager: CloudProviderAccountDBManager.shared)
	let accountManager: CloudProviderAccountDBManager
	private let s3CredentialManager: S3CredentialManagerType
	private let sftpCredentialManager: any ServerCredentialManaging<SFTPCredential>
	private let smbCredentialManager: any ServerCredentialManaging<SMBCredential>
	private let webDAVCredentialManager: WebDAVCredentialManaging

	private let maxPageSizeForFileProvider = 500

	init(accountManager: CloudProviderAccountDBManager,
	     s3CredentialManager: S3CredentialManagerType = S3CredentialManager.shared,
	     sftpCredentialManager: any ServerCredentialManaging<SFTPCredential> = ServerCredentialManager<SFTPCredential>.shared,
	     smbCredentialManager: any ServerCredentialManaging<SMBCredential> = ServerCredentialManager<SMBCredential>.shared,
	     webDAVCredentialManager: WebDAVCredentialManaging = WebDAVCredentialManager.shared) {
		self.accountManager = accountManager
		self.s3CredentialManager = s3CredentialManager
		self.sftpCredentialManager = sftpCredentialManager
		self.smbCredentialManager = smbCredentialManager
		self.webDAVCredentialManager = webDAVCredentialManager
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
		case .sftp:
			let credential = try getServerCredential(for: accountUID, from: sftpCredentialManager)
			provider = try SFTPCloudProvider(credential: credential, maxPageSize: .max)
		case .smb:
			let credential = try getServerCredential(for: accountUID, from: smbCredentialManager)
			provider = try SMBCloudProvider(credential: credential, maxPageSize: .max)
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
		case .sftp:
			let credential = try getServerCredential(for: accountUID, from: sftpCredentialManager)
			provider = try SFTPCloudProvider(credential: credential, maxPageSize: maxPageSizeForFileProvider)
		case .smb:
			let credential = try getServerCredential(for: accountUID, from: smbCredentialManager)
			provider = try SMBCloudProvider(credential: credential, maxPageSize: maxPageSizeForFileProvider)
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
		guard let credential = try s3CredentialManager.getCredential(with: accountUID) else {
			DDLogError("No readable S3 credential in keychain for account \(accountUID)")
			throw CloudProviderAccountError.credentialMissing
		}
		return credential
	}

	private func getServerCredential<Credential>(for accountUID: String, from credentialManager: any ServerCredentialManaging<Credential>) throws -> Credential {
		guard let credential = try credentialManager.getCredential(with: accountUID) else {
			DDLogError("No readable \(Credential.self) in keychain for account \(accountUID)")
			throw CloudProviderAccountError.credentialMissing
		}
		return credential
	}

	private func getWebDAVCredential(for accountUID: String) throws -> WebDAVCredential {
		guard let credential = try webDAVCredentialManager.getCredentialFromKeychain(with: accountUID) else {
			DDLogError("No readable WebDAV credential in keychain for account \(accountUID)")
			throw CloudProviderAccountError.credentialMissing
		}
		return credential
	}

	/// An unreadable keychain or a missing account row counts as present, so that neither sends the user to re-enter a credential that may still be there.
	func credentialMissing(forAccountUID accountUID: String) -> Bool {
		do {
			switch try accountManager.getAccount(for: accountUID).cloudProviderType {
			case .s3:
				return try s3CredentialManager.getCredential(with: accountUID) == nil
			case .sftp:
				return try sftpCredentialManager.getCredential(with: accountUID) == nil
			case .smb:
				return try smbCredentialManager.getCredential(with: accountUID) == nil
			case .webDAV:
				return try webDAVCredentialManager.getCredentialFromKeychain(with: accountUID) == nil
			default:
				return false
			}
		} catch {
			DDLogError("Checking whether the credential of account \(accountUID) is missing failed with error: \(error)")
			return false
		}
	}

	public func providerShouldUpdate(with accountUID: String) {
		CloudProviderDBManager.cachedProvider.withLock { $0.removeAll(where: { $0.accountUID == accountUID }) }
	}
}
