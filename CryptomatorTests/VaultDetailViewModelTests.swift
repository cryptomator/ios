//
//  VaultDetailViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Dependencies
import GRDB
import LocalAuthentication
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultDetailViewModelTests: XCTestCase {
	/// Copy of `HubTestFixtures.encryptedVaultKey` from CryptomatorCommonCoreTests, which this target can't import.
	private let hubVaultKey = Data("eyJhbGciOiJFQ0RILUVTIiwiZW5jIjoiQTI1NkdDTSIsImVwayI6eyJrdHkiOiJFQyIsImNydiI6IlAtMzg0Iiwia2V5X29wcyI6W10sImV4dCI6dHJ1ZSwieCI6ImNZdlVFZm9LYkJjenZySE5zQjUxOGpycUxPMGJDOW5lZjR4NzFFMUQ5dk95MXRqd1piZzV3cFI0OE5nU1RQdHgiLCJ5IjoiaWRJekhCWERzSzR2NTZEeU9yczJOcDZsSG1zb29fMXV0VTlzX3JNdVVkbkxuVXIzUXdLZkhYMWdaVXREM1RKayJ9LCJhcHUiOiIiLCJhcHYiOiIifQ..0VZqu5ei9U3blGtq.eDvhU6drw7mIwvXu6Q.f05QnhI7JWG3IYHvexwdFQ".utf8)
	private var database: DatabaseWriter!
	private var vaultManagerMock: VaultManagerMock!
	private var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!
	private var vaultInfo: VaultInfo!
	private var masterkey: Masterkey!

	override func setUp() async throws {
		try await super.setUp()
		let inMemoryDB = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(inMemoryDB)
		database = inMemoryDB
		vaultManagerMock = VaultManagerMock()
		vaultManagerMock.credentialMissingForVaultUIDReturnValue = false
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
		let cloudProviderAccount = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .dropbox)
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		try withTestDatabase {
			try CloudProviderAccountDBManager().saveNewAccount(cloudProviderAccount)
			try VaultAccountDBManager().saveNewAccount(vaultAccount)
		}
		vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: vaultAccount.vaultUID))
	}

	func testRelinkSectionOffersLocateWithFooterPerNeed() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: nil)
		for (relinkNeed, footerKey) in [(VaultRelinkNeed.folderNotFound, "vaultDetail.relinkVault.folderNotFound.footer"), (.folderAccessLost, "vaultDetail.relinkVault.folderAccessLost.footer")] {
			vaultInfo.relinkNeed.value = relinkNeed
			try withTestDatabase {
				let viewModel = createViewModel()
				XCTAssertEqual(["relinkVault"], actions(viewModel, in: 0))
				XCTAssertEqual(LocalizedString.getValue(footerKey), try footerTitle(viewModel, in: 0))
			}
		}
	}

	func testMovedHubVaultShowsHubGuidanceWithoutLocateRenameMoveShareOrRecoveryKey() throws {
		try cacheVault(masterkeyFileData: hubVaultKey, vaultConfigToken: nil)
		vaultInfo.relinkNeed.value = .hubVaultFolderNotFound
		try withTestDatabase {
			let viewModel = createViewModel()
			XCTAssertEqual(0, viewModel.numberOfRows(in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.relinkVault.hubVaultFolderNotFound.footer"), try footerTitle(viewModel, in: 0))
			let offeredActions = allActions(viewModel)
			XCTAssertFalse(offeredActions.contains("showRenameVault"))
			XCTAssertFalse(offeredActions.contains("showMoveVault"))
			XCTAssertFalse(offeredActions.contains("shareVault"))
			XCTAssertFalse(offeredActions.contains("showRecoveryKey"))
			XCTAssertFalse(offeredActions.contains("showResetPassword"))
		}
	}

	func testMovedMasterkeyVaultOffersRenameMoveShareAndRecoveryKeyWithoutChangePassword() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: nil)
		vaultInfo.relinkNeed.value = .folderNotFound
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
			XCTAssert(offeredActions.contains("shareVault"))
			XCTAssertFalse(offeredActions.contains("showChangeVaultPassword"))
			XCTAssert(offeredActions.contains("showRecoveryKey"))
			XCTAssertFalse(offeredActions.contains("showResetPassword"))
		}
	}

	func testLegacyVaultIsNotTreatedAsHubVault() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 7), vaultConfigToken: nil)
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssertFalse(offeredActions.contains("relinkVault"))
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
			XCTAssertFalse(offeredActions.contains("showChangeVaultPassword"))
			XCTAssert(offeredActions.contains("showRecoveryKey"))
			XCTAssertFalse(offeredActions.contains("showResetPassword"))
		}
	}

	func testHealthyVaultOffersChangePasswordAndRecoveryKey() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: createVaultConfigToken())
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssertFalse(offeredActions.contains("signInAgain"))
			XCTAssertFalse(offeredActions.contains("editAccount"))
			XCTAssertFalse(offeredActions.contains("relinkVault"))
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
			XCTAssert(offeredActions.contains("shareVault"))
			XCTAssert(offeredActions.contains("showChangeVaultPassword"))
			XCTAssert(offeredActions.contains("showRecoveryKey"))
			XCTAssert(offeredActions.contains("showResetPassword"))
		}
	}

	func testMalformedConfigWithHubKeyIsNotTreatedAsHubVault() throws {
		try cacheVault(masterkeyFileData: hubVaultKey, vaultConfigToken: Data("truncated".utf8))
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssert(offeredActions.contains("showRenameVault"))
			XCTAssert(offeredActions.contains("showMoveVault"))
		}
	}

	func testRelinkDidFinishRefreshesOnlyItsOwnVault() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: nil)
		vaultInfo.relinkNeed.value = .folderNotFound
		try withTestDatabase {
			let viewModel = createViewModel()
			var sectionsDidChangeCount = 0
			let subscriber = viewModel.sectionsDidChange.sink { sectionsDidChangeCount += 1 }
			try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: createVaultConfigToken())
			vaultManagerMock.relinkNeedForVaultUIDReturnValue = nil

			NotificationCenter.default.post(name: .vaultRelinkDidFinish, object: UUID().uuidString)
			XCTAssertEqual(0, sectionsDidChangeCount)
			XCTAssert(allActions(viewModel).contains("relinkVault"))

			NotificationCenter.default.post(name: .vaultRelinkDidFinish, object: vaultInfo.vaultUID)
			XCTAssertEqual(1, sectionsDidChangeCount)
			let offeredActions = allActions(viewModel)
			XCTAssertFalse(offeredActions.contains("relinkVault"))
			XCTAssert(offeredActions.contains("showChangeVaultPassword"))
			subscriber.cancel()
		}
	}

	// MARK: - Sign-In

	func testSignInSectionOffersRecoveryPerProvider() throws {
		for (cloudProviderType, action, footerKey) in [(CloudProviderType.dropbox, "signInAgain", "vaultDetail.signIn.reauthenticate.footer"), (.s3(type: .custom), "editAccount", "vaultDetail.signIn.editAccount.footer"), (.webDAV(type: .custom), "editAccount", "vaultDetail.signIn.editAccount.footer")] {
			vaultInfo = try createVaultInfo(cloudProviderType: cloudProviderType)
			vaultInfo.signInRequired.value = true
			try withTestDatabase {
				let viewModel = createViewModel()
				XCTAssertEqual([action], actions(viewModel, in: 0), "\(cloudProviderType)")
				XCTAssertEqual(String(format: LocalizedString.getValue(footerKey), cloudProviderType.localizedString()), try footerTitle(viewModel, in: 0), "\(cloudProviderType)")
			}
		}
	}

	func testChangedServerKeyIsRememberedAndPassedOn() async {
		let vault = createDropboxVault()
		var deniedAccountUIDs = [String?]()
		let subscriber = NotificationCenter.default.publisher(for: .accountAccessWasDenied).sink { deniedAccountUIDs.append($0.object as? String) }
		defer { subscriber.cancel() }
		await XCTAssertThrowsAsyncError(try await VaultAccountAccess(vault: vault, signInStatusManager: signInStatusManagerMock).perform { throw serverKeyChangedErrorMock }) { XCTAssert($0.isServerKeyChangedError) }
		XCTAssertEqual([vault.vaultUID], signInStatusManagerMock.markServerKeyChangedForVaultUIDReceivedInvocations)
		XCTAssertFalse(signInStatusManagerMock.markSignInRequiredForVaultUIDCalled)
		XCTAssertEqual([vault.delegateAccountUID], deniedAccountUIDs)
	}

	func testChangedServerKeyIsCheckedBeforeTheLoginIsEdited() throws {
		vaultInfo = try createVaultInfo(cloudProviderType: .sftp)
		vaultInfo.signInRequired.value = true
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = true
		try withTestDatabase {
			let viewModel = createViewModel()
			XCTAssertEqual(["editAccount"], actions(viewModel, in: 0))

			signInStatusManagerMock.isServerKeyChangedReturnValue = true
			NotificationCenter.default.post(name: .accountAccessWasDenied, object: vaultInfo.delegateAccountUID)

			XCTAssertEqual(["checkServerKey"], actions(viewModel, in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.serverKeyChanged.footer"), try footerTitle(viewModel, in: 0))
		}
	}

	func testSignInSectionComesBeforeRelinkSection() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: nil)
		vaultInfo.signInRequired.value = true
		vaultInfo.relinkNeed.value = .folderNotFound
		try withTestDatabase {
			let viewModel = createViewModel()
			XCTAssertEqual(["signInAgain"], actions(viewModel, in: 0))
			XCTAssertEqual(["relinkVault"], actions(viewModel, in: 1))
		}
	}

	func testRefreshVaultStatusShowsSignInSectionOnceTheAccountIsMarked() async throws {
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = VaultLockingMock()
		let delegateAccountUID = vaultInfo.delegateAccountUID
		try await withDependencies {
			$0.database = database
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			let viewModel = createViewModel()
			XCTAssertFalse(allActions(viewModel).contains("signInAgain"))

			signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == delegateAccountUID }
			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(["signInAgain"], actions(viewModel, in: 0))
		}
	}

	func testAccountAccessWasDeniedShowsSignInSectionOfItsAccountOnly() throws {
		try withTestDatabase {
			let viewModel = createViewModel()
			signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = true

			NotificationCenter.default.post(name: .accountAccessWasDenied, object: UUID().uuidString)
			XCTAssertFalse(allActions(viewModel).contains("signInAgain"))

			NotificationCenter.default.post(name: .accountAccessWasDenied, object: vaultInfo.delegateAccountUID)
			XCTAssertEqual(["signInAgain"], actions(viewModel, in: 0))
		}
	}

	func testAccountAccessDidRecoverRemovesSignInSectionOfItsAccountOnly() throws {
		vaultInfo.signInRequired.value = true
		try withTestDatabase {
			let viewModel = createViewModel()
			var sectionsDidChangeCount = 0
			let subscriber = viewModel.sectionsDidChange.sink { sectionsDidChangeCount += 1 }

			NotificationCenter.default.post(name: .accountAccessDidRecover, object: UUID().uuidString)
			XCTAssertEqual(0, sectionsDidChangeCount)
			XCTAssert(allActions(viewModel).contains("signInAgain"))

			NotificationCenter.default.post(name: .accountAccessDidRecover, object: vaultInfo.delegateAccountUID)
			XCTAssertEqual(1, sectionsDidChangeCount)
			XCTAssertFalse(allActions(viewModel).contains("signInAgain"))
			subscriber.cancel()
		}
	}

	// MARK: - Missing Credential

	func testMissingCredentialOffersEditAccountWithItsFooter() throws {
		vaultInfo = try createVaultInfo(cloudProviderType: .webDAV(type: .custom))
		vaultInfo.credentialMissing.value = true
		try withTestDatabase {
			let viewModel = createViewModel()
			XCTAssertEqual(["editAccount"], actions(viewModel, in: 0))
			XCTAssertEqual(String(format: LocalizedString.getValue("vaultDetail.signIn.credentialMissing.footer"), CloudProviderType.webDAV(type: .custom).localizedString()), try footerTitle(viewModel, in: 0))
		}
	}

	func testRefreshVaultStatusAndRecoveryUpdateMissingCredential() async throws {
		vaultInfo = try createVaultInfo(cloudProviderType: .webDAV(type: .custom))
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = VaultLockingMock()
		try await withDependencies {
			$0.database = database
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			let viewModel = createViewModel()
			XCTAssertFalse(allActions(viewModel).contains("editAccount"))

			vaultManagerMock.credentialMissingForVaultUIDReturnValue = true
			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(["editAccount"], actions(viewModel, in: 0))

			vaultManagerMock.credentialMissingForVaultUIDReturnValue = false
			NotificationCenter.default.post(name: .accountAccessDidRecover, object: vaultInfo.delegateAccountUID)
			XCTAssertFalse(allActions(viewModel).contains("editAccount"))
		}
	}

	func testMissingCredentialChangeReloadsWhileSignInStaysRequired() throws {
		vaultInfo = try createVaultInfo(cloudProviderType: .webDAV(type: .custom))
		vaultInfo.signInRequired.value = true
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = true
		try withTestDatabase {
			let viewModel = createViewModel()
			var sectionsDidChangeCount = 0
			let subscriber = viewModel.sectionsDidChange.sink { sectionsDidChangeCount += 1 }

			vaultManagerMock.credentialMissingForVaultUIDReturnValue = true
			NotificationCenter.default.post(name: .accountAccessDidRecover, object: vaultInfo.delegateAccountUID)

			XCTAssertEqual(1, sectionsDidChangeCount)
			XCTAssertEqual(["editAccount"], actions(viewModel, in: 0))
			XCTAssertEqual(String(format: LocalizedString.getValue("vaultDetail.signIn.credentialMissing.footer"), CloudProviderType.webDAV(type: .custom).localizedString()), try footerTitle(viewModel, in: 0))
			subscriber.cancel()
		}
	}

	func testInfoFooterOmitsLoginWhileCredentialIsMissing() throws {
		vaultInfo = try createVaultInfo(cloudProviderType: .s3(type: .custom))
		let accountUID = vaultInfo.delegateAccountUID
		try database.write { db in
			try S3DisplayName(id: accountUID, displayName: "Stored Display Name").insert(db)
		}
		vaultInfo.credentialMissing.value = true
		try withTestDatabase {
			let viewModel = createViewModel()
			XCTAssertFalse(try infoFooterText(viewModel).contains("Stored Display Name"))

			vaultManagerMock.credentialMissingForVaultUIDReturnValue = false
			NotificationCenter.default.post(name: .accountAccessDidRecover, object: accountUID)
			XCTAssert(try infoFooterText(viewModel).contains("Stored Display Name"))
		}
	}

	// MARK: - Missing Login

	func testMissingLoginOffersSignInAgainWithItsFooterUntilTheAccountRecovers() async throws {
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = VaultLockingMock()
		try await withDependencies {
			$0.database = database
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			var isSignedIn = false
			signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
			let viewModel = createViewModel(missingLoginCheck: MissingLoginCheck(hasStoredLogin: { _ in isSignedIn }))
			XCTAssert(try infoFooterText(viewModel).contains("(…)"))

			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(["signInAgain"], actions(viewModel, in: 0))
			XCTAssertEqual(String(format: LocalizedString.getValue("vaultDetail.signIn.loginMissing.footer"), CloudProviderType.dropbox.localizedString()), try footerTitle(viewModel, in: 0))
			XCTAssertFalse(try infoFooterText(viewModel).contains("(…)"))

			isSignedIn = true
			NotificationCenter.default.post(name: .accountAccessDidRecover, object: vaultInfo.delegateAccountUID)
			XCTAssertFalse(allActions(viewModel).contains("signInAgain"))
			XCTAssert(try infoFooterText(viewModel).contains("(…)"))
		}
	}

	func testRemovedVaultIsPublished() async throws {
		var viewModel: VaultDetailViewModel!
		try withTestDatabase {
			viewModel = createViewModel()
		}
		var vaultWasRemovedCount = 0
		let subscriber = viewModel.vaultWasRemoved.sink { vaultWasRemovedCount += 1 }

		try withTestDatabase {
			try VaultAccountDBManager().removeAccounts(with: [vaultInfo.vaultUID])
		}

		try await waitUntil { vaultWasRemovedCount == 1 }
		subscriber.cancel()
	}

	func testSettledRecoveryLockShowsThisVaultLockedOnlyOnSuccess() throws {
		vaultInfo.vaultIsUnlocked.value = true
		try withTestDatabase {
			let viewModel = createViewModel()

			NotificationCenter.default.post(name: .accountAccessRecoveryVaultLockDidSettle, object: UUID().uuidString, userInfo: [AccountAccessRecovery.vaultLockSucceededKey: true])
			XCTAssert(vaultInfo.vaultIsUnlocked.value)

			NotificationCenter.default.post(name: .accountAccessRecoveryVaultLockDidSettle, object: vaultInfo.vaultUID, userInfo: [AccountAccessRecovery.vaultLockSucceededKey: false])
			XCTAssert(vaultInfo.vaultIsUnlocked.value)

			NotificationCenter.default.post(name: .accountAccessRecoveryVaultLockDidSettle, object: vaultInfo.vaultUID, userInfo: [AccountAccessRecovery.vaultLockSucceededKey: true])
			XCTAssertFalse(vaultInfo.vaultIsUnlocked.value)
			withExtendedLifetime(viewModel) {}
		}
	}

	func testBiometricsChangeShowsInRowsAndFooterOnlyOnceSectionsChange() throws {
		let contextMock = LAContextMock()
		contextMock.canEvaluatePolicyReturnValue = false
		let lockingSection = 1
		try withTestDatabase {
			let viewModel = createViewModel(context: contextMock)
			var sectionsDidChangeCount = 0
			let subscriber = viewModel.sectionsDidChange.sink { sectionsDidChangeCount += 1 }
			XCTAssertEqual(2, viewModel.numberOfRows(in: lockingSection))

			for (isEnrolled, rowCount) in [(true, 3), (false, 2)] {
				let previousRowCount = viewModel.numberOfRows(in: lockingSection)
				contextMock.canEvaluatePolicyReturnValue = isEnrolled
				// A footer update makes the table query the number of rows again, and it crashes if that number changed without a reload.
				XCTAssertEqual(previousRowCount, viewModel.numberOfRows(in: lockingSection))

				sectionsDidChangeCount = 0
				NotificationCenter.default.post(name: .accountAccessDidRecover, object: vaultInfo.delegateAccountUID)

				XCTAssertEqual(1, sectionsDidChangeCount)
				XCTAssertEqual(rowCount, viewModel.numberOfRows(in: lockingSection))
				XCTAssertEqual(isEnrolled, try footerTitle(viewModel, in: lockingSection)?.contains(LocalizedString.getValue("biometryType.faceID")))
			}
			subscriber.cancel()
		}
	}

	func testVaultTypeChangeShowsInRowsOnlyOnceSectionsChange() throws {
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: createVaultConfigToken())
		try withTestDatabase {
			let viewModel = createViewModel()
			let rowCounts = { (0 ..< viewModel.numberOfSections).map { viewModel.numberOfRows(in: $0) } }
			let previousRowCounts = rowCounts()

			try cacheVault(masterkeyFileData: hubVaultKey, vaultConfigToken: nil)
			XCTAssertEqual(previousRowCounts, rowCounts())

			NotificationCenter.default.post(name: .accountAccessDidRecover, object: vaultInfo.delegateAccountUID)
			XCTAssertNotEqual(previousRowCounts, rowCounts())
		}
	}

	func testLockingFooterFollowsTheStoredPasswordRatherThanTheSwitch() async throws {
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = VaultLockingMock()
		let passwordManagerMock = VaultPasswordManagerMock()
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = false
		let lockingSection = 1
		let enabledText = String(format: LocalizedString.getValue("vaultDetail.enabledBiometricalUnlock.footer"), LocalizedString.getValue("biometryType.faceID"))
		try await withDependencies {
			$0.database = database
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			let viewModel = createViewModel(passwordManager: passwordManagerMock)
			let switchCellViewModel = try XCTUnwrap(viewModel.cellViewModel(for: IndexPath(row: 2, section: lockingSection)) as? SwitchCellViewModel)

			switchCellViewModel.isOn.value = true
			XCTAssertEqual(false, try footerTitle(viewModel, in: lockingSection)?.contains(enabledText))

			passwordManagerMock.hasPasswordForVaultUIDReturnValue = true
			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(true, try footerTitle(viewModel, in: lockingSection)?.contains(enabledText))

			passwordManagerMock.hasPasswordForVaultUIDReturnValue = false
			switchCellViewModel.isOnButtonPublisher.send(false)
			XCTAssertEqual(false, try footerTitle(viewModel, in: lockingSection)?.contains(enabledText))
		}
	}

	func testLocalVaultWithoutFolderAccessOffersNoChangeOrResetPassword() throws {
		vaultInfo = try createVaultInfo(cloudProviderType: .localFileSystem(type: .custom))
		try cacheVault(masterkeyFileData: exportMasterkey(vaultVersion: 999), vaultConfigToken: createVaultConfigToken())
		vaultInfo.relinkNeed.value = .folderAccessLost
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssertFalse(offeredActions.contains("showChangeVaultPassword"))
			XCTAssertFalse(offeredActions.contains("showResetPassword"))
		}
		vaultInfo.relinkNeed.value = .folderNotFound
		try withTestDatabase {
			let offeredActions = allActions(createViewModel())
			XCTAssert(offeredActions.contains("showChangeVaultPassword"))
			XCTAssert(offeredActions.contains("showResetPassword"))
		}
	}

	// MARK: - Helpers

	private func createVaultInfo(cloudProviderType: CloudProviderType) throws -> VaultInfo {
		let cloudProviderAccount = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: cloudProviderType)
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		try withTestDatabase {
			try CloudProviderAccountDBManager().saveNewAccount(cloudProviderAccount)
			try VaultAccountDBManager().saveNewAccount(vaultAccount)
		}
		return VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: vaultAccount.vaultUID))
	}

	private func cacheVault(masterkeyFileData: Data, vaultConfigToken: Data?) throws {
		let cachedVault = CachedVault(vaultUID: vaultInfo.vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		try withTestDatabase {
			try VaultDBCache().cache(cachedVault)
		}
	}

	private func exportMasterkey(vaultVersion: Int) throws -> Data {
		return try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: vaultVersion, passphrase: "PW", pepper: [UInt8](), scryptCostParam: 2)
	}

	private func createVaultConfigToken() throws -> Data {
		let vaultConfig = VaultConfig.createNew(format: 8, cipherCombo: .sivCtrMac, shorteningThreshold: 220)
		return try vaultConfig.toToken(keyId: "masterkeyfile:masterkey.cryptomator", rawKey: masterkey.rawKey)
	}

	private func withTestDatabase(_ operation: () throws -> Void) throws {
		try withDependencies {
			$0.database = database
		} operation: {
			try operation()
		}
	}

	private func createViewModel(passwordManager: VaultPasswordManager? = nil, context: LAContext = LAContextMock(), missingLoginCheck: MissingLoginCheck = .noneMissing) -> VaultDetailViewModel {
		let passwordManagerMock = VaultPasswordManagerMock()
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = false
		let vaultKeepUnlockedSettingsMock = VaultKeepUnlockedSettingsMock()
		vaultKeepUnlockedSettingsMock.getKeepUnlockedDurationForVaultUIDReturnValue = .auto
		return VaultDetailViewModel(vaultInfo: vaultInfo, vaultManager: vaultManagerMock, passwordManager: passwordManager ?? passwordManagerMock, dbManager: DatabaseManager(), vaultKeepUnlockedSettings: vaultKeepUnlockedSettingsMock, signInStatusManager: signInStatusManagerMock, context: context, missingLoginCheck: missingLoginCheck)
	}

	/// The case names of the button actions in a section, without associated values.
	private func actions(_ viewModel: VaultDetailViewModel, in section: Int) -> [String] {
		return (0 ..< viewModel.numberOfRows(in: section)).compactMap {
			(viewModel.cellViewModel(for: IndexPath(row: $0, section: section)) as? ButtonCellViewModel<VaultDetailButtonAction>).map { String(describing: $0.action).components(separatedBy: "(")[0] }
		}
	}

	private func allActions(_ viewModel: VaultDetailViewModel) -> [String] {
		return (0 ..< viewModel.numberOfSections).flatMap { actions(viewModel, in: $0) }
	}

	private func infoFooterText(_ viewModel: VaultDetailViewModel) throws -> String {
		let footer = try XCTUnwrap((0 ..< viewModel.numberOfSections).lazy.compactMap { viewModel.footerViewModel(for: $0) as? VaultDetailInfoFooterViewModel }.first)
		return footer.attributedText.value.string
	}

	private func footerTitle(_ viewModel: VaultDetailViewModel, in section: Int) throws -> String? {
		return try XCTUnwrap(viewModel.footerViewModel(for: section)).title.value
	}
}
