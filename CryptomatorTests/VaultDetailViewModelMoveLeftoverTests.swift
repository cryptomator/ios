//
//  VaultDetailViewModelMoveLeftoverTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import GRDB
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultDetailViewModelMoveLeftoverTests: XCTestCase {
	let vaultUID = "VaultUID-12345"
	let vaultPath = CloudPath("/Vault")
	var database: DatabaseQueue!
	var fileProviderConnectorMock: FileProviderConnectorMock!
	var vaultInfo: VaultInfo!
	var vaultManagerMock: VaultManagerMock!
	var vaultLockingMock: VaultLockingMock!
	var subscribers = Set<AnyCancellable>()

	override func setUp() async throws {
		try await super.setUp()
		database = try DatabaseQueue()
		try CryptomatorDatabase.migrator.migrate(database)
		let vaultLockingMock = VaultLockingMock()
		self.vaultLockingMock = vaultLockingMock
		fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = vaultLockingMock
	}

	func testSectionAppearsOnlyForS3VaultWithEntries() async throws {
		try await withTestDependencies {
			let s3ViewModel = try self.createViewModel(cloudProviderType: .s3(type: .custom))
			let sectionCountWithoutEntries = s3ViewModel.numberOfSections
			try self.seedEntry(accountUID: "S3Account")
			try await s3ViewModel.refreshVaultStatus()
			XCTAssertEqual(sectionCountWithoutEntries + 1, s3ViewModel.numberOfSections)
			XCTAssertNotNil(self.moveLeftoverFooter(of: s3ViewModel))

			let dropboxViewModel = try self.createViewModel(cloudProviderType: .dropbox, accountUID: "DropboxAccount")
			try self.seedEntry(accountUID: "DropboxAccount")
			let dropboxSectionCount = dropboxViewModel.numberOfSections
			try await dropboxViewModel.refreshVaultStatus()
			XCTAssertEqual(dropboxSectionCount, dropboxViewModel.numberOfSections)
		}
	}

	func testCheckAgainIsOfferedOnlyWhileUnlocked() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try self.createViewModel()
			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(0, viewModel.numberOfRows(in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.locked"), self.moveLeftoverFooter(of: viewModel))

			self.vaultLockingMock.unlockedVaults = [NSFileProviderDomainIdentifier(self.vaultUID)]
			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(1, viewModel.numberOfRows(in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.paused"), self.moveLeftoverFooter(of: viewModel))
			let button = try XCTUnwrap(viewModel.cellViewModel(for: IndexPath(row: 0, section: 0)) as? ButtonCellViewModel<VaultDetailButtonAction>)
			guard case .checkMoveLeftovers = button.action else {
				XCTFail("Unexpected action: \(button.action)")
				return
			}
		}
	}

	func testCheckStatusesSetFooter() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()

			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .checkFailed
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.checkFailed"), self.moveLeftoverFooter(of: viewModel))

			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .entriesRemain
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.unresolved"), self.moveLeftoverFooter(of: viewModel))

			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .checkFailed
			await viewModel.checkMoveLeftovers()
			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .noEntries
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.unresolved"), self.moveLeftoverFooter(of: viewModel))
			XCTAssertEqual(4, self.fileProviderConnectorMock.xpcInvalidationCallCount)
			XCTAssertEqual(Array(repeating: NSFileProviderDomainIdentifier(self.vaultUID), count: 4), self.vaultLockingMock.cleanUpMoveLeftoversReceivedDomainIdentifiers)
		}
	}

	func testEmptyReadClearsSectionWhateverTheCheckReported() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()
			let sectionCountWithEntry = viewModel.numberOfSections
			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .entriesRemain
			try self.clearEntries()
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(sectionCountWithEntry - 1, viewModel.numberOfSections)
		}
	}

	func testTimedOutCheckFollowedByEmptyReadClearsSection() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry(moveLeftoverCheckTimeout: .milliseconds(100))
			let sectionCountWithEntry = viewModel.numberOfSections
			try self.clearEntries()
			self.fileProviderConnectorMock.hangs = true
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(sectionCountWithEntry - 1, viewModel.numberOfSections)
		}
	}

	func testUnresolvedStateSurvivesRefreshWhileEntriesRemain() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()
			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .entriesRemain
			await viewModel.checkMoveLeftovers()
			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.unresolved"), self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testLockingFromScreenShowsLockedTextAndHidesButton() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()
			var sectionChanges = 0
			viewModel.sectionsDidChange.sink { sectionChanges += 1 }.store(in: &self.subscribers)

			try await viewModel.lockVault()
			XCTAssertEqual(1, sectionChanges)
			XCTAssertEqual(0, viewModel.numberOfRows(in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.locked"), self.moveLeftoverFooter(of: viewModel))

			try self.clearEntries()
			try await viewModel.lockVault()
			XCTAssertEqual(2, sectionChanges)
			XCTAssertNil(self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testLockedStatusHidesButtonWithoutAnotherCall() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()
			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .vaultLocked
			let connectionsBeforeCheck = self.fileProviderConnectorMock.passedDomainIdentifiers.count
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(connectionsBeforeCheck + 1, self.fileProviderConnectorMock.passedDomainIdentifiers.count)
			XCTAssertEqual(0, viewModel.numberOfRows(in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.locked"), self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testHangingConnectionFailsAtDeadlineAndEnablesButtonAgain() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry(moveLeftoverCheckTimeout: .milliseconds(100))
			let button = try XCTUnwrap(viewModel.cellViewModel(for: IndexPath(row: 0, section: 0)) as? ButtonCellViewModel<VaultDetailButtonAction>)
			self.fileProviderConnectorMock.hangs = true
			let check = Task {
				await viewModel.checkMoveLeftovers()
			}
			await Task.yield()
			XCTAssertFalse(button.isEnabled.value)
			await check.value
			XCTAssert(button.isEnabled.value)
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.checkFailed"), self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testMissingReplyFailsAtDeadlineAndReleasesConnection() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry(moveLeftoverCheckTimeout: .milliseconds(100))
			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = nil
			let connectionReleased = XCTestExpectation(description: "Connection released")
			self.fileProviderConnectorMock.doneHandler = { connectionReleased.fulfill() }
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.checkFailed"), self.moveLeftoverFooter(of: viewModel))
			await self.fulfillment(of: [connectionReleased], timeout: 120.0)
		}
	}

	func testLockStateChangedElsewhereUpdatesSectionBeforeReturning() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()
			var rowCountsAtChange = [Int]()
			viewModel.sectionsDidChange.sink { rowCountsAtChange.append(viewModel.numberOfRows(in: 0)) }.store(in: &self.subscribers)

			self.vaultInfo.vaultIsUnlocked.value = false
			XCTAssertEqual([0], rowCountsAtChange)
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.locked"), self.moveLeftoverFooter(of: viewModel))

			self.vaultInfo.vaultIsUnlocked.value = true
			XCTAssertEqual([0, 1], rowCountsAtChange)
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.paused"), self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testFailedConnectionShowsCheckFailed() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()
			self.fileProviderConnectorMock.proxy = nil
			await viewModel.checkMoveLeftovers()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.checkFailed"), self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testEntriesAreReadAtThePersistedVaultPath() async throws {
		try await withTestDependencies {
			let persistedVaultPath = CloudPath("/Moved Vault")
			try self.seedEntry(vaultPath: persistedVaultPath)
			let viewModel = try self.createViewModel(persistedVaultPath: persistedVaultPath)
			try await viewModel.refreshVaultStatus()
			XCTAssertNotNil(self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testFailedBindingReadShowsPausedNoticeAndOtherVaultsReadNothing() async throws {
		try await withTestDependencies {
			self.vaultLockingMock.unlockedVaults = [NSFileProviderDomainIdentifier(self.vaultUID)]
			let s3ViewModel = try self.createViewModel()
			self.vaultManagerMock.moveLeftoverLockBindingForVaultUIDThrowableError = MockError.notMocked
			try await s3ViewModel.refreshVaultStatus()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.paused"), self.moveLeftoverFooter(of: s3ViewModel))

			// The mock records only calls that don't throw, so no error is set here.
			let dropboxViewModel = try self.createViewModel(cloudProviderType: .dropbox, accountUID: "DropboxAccount")
			try await dropboxViewModel.refreshVaultStatus()
			XCTAssertNil(self.moveLeftoverFooter(of: dropboxViewModel))
			XCTAssertFalse(self.vaultManagerMock.moveLeftoverLockBindingForVaultUIDCalled)
		}
	}

	func testSectionStartsFromSharedLockStateBeforeStatusArrives() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try self.createViewModel(vaultIsUnlocked: true)
			// The status query fails after the notice was refreshed, so the shared lock state stays the one the section started from.
			self.fileProviderConnectorMock.proxy = nil
			await XCTAssertThrowsAsyncError(try await viewModel.refreshVaultStatus())
			XCTAssertEqual(1, viewModel.numberOfRows(in: 0))
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.paused"), self.moveLeftoverFooter(of: viewModel))
		}
	}

	func testFailedReadKeepsStickierState() async throws {
		try await withTestDependencies {
			try self.seedEntry()
			let viewModel = try await self.createUnlockedViewModelWithEntry()
			self.vaultLockingMock.cleanUpMoveLeftoversReturnValue = .entriesRemain
			await viewModel.checkMoveLeftovers()
			self.vaultManagerMock.moveLeftoverLockBindingForVaultUIDThrowableError = MockError.notMocked
			try await viewModel.refreshVaultStatus()
			XCTAssertEqual(LocalizedString.getValue("vaultDetail.moveLeftovers.footer.unresolved"), self.moveLeftoverFooter(of: viewModel))
		}
	}

	// MARK: - Helpers

	private func withTestDependencies(_ operation: () async throws -> Void) async throws {
		try await withDependencies {
			$0.database = database
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			try await operation()
		}
	}

	private func createViewModel(cloudProviderType: CloudProviderType = .s3(type: .custom), accountUID: String = "S3Account", persistedVaultPath: CloudPath? = nil, vaultIsUnlocked: Bool = false, moveLeftoverCheckTimeout: Duration = .seconds(60)) throws -> VaultDetailViewModel {
		let cloudProviderAccount = CloudProviderAccount(accountUID: accountUID, cloudProviderType: cloudProviderType)
		try database.write { db in
			try db.execute(sql: "INSERT OR IGNORE INTO cloudProviderAccounts (accountUID, cloudProviderType) VALUES (?, ?)", arguments: [accountUID, cloudProviderType])
		}
		let vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: accountUID, vaultPath: vaultPath, vaultName: "Vault")
		let vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: VaultListPosition(position: 0, vaultUID: vaultUID))
		vaultInfo.vaultIsUnlocked.value = vaultIsUnlocked
		self.vaultInfo = vaultInfo
		let vaultManager = VaultManagerMock()
		vaultManager.credentialMissingForVaultUIDReturnValue = false
		if case .s3 = cloudProviderType {
			vaultManager.moveLeftoverLockBindingForVaultUIDReturnValue = MoveLeftoverLockBinding(accountUID: accountUID, vaultPath: persistedVaultPath ?? vaultPath)
		}
		vaultManagerMock = vaultManager
		let passwordManager = VaultPasswordManagerMock()
		passwordManager.hasPasswordForVaultUIDReturnValue = false
		let vaultKeepUnlockedSettings = VaultKeepUnlockedSettingsMock()
		vaultKeepUnlockedSettings.getKeepUnlockedDurationForVaultUIDReturnValue = .auto
		return VaultDetailViewModel(vaultInfo: vaultInfo, vaultManager: vaultManager, passwordManager: passwordManager, dbManager: DatabaseManager(), vaultKeepUnlockedSettings: vaultKeepUnlockedSettings, moveLeftoverCheckTimeout: moveLeftoverCheckTimeout, missingLoginCheck: .noneMissing)
	}

	private func createUnlockedViewModelWithEntry(moveLeftoverCheckTimeout: Duration = .seconds(60)) async throws -> VaultDetailViewModel {
		vaultLockingMock.unlockedVaults = [NSFileProviderDomainIdentifier(vaultUID)]
		let viewModel = try createViewModel(moveLeftoverCheckTimeout: moveLeftoverCheckTimeout)
		try await viewModel.refreshVaultStatus()
		return viewModel
	}

	private func seedEntry(accountUID: String = "S3Account", vaultPath: CloudPath? = nil) throws {
		try database.write { db in
			try db.execute(sql: "INSERT OR IGNORE INTO cloudProviderAccounts (accountUID, cloudProviderType) VALUES (?, ?)", arguments: [accountUID, CloudProviderType.s3(type: .custom)])
		}
		_ = try MoveLeftoverLockDBManager().addEntry(accountUID: accountUID, vaultPath: vaultPath ?? self.vaultPath, receipt: Data("receipt".utf8))
	}

	private func clearEntries() throws {
		try MoveLeftoverLockDBManager().removeAllEntries(accountUID: "S3Account", vaultPath: vaultPath)
	}

	/// The footer of the move leftover section, which is the first section whenever it exists.
	private func moveLeftoverFooter(of viewModel: VaultDetailViewModel) -> String? {
		let footer = viewModel.footerViewModel(for: 0)?.title.value
		let moveLeftoverFooters = ["paused", "locked", "unresolved", "checkFailed"].map { LocalizedString.getValue("vaultDetail.moveLeftovers.footer.\($0)") }
		return footer.flatMap { moveLeftoverFooters.contains($0) ? $0 : nil }
	}
}
