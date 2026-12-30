//
//  CloudAuthenticatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 16.10.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import Dependencies
import FileProvider
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class CloudAuthenticatorTests: XCTestCase {
	private let account = CloudProviderAccount(accountUID: "account-1", cloudProviderType: .localFileSystem(type: .custom))
	private var accountManagerMock: CloudProviderAccountManagerMock!
	private var vaultManagerMock: VaultManagerMock!
	private var authenticator: CloudAuthenticator!
	private var vaultAccountManagerMock: VaultAccountManagerMock!
	private var removedAccountUIDs = [String]()

	override func setUp() async throws {
		try await super.setUp()
		accountManagerMock = CloudProviderAccountManagerMock()
		vaultManagerMock = VaultManagerMock()
		vaultAccountManagerMock = VaultAccountManagerMock(accounts: [
			VaultAccount(vaultUID: "vault-1", delegateAccountUID: "account-1", vaultPath: CloudPath("/Vault1"), vaultName: "Vault1"),
			VaultAccount(vaultUID: "vault-2", delegateAccountUID: "account-2", vaultPath: CloudPath("/Vault2"), vaultName: "Vault2"),
			VaultAccount(vaultUID: "vault-3", delegateAccountUID: "account-1", vaultPath: CloudPath("/Vault3"), vaultName: "Vault3")
		])
		authenticator = CloudAuthenticator(accountManager: accountManagerMock, vaultManager: vaultManagerMock, vaultAccountManager: vaultAccountManagerMock)
	}

	func testSwipingAwayLoginSheetCancelsLogin() async throws {
		let viewController = UIViewController()
		let window = try showInWindow(viewController)
		defer {
			window.isHidden = true
		}
		for cloudProviderType in [CloudProviderType.s3(type: .custom), .sftp, .smb, .webDAV(type: .custom), .microsoftGraph(type: .sharePoint)] {
			let login = Task { try await authenticator.authenticate(cloudProviderType, from: viewController) }
			try await waitForPresentedViewController(of: viewController)

			try swipeAway(XCTUnwrap(viewController.presentedViewController))

			await XCTAssertThrowsAsyncError(try await login.value) { error in
				XCTAssertEqual(.userCancelled, (error as? CocoaError)?.code, "\(cloudProviderType)")
			}
			try await waitUntil { viewController.presentedViewController == nil }
		}
	}

	func testDeauthenticateRemovesVaultsOfAccountBeforeAccount() async throws {
		var removedUIDs = [String]()
		vaultManagerMock.removeVaultsWithUIDsClosure = { vaultUIDs in
			removedUIDs.append(contentsOf: vaultUIDs)
		}
		accountManagerMock.removeAccountClosure = { accountUID in
			removedUIDs.append(accountUID)
		}

		let accountWasRemoved = try await authenticator.deauthenticate(account: account, acceptedLoss: .unknown)

		XCTAssertEqual(["vault-1", "vault-3", "account-1"], removedUIDs)
		XCTAssertTrue(accountWasRemoved)
	}

	func testDeauthenticateThrowsWhenVaultRemovalFails() async throws {
		vaultManagerMock.removeVaultsWithUIDsClosure = { _ in
			throw MockError.notMocked
		}
		var accountRemoved = false
		accountManagerMock.removeAccountClosure = { _ in
			accountRemoved = true
		}

		await XCTAssertThrowsAsyncError(try await authenticator.deauthenticate(account: account, acceptedLoss: .unknown)) { error in
			XCTAssertEqual(.signOutCleanupFailed, error as? CloudAuthenticatorError)
		}
		XCTAssertTrue(vaultManagerMock.removeVaultsWithUIDsCalled)
		XCTAssertFalse(accountRemoved)
	}

	func testDeauthenticateThrowsWhenAccountRemovalFails() async throws {
		accountManagerMock.removeAccountClosure = { _ in
			throw MockError.notMocked
		}

		await XCTAssertThrowsAsyncError(try await authenticator.deauthenticate(account: account, acceptedLoss: .unknown)) { error in
			XCTAssertEqual(.signOutCleanupFailed, error as? CloudAuthenticatorError)
		}
		XCTAssertTrue(vaultManagerMock.removeVaultsWithUIDsCalled)
	}

	func testDeauthenticateKeepsAccountWhenLocalDeletionFails() async throws {
		for cloudProviderType in [CloudProviderType.box, .dropbox] {
			let authenticator = makeAuthenticator(deauthenticateError: MockError.notMocked, hasStoredLogin: { true })
			await XCTAssertThrowsAsyncError(try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType), acceptedLoss: .unknown)) { error in
				XCTAssertEqual(.notMocked, error as? MockError)
			}
		}
		XCTAssert(removedAccountUIDs.isEmpty)
	}

	func testDeauthenticateRemovesAccountWhenRevocationFails() async throws {
		for cloudProviderType in [CloudProviderType.box, .dropbox] {
			removedAccountUIDs = []
			let authenticator = makeAuthenticator(deauthenticateError: MockError.notMocked, hasStoredLogin: { false })
			let accountWasRemoved = try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType), acceptedLoss: .unknown)
			XCTAssertEqual(["account-1"], removedAccountUIDs, "\(cloudProviderType)")
			XCTAssertTrue(accountWasRemoved, "\(cloudProviderType)")
		}
	}

	func testDeauthenticateKeepsBoxAccountWhenStoredLoginCheckFails() async throws {
		let authenticator = makeAuthenticator(deauthenticateError: MockError.notMocked, hasStoredLogin: { throw CancellationError() })
		await XCTAssertThrowsAsyncError(try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .box), acceptedLoss: .unknown)) { error in
			XCTAssertEqual(.notMocked, error as? MockError)
		}
		XCTAssert(removedAccountUIDs.isEmpty)
	}

	func testDeauthenticateKeepsAccountWithoutRevocationOnAnyError() async throws {
		for cloudProviderType in [CloudProviderType.googleDrive, .pCloud] {
			let authenticator = makeAuthenticator(deauthenticateError: MockError.notMocked, hasStoredLogin: { false })
			await XCTAssertThrowsAsyncError(try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType), acceptedLoss: .unknown)) { error in
				XCTAssertEqual(.notMocked, error as? MockError)
			}
		}
		XCTAssert(removedAccountUIDs.isEmpty)
	}

	func testDeauthenticateKeepsAccountWhenNewLoginWasStored() async throws {
		let authenticator = makeAuthenticator(deauthenticateError: nil, hasStoredLogin: { true })
		let accountWasRemoved = try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .dropbox), acceptedLoss: .unknown)
		XCTAssert(removedAccountUIDs.isEmpty)
		XCTAssertFalse(vaultManagerMock.removeVaultsWithUIDsCalled)
		XCTAssertFalse(accountWasRemoved)
	}

	func testDeauthenticateKeepsAccountWhenNewLoginWasStoredWhileRemovingVaults() async throws {
		var newLoginWasStored = false
		vaultManagerMock.removeVaultsWithUIDsClosure = { _ in
			newLoginWasStored = true
		}
		let authenticator = makeAuthenticator(deauthenticateError: nil, hasStoredLogin: { newLoginWasStored })
		let accountWasRemoved = try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .dropbox), acceptedLoss: .unknown)
		XCTAssertEqual([["vault-1", "vault-3"]], vaultManagerMock.removeVaultsWithUIDsReceivedInvocations)
		XCTAssert(removedAccountUIDs.isEmpty)
		XCTAssertFalse(accountWasRemoved)
	}

	func testDeauthenticateThrowsWhenNewLoginCheckFailsAfterRemovingVaults() async throws {
		var vaultsRemoved = false
		vaultManagerMock.removeVaultsWithUIDsClosure = { _ in
			vaultsRemoved = true
		}
		let authenticator = makeAuthenticator(deauthenticateError: nil, hasStoredLogin: {
			guard !vaultsRemoved else {
				throw MockError.notMocked
			}
			return false
		})
		await XCTAssertThrowsAsyncError(try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .dropbox), acceptedLoss: .unknown)) { error in
			XCTAssertEqual(.notMocked, error as? MockError)
		}
		XCTAssert(vaultsRemoved)
		XCTAssert(removedAccountUIDs.isEmpty)
	}

	func testDeauthenticateMicrosoftGraphKeepsSharedLogin() async throws {
		for (isShared, expectedCredentialIDs) in [(false, ["credential"]), (true, [])] {
			var deauthenticatedCredentialIDs = [String]()
			let accountWasRemoved = try await deauthenticateMicrosoftGraph(isShared: isShared) { deauthenticatedCredentialIDs.append($0) }
			XCTAssertEqual(expectedCredentialIDs, deauthenticatedCredentialIDs, "Shared: \(isShared)")
			XCTAssertTrue(accountWasRemoved, "Shared: \(isShared)")
		}
		XCTAssertEqual(["account-1", "account-1"], removedAccountUIDs)
	}

	func testDeauthenticateMicrosoftGraphKeepsAccountWhenLoginRemovalFails() async throws {
		await XCTAssertThrowsAsyncError(try await deauthenticateMicrosoftGraph(isShared: false) { _ in throw MockError.notMocked }) { error in
			XCTAssertEqual(.notMocked, error as? MockError)
		}
		XCTAssertFalse(vaultManagerMock.removeVaultsWithUIDsCalled)
		XCTAssert(removedAccountUIDs.isEmpty)
	}

	private func deauthenticateMicrosoftGraph(isShared: Bool, deauthenticateLogin: @escaping @MainActor (String) throws -> Void) async throws -> Bool {
		accountManagerMock.removeAccountClosure = { [weak self] accountUID in
			self?.removedAccountUIDs.append(accountUID)
		}
		let microsoftGraphAccountManagerMock = MicrosoftGraphAccountManagerMock(accounts: [
			MicrosoftGraphAccount(accountUID: "account-1", credentialID: "credential", type: .oneDrive),
			MicrosoftGraphAccount(accountUID: "account-2", credentialID: isShared ? "credential" : "other-credential", driveID: "drive", type: .sharePoint)
		])
		let authenticator = CloudAuthenticator(accountManager: accountManagerMock, vaultManager: vaultManagerMock, vaultAccountManager: vaultAccountManagerMock, microsoftGraphAccountManager: microsoftGraphAccountManagerMock, deauthenticateMicrosoftGraphLogin: deauthenticateLogin)
		return try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .microsoftGraph(type: .oneDrive)), acceptedLoss: .unknown)
	}

	/// The same login added again while the vaults are locked then belongs to a new account.
	func testServerSignOutRemovesTheCredentialBeforeItClosesTheConnections() async throws {
		for (cloudProviderType, connectionWorks) in [(CloudProviderType.sftp, true), (.smb, true), (.smb, false)] {
			let vaultLockingMock = VaultLockingMock()
			let connectorMock = FileProviderConnectorMock()
			connectorMock.proxy = connectionWorks ? vaultLockingMock : nil
			let providerManagerMock = CloudProviderUpdatingMock()
			let sftpManagerMock = ServerCredentialManagerMock<SFTPCredential>()
			let smbManagerMock = ServerCredentialManagerMock<SMBCredential>()
			let assertIsOpen: (String) -> Void = { accountUID in
				XCTAssertEqual("account-1", accountUID)
				XCTAssert(vaultLockingMock.forceLockVaultReceivedDomainIdentifiers.isEmpty)
			}
			sftpManagerMock.removeCredentialWithClosure = assertIsOpen
			smbManagerMock.removeCredentialWithClosure = assertIsOpen
			let authenticator = withDependencies {
				$0.fileProviderConnector = connectorMock
			} operation: {
				CloudAuthenticator(accountManager: accountManagerMock, vaultManager: vaultManagerMock, vaultAccountManager: vaultAccountManagerMock, sftpCredentialManager: sftpManagerMock, smbCredentialManager: smbManagerMock, providerManager: providerManagerMock, vaultLockTimeout: .seconds(600))
			}

			let accountWasRemoved = try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType), acceptedLoss: .unknown)

			XCTAssert(accountWasRemoved)
			XCTAssertEqual(connectionWorks ? ["vault-1", "vault-3"] : [], vaultLockingMock.forceLockVaultReceivedDomainIdentifiers.map(\.rawValue))
			XCTAssertEqual(["account-1"], providerManagerMock.providerShouldUpdateWithReceivedInvocations)
			XCTAssertEqual(cloudProviderType == .sftp ? 1 : 0, sftpManagerMock.removeCredentialWithCallsCount)
			XCTAssertEqual(cloudProviderType == .smb ? 1 : 0, smbManagerMock.removeCredentialWithCallsCount)
		}
	}

	/// The account list offers to enter the missing login again while the vaults are still being locked.
	func testServerSignOutKeepsAnAccountThatWasRepairedMeanwhile() async throws {
		for (cloudProviderType, isRepairedDuringLock) in [(CloudProviderType.sftp, true), (.sftp, false), (.smb, true), (.smb, false)] {
			let vaultLockingMock = VaultLockingMock()
			let connectorMock = FileProviderConnectorMock()
			connectorMock.proxy = vaultLockingMock
			let vaultManagerMock = VaultManagerMock()
			let isRepaired = { isRepairedDuringLock ? !vaultLockingMock.forceLockVaultReceivedDomainIdentifiers.isEmpty : vaultManagerMock.removeVaultsWithUIDsCalled }
			let sftpManagerMock = ServerCredentialManagerMock<SFTPCredential>()
			sftpManagerMock.getCredentialWithClosure = { cloudProviderType == .sftp && $0 == "account-1" && isRepaired() ? SFTPCredential(host: "nas.local", username: "user", authentication: .password("pass"), hostKey: SFTPHostKey(data: Data("key".utf8)), identifier: $0) : nil }
			let smbManagerMock = ServerCredentialManagerMock<SMBCredential>()
			smbManagerMock.getCredentialWithClosure = { cloudProviderType == .smb && $0 == "account-1" && isRepaired() ? SMBCredential(host: "nas.local", share: "Files", username: "user", password: "pass", identifier: $0) : nil }
			accountManagerMock.removeAccountClosure = { _ in XCTFail("Removed the repaired account: \(cloudProviderType)") }
			let authenticator = withDependencies {
				$0.fileProviderConnector = connectorMock
			} operation: {
				CloudAuthenticator(accountManager: accountManagerMock, vaultManager: vaultManagerMock, vaultAccountManager: vaultAccountManagerMock, sftpCredentialManager: sftpManagerMock, smbCredentialManager: smbManagerMock, providerManager: CloudProviderUpdatingMock(), vaultLockTimeout: .seconds(600))
			}

			let accountWasRemoved = try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType), acceptedLoss: .unknown)

			XCTAssertFalse(accountWasRemoved, "\(cloudProviderType)")
			XCTAssert(isRepaired())
			XCTAssertEqual(!isRepairedDuringLock, vaultManagerMock.removeVaultsWithUIDsCalled, "\(cloudProviderType)")
		}
	}

	func testSignOutStopsIfMoreFilesWouldBeLostThanAccepted() async {
		for cloudProviderType in [CloudProviderType.box, .dropbox, .googleDrive, .pCloud, .sftp, .smb] {
			for (acceptedLoss, counts) in [(.count(0), [0, 1]), (.count(0), [0, nil]), (.count(1), [0, 1]), (.count(2), [0, 1]), (.unknown, [])] as [(UnsentFiles, [Int?])] {
				let isRemoved = acceptedLoss != .count(0)
				removedAccountUIDs = []
				vaultManagerMock = VaultManagerMock()
				let connectorMock = FileProviderConnectorMock()
				let authenticator = makeAuthenticator(connectorMock: connectorMock, unsentFiles: counts, hasStoredLogin: { false })

				let result = await Task { try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType), acceptedLoss: acceptedLoss) }.result

				let context = "\(cloudProviderType), \(acceptedLoss), \(counts)"
				switch result {
				case let .success(accountWasRemoved):
					XCTAssert(accountWasRemoved && isRemoved, context)
				case let .failure(error):
					XCTAssertFalse(isRemoved, context)
					XCTAssertEqual(.signOutCleanupFailed, error as? CloudAuthenticatorError, context)
				}
				XCTAssertEqual(isRemoved, vaultManagerMock.removeVaultsWithUIDsCalled, context)
				XCTAssertEqual(isRemoved ? ["account-1"] : [], removedAccountUIDs, context)
				XCTAssertEqual(counts.isEmpty ? [] : ["vault-1", "vault-3"], Set(connectorMock.connections.openedDomainIdentifiers(for: .uploadRetryingService).compactMap { $0?.rawValue }), context)
			}
		}
	}

	func testSignOutKeepsAnAccountWhoseLoginReturnsDuringTheCount() async throws {
		let connectorMock = FileProviderConnectorMock()
		let authenticator = makeAuthenticator(connectorMock: connectorMock, unsentFiles: [0, 1], hasStoredLogin: { !connectorMock.connections.openedDomainIdentifiers(for: .uploadRetryingService).isEmpty })

		let accountWasRemoved = try await authenticator.deauthenticate(account: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .dropbox), acceptedLoss: .count(0))

		XCTAssertFalse(accountWasRemoved)
		XCTAssertFalse(vaultManagerMock.removeVaultsWithUIDsCalled)
		XCTAssertEqual([], removedAccountUIDs)
	}

	func testOAuthSignInRestoresAccessToTheSavedAccount() async throws {
		for cloudProviderType in [CloudProviderType.box, .dropbox, .googleDrive, .microsoftGraph(type: .oneDrive), .microsoftGraph(type: .sharePoint), .pCloud] {
			let cloudProviderUpdatingMock = CloudProviderUpdatingMock()
			let signedInAccount = CloudProviderAccount(accountUID: "account-2", cloudProviderType: cloudProviderType)
			let authenticator = SignInStubbingCloudAuthenticator(signInResult: .success(signedInAccount), accountManager: accountManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock)

			let account = try await authenticator.authenticate(cloudProviderType, from: UIViewController())
			XCTAssertEqual(signedInAccount, account, "\(cloudProviderType)")
			XCTAssertEqual(["account-2"], cloudProviderUpdatingMock.providerShouldUpdateWithReceivedInvocations, "\(cloudProviderType)")
		}
	}

	func testCredentialSignInLeavesAccessRestoreToItsEditor() async throws {
		for cloudProviderType in [CloudProviderType.s3(type: .custom), .s3(type: .hetzner), .webDAV(type: .custom)] {
			let cloudProviderUpdatingMock = CloudProviderUpdatingMock()
			let authenticator = SignInStubbingCloudAuthenticator(signInResult: .success(CloudProviderAccount(accountUID: "account-2", cloudProviderType: cloudProviderType)), accountManager: accountManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock)

			_ = try await authenticator.authenticate(cloudProviderType, from: UIViewController())
			XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled, "\(cloudProviderType)")
			if case let .s3(type) = cloudProviderType {
				XCTAssertEqual([type], authenticator.s3SignInTypes)
			}
		}
	}

	func testCancelledSignInRestoresNothing() async {
		let cloudProviderUpdatingMock = CloudProviderUpdatingMock()
		let authenticator = SignInStubbingCloudAuthenticator(signInResult: .failure(CocoaError(.userCancelled)), accountManager: accountManagerMock, cloudProviderUpdating: cloudProviderUpdatingMock)

		await XCTAssertThrowsAsyncError(try await authenticator.authenticate(.dropbox, from: UIViewController()))
		XCTAssertFalse(cloudProviderUpdatingMock.providerShouldUpdateWithCalled)
	}

	// MARK: - Save WebDAV account

	func testSaveWebDAVAccountMovesPlainDuplicateToPreset() throws {
		accountManagerMock.getAccountResult = .success(CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .custom)))

		let account = try authenticator.saveWebDAVAccount(for: .webDAVMock(identifier: "webdav-1"), type: .nextcloud)

		XCTAssertEqual(CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .nextcloud)), account)
		XCTAssertEqual(["webdav-1"], accountManagerMock.movedAccounts.map(\.accountUID))
		XCTAssertEqual([.webDAV(type: .nextcloud)], accountManagerMock.movedAccounts.map(\.type))
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
	}

	func testSaveWebDAVAccountKeepsPlainAccountOnPlainDuplicate() throws {
		let plainAccount = CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .custom))
		accountManagerMock.getAccountResult = .success(plainAccount)

		let account = try authenticator.saveWebDAVAccount(for: .webDAVMock(identifier: "webdav-1"), type: .custom)

		XCTAssertEqual(plainAccount, account)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
	}

	func testSaveWebDAVAccountKeepsPresetAccountOnPlainDuplicate() throws {
		let presetAccount = CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .ownCloud))
		accountManagerMock.getAccountResult = .success(presetAccount)

		let account = try authenticator.saveWebDAVAccount(for: .webDAVMock(identifier: "webdav-1"), type: .custom)

		XCTAssertEqual(presetAccount, account)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
	}

	func testSaveWebDAVAccountKeepsOtherPresetAccountOnPresetDuplicate() throws {
		let presetAccount = CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .nextcloud))
		accountManagerMock.getAccountResult = .success(presetAccount)

		let account = try authenticator.saveWebDAVAccount(for: .webDAVMock(identifier: "webdav-1"), type: .ownCloud)

		XCTAssertEqual(presetAccount, account)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
	}

	func testSaveWebDAVAccountSavesNewPresetAccount() throws {
		accountManagerMock.getAccountResult = .failure(CloudProviderAccountError.accountNotFoundError)

		let account = try authenticator.saveWebDAVAccount(for: .webDAVMock(identifier: "webdav-1"), type: .koofr)

		XCTAssertEqual(CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .koofr)), account)
		XCTAssertEqual([account], accountManagerMock.savedAccounts)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
	}

	func testSaveWebDAVAccountRethrowsDatabaseError() {
		accountManagerMock.getAccountResult = .failure(MockError.notMocked)

		XCTAssertThrowsError(try authenticator.saveWebDAVAccount(for: .webDAVMock(identifier: "webdav-1"), type: .nextcloud)) { error in
			XCTAssertEqual(.notMocked, error as? MockError)
		}
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
	}

	// MARK: - Save S3 account

	func testSaveS3AccountMovesPlainDuplicateToPreset() throws {
		accountManagerMock.getAccountResult = .success(CloudProviderAccount(accountUID: "s3-1", cloudProviderType: .s3(type: .custom)))

		let account = try authenticator.saveS3Account(for: .s3Mock(identifier: "s3-1"), type: .hetzner)

		XCTAssertEqual(CloudProviderAccount(accountUID: "s3-1", cloudProviderType: .s3(type: .hetzner)), account)
		XCTAssertEqual(["s3-1"], accountManagerMock.movedAccounts.map(\.accountUID))
		XCTAssertEqual([.s3(type: .hetzner)], accountManagerMock.movedAccounts.map(\.type))
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
	}

	func testSaveS3AccountKeepsAccountOfSamePreset() throws {
		let presetAccount = CloudProviderAccount(accountUID: "s3-1", cloudProviderType: .s3(type: .hetzner))
		accountManagerMock.getAccountResult = .success(presetAccount)

		let account = try authenticator.saveS3Account(for: .s3Mock(identifier: "s3-1"), type: .hetzner)

		XCTAssertEqual(presetAccount, account)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
	}

	func testSaveS3AccountKeepsOtherPresetAccountOnPresetDuplicate() throws {
		let presetAccount = CloudProviderAccount(accountUID: "s3-1", cloudProviderType: .s3(type: .wasabi))
		accountManagerMock.getAccountResult = .success(presetAccount)

		let account = try authenticator.saveS3Account(for: .s3Mock(identifier: "s3-1"), type: .hetzner)

		XCTAssertEqual(presetAccount, account)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
	}

	func testSaveS3AccountSavesNewPresetAccount() throws {
		accountManagerMock.getAccountResult = .failure(CloudProviderAccountError.accountNotFoundError)

		let account = try authenticator.saveS3Account(for: .s3Mock(identifier: "s3-1"), type: .hetzner)

		XCTAssertEqual(CloudProviderAccount(accountUID: "s3-1", cloudProviderType: .s3(type: .hetzner)), account)
		XCTAssertEqual([account], accountManagerMock.savedAccounts)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
	}

	func testSaveS3AccountRethrowsDatabaseError() {
		accountManagerMock.getAccountResult = .failure(MockError.notMocked)

		XCTAssertThrowsError(try authenticator.saveS3Account(for: .s3Mock(identifier: "s3-1"), type: .hetzner)) { error in
			XCTAssertEqual(.notMocked, error as? MockError)
		}
		XCTAssert(accountManagerMock.savedAccounts.isEmpty)
		XCTAssert(accountManagerMock.movedAccounts.isEmpty)
	}

	/// - Parameter unsentFiles: By the vaults in the order in which they are asked. Until the login is gone and the vaults are locked, no file is unsent.
	private func makeAuthenticator(connectorMock: FileProviderConnectorMock, unsentFiles: [Int?], hasStoredLogin: @escaping () -> Bool) -> CloudAuthenticator {
		setUnsentFilesReplyTimeout(.seconds(600))
		connectorMock.connections.setProxy(UploadRetryingMock(unsentFiles: [0, 0]), for: .uploadRetryingService)
		let saveFiles = { connectorMock.connections.setProxy(UploadRetryingMock(unsentFiles: unsentFiles), for: .uploadRetryingService) }
		let vaultLockingMock = LastLockReportingVaultLockingMock()
		vaultLockingMock.onLastLock = saveFiles
		connectorMock.proxy = vaultLockingMock
		accountManagerMock.removeAccountClosure = { [unowned self] accountUID in
			removedAccountUIDs.append(accountUID)
		}
		return withDependencies {
			$0.fileProviderConnector = connectorMock
		} operation: {
			CloudAuthenticator(accountManager: accountManagerMock, vaultManager: vaultManagerMock, vaultAccountManager: vaultAccountManagerMock, deauthenticateStoredLogin: { _ in saveFiles() }, hasStoredLogin: { _ in hasStoredLogin() }, sftpCredentialManager: ServerCredentialManagerMock<SFTPCredential>(), smbCredentialManager: ServerCredentialManagerMock<SMBCredential>(), providerManager: CloudProviderUpdatingMock(), vaultLockTimeout: .seconds(600))
		}
	}

	private func makeAuthenticator(deauthenticateError: Error?, hasStoredLogin: @escaping () throws -> Bool) -> CloudAuthenticator {
		accountManagerMock.removeAccountClosure = { [unowned self] accountUID in
			removedAccountUIDs.append(accountUID)
		}
		return CloudAuthenticator(accountManager: accountManagerMock,
		                          vaultManager: vaultManagerMock,
		                          vaultAccountManager: vaultAccountManagerMock,
		                          deauthenticateStoredLogin: { _ in
		                          	if let deauthenticateError = deauthenticateError {
		                          		throw deauthenticateError
		                          	}
		                          },
		                          hasStoredLogin: { _ in try hasStoredLogin() })
	}
}

private class LastLockReportingVaultLockingMock: VaultLockingMock {
	/// After both vaults of the account.
	var onLastLock: (() -> Void)?

	override func getIsUnlockedVault(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Bool) -> Void) {
		if forceLockVaultReceivedDomainIdentifiers.count == 2 {
			onLastLock?()
		}
		super.getIsUnlockedVault(domainIdentifier: domainIdentifier, reply: reply)
	}
}

/// Stubs only the provider-specific sign-in, so that the dispatcher runs as in production.
private class SignInStubbingCloudAuthenticator: CloudAuthenticator {
	private let signInResult: Result<CloudProviderAccount, Error>
	private(set) var s3SignInTypes = [S3Type]()

	init(signInResult: Result<CloudProviderAccount, Error>, accountManager: CloudProviderAccountManager, cloudProviderUpdating: CloudProviderUpdating) {
		self.signInResult = signInResult
		super.init(accountManager: accountManager, cloudProviderUpdating: cloudProviderUpdating)
	}

	override func authenticateBox(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try signInResult.get()
	}

	override func authenticateDropbox(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try signInResult.get()
	}

	override func authenticateGoogleDrive(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try signInResult.get()
	}

	override func authenticateOneDrive(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try signInResult.get()
	}

	override func authenticateSharePoint(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try signInResult.get()
	}

	override func authenticatePCloud(from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try signInResult.get()
	}

	override func authenticateWebDAV(type: WebDAVType, from viewController: UIViewController) async throws -> CloudProviderAccount {
		return try signInResult.get()
	}

	override func authenticateS3(type: S3Type, from viewController: UIViewController) async throws -> CloudProviderAccount {
		s3SignInTypes.append(type)
		return try signInResult.get()
	}
}

private class CloudProviderAccountManagerMock: CloudProviderAccountManager {
	var removeAccountClosure: ((String) throws -> Void)?
	var getAccountResult: Result<CloudProviderAccount, Error> = .failure(MockError.notMocked)
	private(set) var savedAccounts = [CloudProviderAccount]()
	private(set) var movedAccounts = [(accountUID: String, type: CloudProviderType)]()

	func getAccount(for accountUID: String) throws -> CloudProviderAccount {
		try getAccountResult.get()
	}

	func getAllAccountUIDs() throws -> [String] {
		throw MockError.notMocked
	}

	func getAllAccountUIDs(for type: CloudProviderType) throws -> [String] {
		throw MockError.notMocked
	}

	func saveNewAccount(_ account: CloudProviderAccount) throws {
		savedAccounts.append(account)
	}

	func moveAccount(with accountUID: String, to type: CloudProviderType) throws {
		movedAccounts.append((accountUID, type))
	}

	func removeAccount(with accountUID: String) throws {
		try removeAccountClosure?(accountUID)
	}
}

private extension WebDAVCredential {
	static func webDAVMock(identifier: String) -> WebDAVCredential {
		WebDAVCredential(baseURL: URL(string: "https://example.com/remote.php/webdav")!, username: "user", password: "pass", allowedCertificate: nil, identifier: identifier)
	}
}

private extension S3Credential {
	static func s3Mock(identifier: String) -> S3Credential {
		S3Credential(accessKey: "access-key", secretKey: "secret-key", url: URL(string: "https://fsn1.your-objectstorage.com")!, bucket: "bucket", region: "fsn1", identifier: identifier)
	}
}

private class VaultAccountManagerMock: VaultAccountManager {
	private let accounts: [VaultAccount]

	init(accounts: [VaultAccount]) {
		self.accounts = accounts
	}

	func saveNewAccount(_ account: VaultAccount) throws {
		throw MockError.notMocked
	}

	func removeAccount(with vaultUID: String) throws {
		throw MockError.notMocked
	}

	func removeAccounts(with vaultUIDs: [String]) throws {
		throw MockError.notMocked
	}

	func getAccount(with vaultUID: String) throws -> VaultAccount {
		throw MockError.notMocked
	}

	func getAllAccounts() throws -> [VaultAccount] {
		return accounts
	}

	func updateAccount(_ account: VaultAccount) throws {
		throw MockError.notMocked
	}
}
