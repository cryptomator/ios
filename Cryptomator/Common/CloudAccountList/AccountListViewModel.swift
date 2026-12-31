//
//  AccountListViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 19.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import Dependencies
import Foundation
import GRDB
import UIKit

class AccountListViewModel: AccountListViewModelProtocol {
	let headerTitle = LocalizedString.getValue("accountList.header.title")
	let emptyListMessage = LocalizedString.getValue("accountList.emptyList.message")
	let cloudProviderType: CloudProviderType
	private let dbManager: DatabaseManager
	private let cloudAuthenticator: CloudAuthenticator
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let missingLoginCheck: MissingLoginCheck
	private let vaultAccountManager: VaultAccountManager
	@Dependency(\.fileProviderConnector) private var fileProviderConnector
	private var observation: DatabaseCancellable?
	private lazy var databaseChangedPublisher = CurrentValueSubject<Result<[TableViewCellViewModel], Error>, Never>(.success([]))
	private let signOutErrorSubject = PassthroughSubject<Error, Never>()
	private let cachedLoginInfo: (CloudProviderType, String) throws -> OAuthLoginInfo?
	private let fetchLoginInfo: (CloudProviderType, String) async throws -> OAuthLoginInfo
	private let s3CredentialManager: S3CredentialManagerType
	private let sftpCredentialManager: any ServerCredentialManaging<SFTPCredential>
	private let smbCredentialManager: any ServerCredentialManaging<SMBCredential>
	private let webDAVCredentialManager: any ServerCredentialManaging<WebDAVCredential>
	private let microsoftGraphAccountManager: MicrosoftGraphAccountManager
	private let microsoftGraphUsername: @MainActor (_ credentialID: String) throws -> String
	/// What `refreshItems` last read for each account UID, without the content that was fetched online since. `nil` until the first read succeeds.
	private var storedContents: [String: AccountCellContent]?
	private var onlineRefreshFailed = false
	private var signingOutAccountUIDs = Set<String>()
	private var subscribers = Set<AnyCancellable>()

	init(with cloudProviderType: CloudProviderType,
	     dbManager: DatabaseManager = DatabaseManager.shared,
	     cloudAuthenticator: CloudAuthenticator = CloudAuthenticator(accountManager: CloudProviderAccountDBManager.shared),
	     signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	     missingLoginCheck: MissingLoginCheck = MissingLoginCheck(),
	     vaultAccountManager: VaultAccountManager = VaultAccountDBManager.shared,
	     cachedLoginInfo: @escaping (CloudProviderType, String) throws -> OAuthLoginInfo? = OAuthLogins.cachedLoginInfo(for:accountUID:),
	     fetchLoginInfo: @escaping (CloudProviderType, String) async throws -> OAuthLoginInfo = OAuthLogins.fetchLoginInfo(for:accountUID:),
	     s3CredentialManager: S3CredentialManagerType = S3CredentialManager.shared,
	     sftpCredentialManager: any ServerCredentialManaging<SFTPCredential> = ServerCredentialManager<SFTPCredential>.shared,
	     smbCredentialManager: any ServerCredentialManaging<SMBCredential> = ServerCredentialManager<SMBCredential>.shared,
	     webDAVCredentialManager: any ServerCredentialManaging<WebDAVCredential> = ServerCredentialManager<WebDAVCredential>.shared,
	     microsoftGraphAccountManager: MicrosoftGraphAccountManager = MicrosoftGraphAccountDBManager.shared,
	     microsoftGraphUsername: @escaping @MainActor (_ credentialID: String) throws -> String = { try MicrosoftGraphLogins.username(for: $0, setup: CloudAccessSetups.microsoftGraph()) }) {
		self.cloudProviderType = cloudProviderType
		self.dbManager = dbManager
		self.cloudAuthenticator = cloudAuthenticator
		self.signInStatusManager = signInStatusManager
		self.missingLoginCheck = missingLoginCheck
		self.vaultAccountManager = vaultAccountManager
		self.cachedLoginInfo = cachedLoginInfo
		self.fetchLoginInfo = fetchLoginInfo
		self.s3CredentialManager = s3CredentialManager
		self.sftpCredentialManager = sftpCredentialManager
		self.smbCredentialManager = smbCredentialManager
		self.webDAVCredentialManager = webDAVCredentialManager
		self.microsoftGraphAccountManager = microsoftGraphAccountManager
		self.microsoftGraphUsername = microsoftGraphUsername
		setupBinding()
	}

	var removeButtonTitle: String {
		LocalizedString.getValue("common.button.signOut")
	}

	func removeAlert(unsentFiles: UnsentFiles) -> ListViewModelAlertContent {
		return ListViewModelAlertContent(title: LocalizedString.getValue("accountList.signOut.alert.title"),
		                                 message: unsentFiles.removalMessage(forKey: "accountList.signOut.alert.message"))
	}

	func countUnsentFiles(ofRowWithUID uid: String) async -> UnsentFiles {
		do {
			return try await fileProviderConnector.countUnsentFiles(inVaultsWithUIDs: vaultAccountManager.getVaultUIDs(forAccountUID: uid))
		} catch {
			DDLogError("Reading the vaults of account \(uid) failed with error: \(error)")
			return .unknown
		}
	}

	private(set) var accounts = [AccountCellContent]()
	private(set) var accountInfos = [AccountInfo]()
	var rowUIDs: [String] {
		accountInfos.map { $0.accountUID }
	}

	var title: String {
		cloudProviderType.localizedString()
	}

	var signOutErrorPublisher: AnyPublisher<Error, Never> {
		signOutErrorSubject.eraseToAnyPublisher()
	}

	/// Keeps a row, and with it what was fetched online, if its stored account is still the same.
	/// - Returns: Whether the rows changed. The first successful read always counts as a change, so that an empty list is published too.
	@discardableResult
	func refreshItems() throws -> Bool {
		let refreshedAccountInfos = try dbManager.getAllAccounts(for: cloudProviderType).filter { !signingOutAccountUIDs.contains($0.accountUID) }
		let refreshedContents = try refreshedAccountInfos.map { accountInfo in
			do {
				return try withSignInWarning(createAccountCellContent(from: accountInfo), for: accountInfo)
			} catch CloudProviderAccountError.credentialMissing {
				DDLogError("The credential of account \(accountInfo.accountUID) is missing in the keychain")
				return AccountCellContent(mainLabelText: LocalizedString.getValue("accountList.missingCredential"), detailLabelText: nil, isMissingCredential: true)
			} catch {
				DDLogError("Error creating account cell content for \(accountInfo.accountUID): \(error)")
				throw error
			}
		}
		let shownContents = Dictionary(uniqueKeysWithValues: zip(accountInfos.map { $0.accountUID }, accounts))
		let refreshedAccounts = zip(refreshedAccountInfos, refreshedContents).map { accountInfo, refreshedContent in
			guard let shownContent = shownContents[accountInfo.accountUID], shownContent.hasSameLabels(as: refreshedContent) || storedContents?[accountInfo.accountUID]?.hasSameLabels(as: refreshedContent) == true else {
				return refreshedContent
			}
			return shownContent.warningText == refreshedContent.warningText ? shownContent : shownContent.withWarningText(refreshedContent.warningText, isServerKeyChanged: refreshedContent.isServerKeyChanged)
		}
		let rowsChanged = storedContents == nil || !refreshedAccounts.elementsEqual(accounts, by: ===)
		storedContents = Dictionary(uniqueKeysWithValues: zip(refreshedAccountInfos.map { $0.accountUID }, refreshedContents))
		accountInfos = refreshedAccountInfos
		accounts = refreshedAccounts
		return rowsChanged
	}

	func refreshOAuthItems() async throws {
		try await refreshAccounts { accountInfo in
			let loginInfo = try await self.fetchLoginInfo(self.cloudProviderType, accountInfo.accountUID)
			return AccountCellContent(mainLabelText: loginInfo.username, detailLabelText: loginInfo.teamName)
		}
	}

	func refreshMicrosoftGraphItems() async throws {
		try await refreshAccounts { accountInfo in
			let account = try self.microsoftGraphAccountManager.getAccount(for: accountInfo.accountUID)
			return try await self.createAccountCellContent(for: account)
		}
	}

	/// Fetches each row in its own task, so a failed row keeps its previous content without hiding the fetched ones. Publishes the rows if one changed, and throws the first error afterwards.
	private func refreshAccounts(with fetchAccount: @escaping (AccountInfo) async throws -> AccountCellContent) async throws {
		let previousStoredContents = storedContents
		let tasks = accountInfos.map { accountInfo in
			(accountInfo.accountUID, Task { try await fetchAccount(accountInfo) })
		}
		var fetchedAccounts = [String: AccountCellContent]()
		var firstError: Error?
		for (accountUID, task) in tasks {
			do {
				fetchedAccounts[accountUID] = try await task.value
			} catch {
				firstError = firstError ?? error
			}
		}
		let refreshedAccounts = zip(accountInfos, accounts).map { accountInfo, account in
			// If the stored account has changed since, for example by signing in again, what was fetched for it is outdated.
			guard let fetchedAccount = fetchedAccounts[accountInfo.accountUID], let storedContent = storedContents?[accountInfo.accountUID], previousStoredContents?[accountInfo.accountUID]?.hasSameLabels(as: storedContent) == true else {
				return account
			}
			return withSignInWarning(fetchedAccount, for: accountInfo)
		}
		if !refreshedAccounts.elementsEqual(accounts, by: { $0.hasSameContent(as: $1) }) {
			accounts = refreshedAccounts
			databaseChangedPublisher.send(.success(accounts))
		}
		if let firstError = firstError {
			throw firstError
		}
	}

	private func withSignInWarning(_ accountCellContent: AccountCellContent, for accountInfo: AccountInfo) -> AccountCellContent {
		if signInStatusManager.isServerKeyChanged(forAccountUID: accountInfo.accountUID) {
			return accountCellContent.withWarningText(LocalizedString.getValue("vaultList.cell.serverKeyChanged"), isServerKeyChanged: true)
		}
		guard missingLoginCheck.isLoginMissing(for: accountInfo.cloudProviderAccount) || signInStatusManager.isSignInRequired(forAccountUID: accountInfo.accountUID) else {
			return accountCellContent
		}
		return accountCellContent.withWarningText(accountInfo.cloudProviderType.signInRequiredWarningText)
	}

	func createAccountCellContent(from accountInfo: AccountInfo) throws -> AccountCellContent {
		switch cloudProviderType {
		case .box, .dropbox, .googleDrive, .pCloud:
			return createCachedAccountCellContent(for: accountInfo)
		case .localFileSystem:
			throw AccountListError.unsupportedCloudProviderType
		case .microsoftGraph:
			let account = try microsoftGraphAccountManager.getAccount(for: accountInfo.accountUID)
			do {
				return try createAccountCellContentPlaceholder(for: account)
			} catch {
				DDLogError("Reading the Microsoft login of account \(account.accountUID) failed with error: \(error)")
				return AccountCellContent(mainLabelText: "(…)", detailLabelText: placeholderDetailLabelText(for: account))
			}
		case .s3:
			return try createAccountCellContent(for: accountInfo, getCredential: s3CredentialManager.getCredential) {
				try createAccountCellContent(for: $0, displayName: s3CredentialManager.getDisplayName(for: $0))
			}
		case .sftp:
			return try createAccountCellContent(for: accountInfo, getCredential: sftpCredentialManager.getCredential) { createAccountCellContent(for: $0) }
		case .smb:
			return try createAccountCellContent(for: accountInfo, getCredential: smbCredentialManager.getCredential) { createAccountCellContent(for: $0) }
		case .webDAV:
			return try createAccountCellContent(for: accountInfo, getCredential: webDAVCredentialManager.getCredential) { createAccountCellContent(for: $0) }
		}
	}

	private func createAccountCellContent<Credential>(for accountInfo: AccountInfo, getCredential: (String) throws -> Credential?, makeContent: (Credential) throws -> AccountCellContent) throws -> AccountCellContent {
		let credential: Credential?
		do {
			credential = try getCredential(accountInfo.accountUID)
		} catch {
			DDLogError("Reading the credential of account \(accountInfo.accountUID) failed with error: \(error)")
			return createAccountCellContentPlaceholder()
		}
		guard let credential else {
			throw CloudProviderAccountError.credentialMissing
		}
		return try makeContent(credential)
	}

	private func createAccountCellContentPlaceholder() -> AccountCellContent {
		return AccountCellContent(mainLabelText: "(…)", detailLabelText: nil)
	}

	private func createCachedAccountCellContent(for accountInfo: AccountInfo) -> AccountCellContent {
		do {
			guard let loginInfo = try cachedLoginInfo(cloudProviderType, accountInfo.accountUID) else {
				return createAccountCellContentPlaceholder()
			}
			return AccountCellContent(mainLabelText: loginInfo.username, detailLabelText: loginInfo.teamName)
		} catch {
			DDLogError("Reading the cached login info of account \(accountInfo.accountUID) failed with error: \(error)")
			return createAccountCellContentPlaceholder()
		}
	}

	/// Throws if the username of a stored login can't be read, so that a failed online refresh keeps the row.
	func createAccountCellContentPlaceholder(for account: MicrosoftGraphAccount) throws -> AccountCellContent {
		let detailLabelText = placeholderDetailLabelText(for: account)
		do {
			return try AccountCellContent(mainLabelText: microsoftGraphUsername(account.credentialID), detailLabelText: detailLabelText)
		} catch CloudProviderAccountError.credentialMissing {
			DDLogError("The Microsoft login of account \(account.accountUID) is missing")
			return AccountCellContent(mainLabelText: "(…)", detailLabelText: detailLabelText)
		}
	}

	private func placeholderDetailLabelText(for account: MicrosoftGraphAccount) -> String? {
		var detailLabelTextComponents: [String] = []
		if let siteURL = account.siteURL?.absoluteString.replacingOccurrences(of: "https://", with: "") {
			detailLabelTextComponents.append(siteURL)
		}
		if account.driveID != nil {
			detailLabelTextComponents.append("(…)")
		}
		return detailLabelTextComponents.isEmpty ? nil : detailLabelTextComponents.joined(separator: " • ")
	}

	func createAccountCellContent(for account: MicrosoftGraphAccount) async throws -> AccountCellContent {
		guard let driveID = account.driveID else {
			return try createAccountCellContentPlaceholder(for: account)
		}
		let username = try microsoftGraphUsername(account.credentialID)
		let credential = try MicrosoftGraphCredential(identifier: account.credentialID, type: account.type, setup: CloudAccessSetups.microsoftGraph())
		let drive = try await MicrosoftGraphDiscovery(credential: credential).fetchDrive(for: driveID)
		var detailLabelTextComponents: [String] = []
		if let siteURL = account.siteURL?.absoluteString.replacingOccurrences(of: "https://", with: "") {
			detailLabelTextComponents.append(siteURL)
		}
		detailLabelTextComponents.append("\(drive.name ?? "<unknown-drive-name>")")
		let detailLabelText = detailLabelTextComponents.joined(separator: " • ")
		return AccountCellContent(mainLabelText: username, detailLabelText: detailLabelText)
	}

	func createAccountCellContent(for credential: WebDAVCredential) -> AccountCellContent {
		let detailLabelText: String
		let path = credential.baseURL.path
		if !path.isEmpty, path != "/" {
			detailLabelText = "\(credential.username) • \(path)"
		} else {
			detailLabelText = credential.username
		}
		return AccountCellContent(mainLabelText: serverLabelText(for: credential.baseURL), detailLabelText: detailLabelText)
	}

	private func serverLabelText(for url: URL) -> String {
		guard let host = url.host, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
			return "<unknown-host>"
		}
		components.removeDefaultPort()
		var hostAndPort = host.contains(":") ? "[\(host)]" : host
		if let port = components.port {
			hostAndPort += ":\(port)"
		}
		let scheme = url.scheme?.lowercased() ?? "https"
		return scheme == "https" ? hostAndPort : "\(scheme)://\(hostAndPort)"
	}

	func createAccountCellContent(for credential: S3Credential, displayName: String?) -> AccountCellContent {
		let detailLabelText = "\(serverLabelText(for: credential.url)) • \(credential.bucket)"
		return AccountCellContent(mainLabelText: displayName ?? "<unknown-display-name>", detailLabelText: detailLabelText)
	}

	func createAccountCellContent(for credential: SFTPCredential) -> AccountCellContent {
		let detailLabelText = credential.basePath.map { "\(credential.username) • \($0.path)" } ?? credential.username
		return AccountCellContent(mainLabelText: ServerEndpoint.address(host: credential.host, port: credential.port, defaultPort: SFTPLogin.defaultPort), detailLabelText: detailLabelText)
	}

	func createAccountCellContent(for credential: SMBCredential) -> AccountCellContent {
		return AccountCellContent(mainLabelText: ServerEndpoint.address(host: credential.host, port: credential.port, defaultPort: SMBLogin.defaultPort), detailLabelText: "\(credential.qualifiedUsername) • \(credential.share)")
	}

	func moveRow(at sourceIndex: Int, to destinationIndex: Int) throws {
		let movedAccountCell = accounts.remove(at: sourceIndex)
		let movedAccountInfo = accountInfos.remove(at: sourceIndex)
		accounts.insert(movedAccountCell, at: destinationIndex)
		accountInfos.insert(movedAccountInfo, at: destinationIndex)
		try updateAccountListPositions()
		databaseChangedPublisher.send(.success(accounts))
	}

	func removeRow(at index: Int, acceptedLoss: UnsentFiles) throws {
		_ = accounts.remove(at: index)
		let removedAccountInfo = accountInfos.remove(at: index)
		signingOutAccountUIDs.insert(removedAccountInfo.accountUID)
		Task {
			do {
				let accountWasRemoved = try await cloudAuthenticator.deauthenticate(account: removedAccountInfo.cloudProviderAccount, acceptedLoss: acceptedLoss)
				signingOutAccountUIDs.remove(removedAccountInfo.accountUID)
				if !accountWasRemoved {
					reloadRows()
				}
			} catch {
				DDLogError("Signing out of account \(removedAccountInfo.accountUID) failed with error: \(error)")
				signingOutAccountUIDs.remove(removedAccountInfo.accountUID)
				reloadRows()
				signOutErrorSubject.send(error)
			}
		}
	}

	/// The table removes a signed-out row itself, so publishing the rows without a change would show its message for an empty list a second time.
	private func reloadRows() {
		let rowsChanged: Bool
		do {
			rowsChanged = try refreshItems()
		} catch {
			DDLogError("RefreshItems failed with error: \(error)")
			databaseChangedPublisher.send(.failure(error))
			return
		}
		if rowsChanged {
			databaseChangedPublisher.send(.success(accounts))
		}
		if rowsChanged || onlineRefreshFailed {
			refreshRowsOnline()
		}
	}

	private func refreshRowsOnline() {
		let refreshOnlineItems: () async throws -> Void
		switch cloudProviderType {
		case .box, .dropbox, .pCloud:
			refreshOnlineItems = refreshOAuthItems
		case .microsoftGraph:
			refreshOnlineItems = refreshMicrosoftGraphItems
		default:
			return
		}
		onlineRefreshFailed = false
		Task {
			do {
				try await refreshOnlineItems()
			} catch {
				onlineRefreshFailed = true
				databaseChangedPublisher.send(.failure(error))
			}
		}
	}

	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never> {
		observation = dbManager.observeCloudProviderAccounts(onError: { [weak self] error in
			DDLogError("Observe vault accounts failed with error: \(error)")
			self?.databaseChangedPublisher.send(.failure(error))
		}, onChange: { [weak self] _ in
			self?.reloadRows()
		})
		return databaseChangedPublisher.eraseToAnyPublisher()
	}

	private func updateAccountListPositions() throws {
		for i in accountInfos.indices {
			accountInfos[i].listPosition = i
		}
		let updatedAccountListPositions = accountInfos.map { $0.accountListPosition }
		try dbManager.updateAccountListPositions(updatedAccountListPositions)
	}

	private func setupBinding() {
		switch cloudProviderType {
		case .webDAV:
			webDAVCredentialManager.didUpdate.sink { [weak self] in
				self?.reloadRows()
			}.store(in: &subscribers)
		case .sftp:
			sftpCredentialManager.didUpdate.sink { [weak self] in
				self?.reloadRows()
			}.store(in: &subscribers)
		case .smb:
			smbCredentialManager.didUpdate.sink { [weak self] in
				self?.reloadRows()
			}.store(in: &subscribers)
		case .s3:
			NotificationCenter.default.publisher(for: .s3CredentialDidSave).sink { [weak self] _ in
				self?.reloadRows()
			}.store(in: &subscribers)
		default:
			break
		}
		NotificationCenter.default.publisher(for: .accountAccessWasDenied).merge(with: NotificationCenter.default.publisher(for: .accountAccessDidRecover)).sink { [weak self] notification in
			guard let self, self.accountInfos.contains(where: { $0.accountUID == notification.object as? String }) else {
				return
			}
			self.reloadRows()
		}.store(in: &subscribers)
		// The File Provider extension can have marked an account, or removed its mark, in the meantime.
		NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification).sink { [weak self] _ in
			self?.reloadRows()
		}.store(in: &subscribers)
	}
}

enum AccountListError: Error {
	case unsupportedCloudProviderType
}
