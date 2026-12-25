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
import CryptomatorCommonCore
import Foundation
import GRDB

class AccountListViewModel: AccountListViewModelProtocol {
	let headerTitle = LocalizedString.getValue("accountList.header.title")
	let emptyListMessage = LocalizedString.getValue("accountList.emptyList.message")
	let removeAlert = ListViewModelAlertContent(title: LocalizedString.getValue("accountList.signOut.alert.title"),
	                                            message: LocalizedString.getValue("accountList.signOut.alert.message"),
	                                            confirmButtonText: LocalizedString.getValue("common.button.signOut"))
	let cloudProviderType: CloudProviderType
	private let dbManager: DatabaseManager
	private let cloudAuthenticator: CloudAuthenticator
	private let signInStatusManager: CloudAccountSignInStatusManager
	private var observation: DatabaseCancellable?
	private lazy var databaseChangedPublisher = CurrentValueSubject<Result<[TableViewCellViewModel], Error>, Never>(.success([]))
	private let signOutErrorSubject = PassthroughSubject<Error, Never>()
	private let cachedLoginInfo: (CloudProviderType, String) throws -> OAuthLoginInfo?
	private let fetchLoginInfo: (CloudProviderType, String) async throws -> OAuthLoginInfo
	private let s3CredentialManager: S3CredentialManagerType
	private let webDAVCredentialManager: WebDAVCredentialManaging
	private var removedRow = false
	private var signingOutAccountUIDs = Set<String>()
	private var subscribers = Set<AnyCancellable>()

	init(with cloudProviderType: CloudProviderType,
	     dbManager: DatabaseManager = DatabaseManager.shared,
	     cloudAuthenticator: CloudAuthenticator = CloudAuthenticator(accountManager: CloudProviderAccountDBManager.shared),
	     signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	     cachedLoginInfo: @escaping (CloudProviderType, String) throws -> OAuthLoginInfo? = OAuthLogins.cachedLoginInfo(for:accountUID:),
	     fetchLoginInfo: @escaping (CloudProviderType, String) async throws -> OAuthLoginInfo = OAuthLogins.fetchLoginInfo(for:accountUID:),
	     s3CredentialManager: S3CredentialManagerType = S3CredentialManager.shared,
	     webDAVCredentialManager: WebDAVCredentialManaging = WebDAVCredentialManager.shared) {
		self.cloudProviderType = cloudProviderType
		self.dbManager = dbManager
		self.cloudAuthenticator = cloudAuthenticator
		self.signInStatusManager = signInStatusManager
		self.cachedLoginInfo = cachedLoginInfo
		self.fetchLoginInfo = fetchLoginInfo
		self.s3CredentialManager = s3CredentialManager
		self.webDAVCredentialManager = webDAVCredentialManager
		setupBinding()
	}

	private(set) var accounts = [AccountCellContent]()
	private(set) var accountInfos = [AccountInfo]()
	var title: String {
		cloudProviderType.localizedString()
	}

	var signOutErrorPublisher: AnyPublisher<Error, Never> {
		signOutErrorSubject.eraseToAnyPublisher()
	}

	func refreshItems() throws {
		let refreshedAccountInfos = try dbManager.getAllAccounts(for: cloudProviderType).filter { !signingOutAccountUIDs.contains($0.accountUID) }
		accounts = try refreshedAccountInfos.map { accountInfo in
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
		accountInfos = refreshedAccountInfos
	}

	func refreshOAuthItems() async throws {
		try await refreshAccounts { accountInfo in
			let loginInfo = try await self.fetchLoginInfo(self.cloudProviderType, accountInfo.accountUID)
			return AccountCellContent(mainLabelText: loginInfo.username, detailLabelText: loginInfo.teamName)
		}
	}

	func refreshMicrosoftGraphItems() async throws {
		try await refreshAccounts { accountInfo in
			let account = try MicrosoftGraphAccountDBManager.shared.getAccount(for: accountInfo.accountUID)
			return try await self.createAccountCellContent(for: account)
		}
	}

	/// Fetches each row in its own task, so a failed row keeps its previous content without hiding the fetched ones. Throws the first error afterwards.
	private func refreshAccounts(with fetchAccount: @escaping (AccountInfo) async throws -> AccountCellContent) async throws {
		let tasks = accountInfos.map { accountInfo in
			(accountInfo.accountUID, Task { try await self.withSignInWarning(fetchAccount(accountInfo), for: accountInfo) })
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
		accounts = zip(accountInfos, accounts).map { accountInfo, account in
			fetchedAccounts[accountInfo.accountUID] ?? account
		}
		if let firstError = firstError {
			throw firstError
		}
	}

	private func withSignInWarning(_ accountCellContent: AccountCellContent, for accountInfo: AccountInfo) -> AccountCellContent {
		guard signInStatusManager.isSignInRequired(forAccountUID: accountInfo.accountUID) else {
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
			let account = try MicrosoftGraphAccountDBManager.shared.getAccount(for: accountInfo.accountUID)
			return try createAccountCellContentPlaceholder(for: account)
		case .s3:
			let credential: S3Credential?
			do {
				credential = try s3CredentialManager.getCredential(with: accountInfo.accountUID)
			} catch {
				DDLogError("Reading the credential of account \(accountInfo.accountUID) failed with error: \(error)")
				return createAccountCellContentPlaceholder()
			}
			guard let credential else {
				throw CloudProviderAccountError.credentialMissing
			}
			let displayName = try s3CredentialManager.getDisplayName(for: credential)
			return createAccountCellContent(for: credential, displayName: displayName)
		case .webDAV:
			let credential: WebDAVCredential?
			do {
				credential = try webDAVCredentialManager.getCredentialFromKeychain(with: accountInfo.accountUID)
			} catch {
				DDLogError("Reading the credential of account \(accountInfo.accountUID) failed with error: \(error)")
				return createAccountCellContentPlaceholder()
			}
			guard let credential else {
				throw CloudProviderAccountError.credentialMissing
			}
			return createAccountCellContent(for: credential)
		}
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

	func createAccountCellContentPlaceholder(for account: MicrosoftGraphAccount) throws -> AccountCellContent {
		let credential = try MicrosoftGraphCredential(identifier: account.credentialID, type: account.type, setup: CloudAccessSetups.microsoftGraph())
		let username = try credential.getUsername()
		var detailLabelTextComponents: [String] = []
		if let siteURL = account.siteURL?.absoluteString.replacingOccurrences(of: "https://", with: "") {
			detailLabelTextComponents.append(siteURL)
		}
		if account.driveID != nil {
			detailLabelTextComponents.append("(…)")
		}
		let detailLabelText = detailLabelTextComponents.joined(separator: " • ")
		return AccountCellContent(mainLabelText: username, detailLabelText: detailLabelText)
	}

	func createAccountCellContent(for account: MicrosoftGraphAccount) async throws -> AccountCellContent {
		guard let driveID = account.driveID else {
			return try createAccountCellContentPlaceholder(for: account)
		}
		let credential = try MicrosoftGraphCredential(identifier: account.credentialID, type: account.type, setup: CloudAccessSetups.microsoftGraph())
		let username = try credential.getUsername()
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

	func moveRow(at sourceIndex: Int, to destinationIndex: Int) throws {
		let movedAccountCell = accounts.remove(at: sourceIndex)
		let movedAccountInfo = accountInfos.remove(at: sourceIndex)
		accounts.insert(movedAccountCell, at: destinationIndex)
		accountInfos.insert(movedAccountInfo, at: destinationIndex)
		try updateAccountListPositions()
		databaseChangedPublisher.send(.success(accounts))
	}

	func removeRow(at index: Int) throws {
		removedRow = true
		_ = accounts.remove(at: index)
		let removedAccountInfo = accountInfos.remove(at: index)
		signingOutAccountUIDs.insert(removedAccountInfo.accountUID)
		Task {
			do {
				let accountWasRemoved = try await cloudAuthenticator.deauthenticate(account: removedAccountInfo.cloudProviderAccount)
				signingOutAccountUIDs.remove(removedAccountInfo.accountUID)
				if !accountWasRemoved {
					restoreRows()
				}
			} catch {
				DDLogError("Signing out of account \(removedAccountInfo.accountUID) failed with error: \(error)")
				signingOutAccountUIDs.remove(removedAccountInfo.accountUID)
				restoreRows()
				signOutErrorSubject.send(error)
			}
		}
	}

	private func restoreRows() {
		removedRow = false
		do {
			try refreshItems()
			databaseChangedPublisher.send(.success(accounts))
		} catch {
			DDLogError("RefreshItems failed with error: \(error)")
			databaseChangedPublisher.send(.failure(error))
		}
	}

	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never> {
		observation = dbManager.observeCloudProviderAccounts(onError: { [weak self] error in
			DDLogError("Observe vault accounts failed with error: \(error)")
			self?.databaseChangedPublisher.send(.failure(error))
		}, onChange: { [weak self] _ in
			guard let self else {
				return
			}
			defer {
				self.removedRow = false
			}
			do {
				try self.refreshItems()
				if !self.removedRow {
					self.databaseChangedPublisher.send(.success(self.accounts))
				}
			} catch {
				DDLogError("RefreshItems failed with error: \(error)")
				self.databaseChangedPublisher.send(.failure(error))
				return
			}
			guard !self.removedRow else {
				return
			}
			guard !self.accounts.isEmpty else {
				// Only query the cloud provider online for the additional info if there are actually accounts to query.
				// Also fixes the problem that an empty account list is sent a second time via the `databaseChangedPublisher`.
				return
			}
			let refreshOnlineItems: () async throws -> Void
			switch self.cloudProviderType {
			case .box, .dropbox, .pCloud:
				refreshOnlineItems = self.refreshOAuthItems
			case .microsoftGraph:
				refreshOnlineItems = self.refreshMicrosoftGraphItems
			default:
				return
			}
			Task {
				do {
					try await refreshOnlineItems()
					self.databaseChangedPublisher.send(.success(self.accounts))
				} catch {
					self.databaseChangedPublisher.send(.success(self.accounts))
					self.databaseChangedPublisher.send(.failure(error))
				}
			}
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
				self?.handleKeychainUpdate()
			}.store(in: &subscribers)
		case .s3:
			NotificationCenter.default.publisher(for: .s3CredentialDidSave).sink { [weak self] _ in
				self?.handleKeychainUpdate()
			}.store(in: &subscribers)
		default:
			break
		}
		NotificationCenter.default.publisher(for: .accountAccessDidRecover).sink { [weak self] notification in
			guard let self, let accountUID = notification.object as? String else {
				return
			}
			self.handleAccountAccessRecovery(of: accountUID)
		}.store(in: &subscribers)
	}

	private func handleKeychainUpdate() {
		guard !removedRow else { return }
		do {
			try refreshItems()
			databaseChangedPublisher.send(.success(accounts))
		} catch {
			DDLogError("handleKeychainUpdate - refreshItems failed with error: \(error)")
			databaseChangedPublisher.send(.failure(error))
		}
	}

	private func handleAccountAccessRecovery(of accountUID: String) {
		guard !removedRow, let index = accountInfos.firstIndex(where: { $0.accountUID == accountUID }) else {
			return
		}
		accounts[index] = withSignInWarning(accounts[index].withWarningText(nil), for: accountInfos[index])
		databaseChangedPublisher.send(.success(accounts))
	}
}

enum AccountListError: Error {
	case unsupportedCloudProviderType
}
