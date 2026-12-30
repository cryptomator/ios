//
//  UploadKeeperTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import GRDB
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class UploadKeeperTests: XCTestCase {
	private var connectorMock: FileProviderConnectorMock!
	private var uploadRetryingMock: UploadRetryingMock!
	private var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!
	private var database: DatabaseWriter!
	private var isInForeground = true
	private var foregroundEnd: ContinuousClock.Instant?
	private let vaultUID = "vault-1"

	override func setUp() async throws {
		try await super.setUp()
		connectorMock = FileProviderConnectorMock()
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		let inMemoryDB = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(inMemoryDB)
		database = inMemoryDB
	}

	private func makeKeeper(_ cloudProviderType: CloudProviderType = .smb, summary: UploadSummary?, lostConnectionInterval: Duration = .seconds(3600), reconnectionInterval: Duration = .milliseconds(5), replyTimeout: Duration = .seconds(120), nextLookInterval: Duration = .seconds(3600)) throws -> UploadKeeper {
		uploadRetryingMock = UploadRetryingMock(summary: summary)
		connectorMock.connections.setProxy(uploadRetryingMock!, for: .uploadRetryingService)
		// A keeper ends with its vault.
		addTeardownBlock { @MainActor [weak self] in
			try? self?.removeVault()
		}
		return try withDependencies {
			$0.database = database
			$0.fileProviderConnector = connectorMock
		} operation: {
			let accountManager = CloudProviderAccountDBManager()
			let vaultAccountManager = VaultAccountDBManager()
			try accountManager.saveNewAccount(CloudProviderAccount(accountUID: "account-1", cloudProviderType: cloudProviderType))
			try vaultAccountManager.saveNewAccount(VaultAccount(vaultUID: vaultUID, delegateAccountUID: "account-1", vaultPath: CloudPath("/Vault"), vaultName: "Vault"))
			return UploadKeeper(vaultAccountManager: vaultAccountManager, cloudProviderAccountManager: accountManager, signInStatusManager: signInStatusManagerMock, intervals: .init(poll: .milliseconds(5), lostConnection: lostConnectionInterval, reconnection: reconnectionInterval, reply: replyTimeout, nextLook: nextLookInterval), isInForeground: { [weak self] in self.map { $0.isInForeground && $0.foregroundEnd.map { $0 > .now } ?? true } ?? false })
		}
	}

	private func makeDetailViewModel(vaultInfo: VaultInfo, uploadKeeper: UploadKeeper) -> VaultDetailViewModel {
		let vaultManagerMock = VaultManagerMock()
		vaultManagerMock.credentialMissingForVaultUIDReturnValue = false
		let passwordManagerMock = VaultPasswordManagerMock()
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = false
		let vaultKeepUnlockedSettingsMock = VaultKeepUnlockedSettingsMock()
		vaultKeepUnlockedSettingsMock.getKeepUnlockedDurationForVaultUIDReturnValue = .auto
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		return withDependencies {
			$0.database = database
		} operation: {
			VaultDetailViewModel(vaultInfo: vaultInfo, vaultManager: vaultManagerMock, passwordManager: passwordManagerMock, dbManager: DatabaseManager(), vaultKeepUnlockedSettings: vaultKeepUnlockedSettingsMock, signInStatusManager: signInStatusManagerMock, context: LAContextMock(), uploadKeeper: uploadKeeper)
		}
	}

	private func removeVault() throws {
		try withDependencies { $0.database = database } operation: {
			try VaultAccountDBManager().removeAccount(with: vaultUID)
			try CloudProviderAccountDBManager().removeAccount(with: "account-1")
		}
	}

	private var connectionCount: Int {
		return connectorMock.connections.openedDomainIdentifiers(for: .uploadRetryingService).count
	}

	private var openConnectionCount: Int {
		return connectionCount - connectorMock.connections.invalidatedConnections(for: .uploadRetryingService).count
	}

	private func waitUntilClosed() async throws {
		try await waitUntil(description: "the connection is closed", pollInterval: .milliseconds(2)) { connectionCount > 0 && openConnectionCount == 0 }
	}

	func testVaultWithoutUploadsIsAskedOnlyTwice() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true))
		keeper.start()
		try await waitUntilClosed()
		XCTAssertEqual(2, uploadRetryingMock.configure { $0.summaryCallsCount })
		XCTAssert(uploadRetryingMock.configure { $0.continuations }.isEmpty)
		XCTAssertEqual([:], keeper.pendingUploads)
	}

	func testVaultsWhoseUploadsTheSystemFinishesAreLeftAlone() async throws {
		let keeper = try makeKeeper(.webDAV(type: .custom), summary: UploadSummary(isUnlocked: true, scheduledCount: 1))
		keeper.start()
		try await Task.sleep(for: .milliseconds(50))
		XCTAssertEqual(0, connectionCount)
	}

	func testPausedUploadsAreContinuedUntilNothingIsLeft() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, pausedCount: 2, abandonedCount: 1))
		uploadRetryingMock.configure { $0.summaryAfterContinuing = { _ in UploadSummary(isUnlocked: true, scheduledCount: 3, scheduledProgress: 1.5) } }
		keeper.start()
		try await waitUntil(description: "the uploads run", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID]?.isUploading == true }
		XCTAssertEqual([[.outOfTime, .needsOpenApp, .abandoned]], uploadRetryingMock.configure { $0.continuations })
		XCTAssertEqual(PendingUploads(count: 3, totalCount: 3, progress: 0.5, isUploading: true, isVaultUnlocked: true), keeper.pendingUploads[vaultUID])

		// Another pause between two summaries, and the progress goes on where it was.
		uploadRetryingMock.configure { state in
			state.summary = UploadSummary(isUnlocked: true, pausedCount: 1)
			state.summaryAfterContinuing = { _ in UploadSummary(isUnlocked: true, scheduledCount: 1, scheduledProgress: 0.5) }
		}
		try await waitUntil(description: "the last upload runs", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID]?.count == 1 && keeper.pendingUploads[vaultUID]?.isUploading == true }
		XCTAssertEqual(2.5 / 3, try XCTUnwrap(keeper.pendingUploads[vaultUID]?.progress), accuracy: 0.001)
		XCTAssertEqual(1, openConnectionCount)

		uploadRetryingMock.configure { $0.summary = UploadSummary(isUnlocked: true) }
		try await waitUntilClosed()
		XCTAssertEqual([:], keeper.pendingUploads)
		XCTAssertEqual(1, connectionCount)
	}

	/// The extension can start a waiting edit right after another upload finished.
	func testOneQuietSummaryKeepsTheConnection() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, scheduledCount: 1))
		uploadRetryingMock.configure { $0.nextSummaries = [UploadSummary(isUnlocked: true, scheduledCount: 1), UploadSummary(isUnlocked: true), UploadSummary(isUnlocked: true, scheduledCount: 1)] }
		keeper.start()
		try await waitUntil(description: "more summaries were read", pollInterval: .milliseconds(2)) { uploadRetryingMock.configure { $0.summaryCallsCount } > 6 }
		XCTAssertEqual(1, connectionCount)
		XCTAssertNotNil(keeper.pendingUploads[vaultUID])
	}

	/// A short upload can finish between two summaries, together with the unlock before it.
	func testLastLockStateIsPublishedOnceNothingIsLeft() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: false, pausedCount: 1))
		uploadRetryingMock.configure { $0.nextSummaries = [UploadSummary(isUnlocked: false, pausedCount: 1), UploadSummary(isUnlocked: true)] }
		var lockStates = [Bool?]()
		let subscriber = keeper.$pendingUploads.dropFirst().sink { [vaultUID] in lockStates.append($0[vaultUID]?.isVaultUnlocked) }
		defer { subscriber.cancel() }
		keeper.start()
		try await waitUntilClosed()
		XCTAssertEqual([false, true, nil], lockStates)
	}

	/// Files can be in front beside the app, which then isn't activated again.
	func testOpenAppLooksAgainAfterAWhile() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true), nextLookInterval: .milliseconds(20))
		keeper.start()
		try await waitUntilClosed()

		uploadRetryingMock.configure { state in
			state.summary = UploadSummary(isUnlocked: true, pausedCount: 1)
			state.summaryAfterContinuing = { _ in UploadSummary(isUnlocked: true, scheduledCount: 1) }
		}
		try await waitUntil(description: "the paused upload runs", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID]?.isUploading == true }

		isInForeground = false
		uploadRetryingMock.configure { $0.summary = UploadSummary(isUnlocked: true) }
		try await waitUntilClosed()
		try await Task.sleep(for: .milliseconds(100))
		let backgroundConnectionCount = connectionCount
		try await Task.sleep(for: .milliseconds(100))
		XCTAssertEqual(backgroundConnectionCount, connectionCount)
	}

	func testLostConnectionIsRetriedAtIntervals() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, lostConnectionCount: 1))
		keeper.start()
		try await waitUntil(description: "several summaries were read", pollInterval: .milliseconds(2)) { uploadRetryingMock.configure { $0.summaryCallsCount } > 5 }
		XCTAssertEqual([.lostConnection], uploadRetryingMock.configure { $0.continuations }, "Didn't wait between two tries")

		// A pause doesn't have to wait for them.
		uploadRetryingMock.configure { $0.summary = UploadSummary(isUnlocked: true, pausedCount: 1, lostConnectionCount: 1) }
		try await waitUntil(description: "the paused upload continues", pollInterval: .milliseconds(2)) { uploadRetryingMock.configure { $0.continuations.last } == [.outOfTime, .needsOpenApp] }

		// In the background, only the extension's own time is left for them.
		uploadRetryingMock.configure { $0.summary = UploadSummary(isUnlocked: true, lostConnectionCount: 1) }
		isInForeground = false
		try await waitUntilClosed()
		XCTAssertEqual(1, keeper.pendingUploads[vaultUID]?.count)
	}

	func testUnreachableServerIsTriedAgain() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, lostConnectionCount: 1), lostConnectionInterval: .milliseconds(10))
		keeper.start()
		try await waitUntil(description: "it was tried three times", pollInterval: .milliseconds(2)) { uploadRetryingMock.configure { $0.continuations.count } >= 3 }
		XCTAssertEqual(1, connectionCount)
	}

	func testLockedVaultEndsTheConnectionAndIsAskedAgainOnActivation() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: false, pausedCount: 1))
		keeper.start()
		try await waitUntilClosed()
		XCTAssertEqual(PendingUploads(count: 1, totalCount: 1, progress: 0, isUploading: false, isVaultUnlocked: false), keeper.pendingUploads[vaultUID])

		// Unlocked in Files, then back in the app.
		uploadRetryingMock.configure { state in
			state.summary = UploadSummary(isUnlocked: true, pausedCount: 1)
			state.summaryAfterContinuing = { _ in UploadSummary(isUnlocked: true, scheduledCount: 1) }
		}
		try await waitUntil(description: "the keeper of the vault ended", pollInterval: .milliseconds(2)) {
			keeper.start()
			return connectionCount == 2
		}
		try await waitUntil(description: "the upload runs", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID]?.isUploading == true }
	}

	func testDetailsFollowTheUploads() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, lostConnectionCount: 1))
		keeper.start()
		try await waitUntil(description: "the connection was retried", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID] != nil && !uploadRetryingMock.configure { $0.continuations }.isEmpty }
		let vaultInfo = makeVaultInfo()
		let viewModel = makeDetailViewModel(vaultInfo: vaultInfo, uploadKeeper: keeper)
		XCTAssert(vaultInfo.vaultIsUnlocked.value)

		// The table measures the row again only when it reloads.
		var reloadCount = 0
		let subscriber = viewModel.sectionsDidChange.sink { reloadCount += 1 }
		uploadRetryingMock.configure { $0.summary = UploadSummary(isUnlocked: true, scheduledCount: 1) }
		try await waitUntil(description: "the upload runs", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID]?.isUploading == true }
		XCTAssertEqual(1, reloadCount)
		subscriber.cancel()
	}

	private func makeVaultInfo() -> VaultInfo {
		return VaultInfo(vaultAccount: VaultAccount(vaultUID: vaultUID, delegateAccountUID: "account-1", vaultPath: CloudPath("/Vault"), vaultName: "Vault"), cloudProviderAccount: CloudProviderAccount(accountUID: "account-1", cloudProviderType: .smb), vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: vaultUID))
	}

	func testDetailsSayWhatIsLeftToDo() async throws {
		let states: [(summary: UploadSummary, title: String?)] = [
			(UploadSummary(isUnlocked: true, lostConnectionCount: 2), "2 uploads left"),
			(UploadSummary(isUnlocked: false, scheduledCount: 1, scheduledProgress: 0.5), "1 upload left"),
			(UploadSummary(isUnlocked: false, pausedCount: 1), "1 upload left"),
			(UploadSummary(isUnlocked: true), nil)
		]
		for (summary, title) in states {
			let keeper = try makeKeeper(summary: summary)
			keeper.start()
			try await waitUntil(description: "several summaries were read", pollInterval: .milliseconds(2)) { uploadRetryingMock.configure { $0.summaryCallsCount } > 1 }
			let viewModel = makeDetailViewModel(vaultInfo: makeVaultInfo(), uploadKeeper: keeper)
			let cellViewModel = viewModel.cellViewModel(for: IndexPath(row: 0, section: 0)) as? UploadProgressCellViewModel
			XCTAssertEqual(title, cellViewModel?.title.value)
			XCTAssertEqual(summary.scheduledCount > 0, cellViewModel?.progress.value != nil)
			if title != nil {
				let asksToUnlock = summary.pausedCount > 0 && !summary.isUnlocked
				XCTAssertEqual(asksToUnlock ? LocalizedString.getValue("vaultDetail.uploads.footer.locked") : "", viewModel.footerViewModel(for: 0)?.title.value)
			}
			try removeVault()
			try await waitUntilClosed()
		}
	}

	func testListFollowsTheUploads() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, scheduledCount: 1))
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		let vaultInfo = makeVaultInfo()
		let viewModel = VaultListViewModel(dbManager: VaultListDatabaseManagerMock(vaults: [vaultInfo]), vaultManager: VaultDBManager.shared, signInStatusManager: signInStatusManagerMock, uploadKeeper: keeper)
		try viewModel.refreshItems()
		XCTAssertNil(vaultInfo.pendingUploads.value)

		keeper.start()
		try await waitUntil(description: "the row shows the upload", pollInterval: .milliseconds(2)) { vaultInfo.pendingUploads.value?.isUploading == true }
		XCTAssert(vaultInfo.vaultIsUnlocked.value)

		signInStatusManagerMock.isServerKeyChangedReturnValue = true
		try await waitUntil(description: "the row shows the changed key", pollInterval: .milliseconds(2)) { vaultInfo.serverKeyChanged.value }

		uploadRetryingMock.configure { $0.summary = UploadSummary(isUnlocked: true) }
		try await waitUntil(description: "the row shows no upload", pollInterval: .milliseconds(2)) { vaultInfo.pendingUploads.value == nil }
	}

	func testSecondActivationKeepsTheConnection() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, scheduledCount: 1))
		keeper.start()
		try await waitUntil(description: "the upload runs", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID] != nil }
		keeper.start()
		let callsCount = uploadRetryingMock.configure { $0.summaryCallsCount }
		try await waitUntil(description: "more summaries were read", pollInterval: .milliseconds(2)) { uploadRetryingMock.configure { $0.summaryCallsCount } > callsCount + 3 }
		XCTAssertEqual(1, connectionCount)
	}

	func testBrokenConnectionIsReplacedOnlyInTheForeground() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, scheduledCount: 1))
		connectorMock.connections.setErrors([CocoaError(.xpcConnectionInterrupted), nil], for: .uploadRetryingService)
		keeper.start()
		try await waitUntil(description: "the second connection works", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID] != nil }
		XCTAssertEqual(2, connectionCount)
		XCTAssertEqual([0], connectorMock.connections.invalidatedConnections(for: .uploadRetryingService))
	}

	func testAppThatLeftTheForegroundMeanwhileDoesNotConnectAgain() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, scheduledCount: 1), reconnectionInterval: .milliseconds(200))
		connectorMock.connections.setErrors([CocoaError(.xpcConnectionInterrupted), nil], for: .uploadRetryingService)
		foregroundEnd = .now + .milliseconds(100)
		keeper.start()
		try await waitUntilClosed()
		try await Task.sleep(for: .milliseconds(500))
		XCTAssertEqual(1, connectionCount)
	}

	func testSilentServiceIsLeftInTheBackground() async throws {
		let keeper = try makeKeeper(summary: nil, replyTimeout: .milliseconds(20))
		isInForeground = false
		keeper.start()
		try await waitUntilClosed()
		try await Task.sleep(for: .milliseconds(50))
		XCTAssertEqual(1, connectionCount)
	}

	func testChangedServerKeyAndItsRecoveryAreReportedOnce() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, scheduledCount: 1))
		var reports = [String?]()
		let observer = NotificationCenter.default.publisher(for: .accountAccessWasDenied).sink { reports.append($0.object as? String) }
		defer { observer.cancel() }
		keeper.start()
		try await waitUntil(description: "the upload runs", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID] != nil }
		XCTAssert(reports.isEmpty)

		signInStatusManagerMock.isServerKeyChangedReturnValue = true
		let callsCount = uploadRetryingMock.configure { $0.summaryCallsCount }
		try await waitUntil(description: "more summaries were read", pollInterval: .milliseconds(2)) { uploadRetryingMock.configure { $0.summaryCallsCount } > callsCount + 3 }
		XCTAssertEqual(["account-1"], reports)

		var recoveries = [String?]()
		let recoveryObserver = NotificationCenter.default.publisher(for: .accountAccessDidRecover).sink { recoveries.append($0.object as? String) }
		defer { recoveryObserver.cancel() }
		signInStatusManagerMock.isServerKeyChangedReturnValue = false
		try await waitUntil(description: "the recovery is reported", pollInterval: .milliseconds(2)) { !recoveries.isEmpty }
		XCTAssertEqual(["account-1"], recoveries)
	}

	/// The extension can meet another key, or the known one again, while no upload is left to finish.
	func testServerKeyThatChangesBetweenTwoLooksIsReported() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true))
		var reports = [Notification.Name]()
		let observer = NotificationCenter.default.publisher(for: .accountAccessWasDenied).merge(with: NotificationCenter.default.publisher(for: .accountAccessDidRecover)).sink { reports.append($0.name) }
		defer { observer.cancel() }
		keeper.start()
		try await waitUntilClosed()

		for (isChanged, expectedReports) in [(true, [Notification.Name.accountAccessWasDenied]), (false, [.accountAccessWasDenied, .accountAccessDidRecover])] {
			signInStatusManagerMock.isServerKeyChangedReturnValue = isChanged
			let previousConnectionCount = connectionCount
			try await waitUntil(description: "the keeper looks again", pollInterval: .milliseconds(2)) {
				keeper.start()
				return connectionCount > previousConnectionCount
			}
			try await waitUntilClosed()
			XCTAssertEqual(expectedReports, reports)
		}
	}

	/// A vault that was busy when the user trusted the new key still uses the old one.
	func testServerKeyMarkThatReturnsAfterTheAppClearedItIsReported() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true))
		signInStatusManagerMock.isServerKeyChangedReturnValue = true
		keeper.start()
		try await waitUntilClosed()
		signInStatusManagerMock.isServerKeyChangedReturnValue = false
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "account-1")
		signInStatusManagerMock.isServerKeyChangedReturnValue = true
		var reports = [Notification.Name]()
		let observer = NotificationCenter.default.publisher(for: .accountAccessWasDenied).merge(with: NotificationCenter.default.publisher(for: .accountAccessDidRecover)).sink { reports.append($0.name) }
		defer { observer.cancel() }

		try await waitUntil(description: "the keeper looks again", pollInterval: .milliseconds(2)) {
			keeper.start()
			return connectionCount == 2
		}
		try await waitUntilClosed()
		XCTAssertEqual([.accountAccessWasDenied], reports)
	}

	func testChangedServerKeyIsReportedWithoutAnyAnswerOfTheService() async throws {
		let keeper = try makeKeeper(summary: nil, replyTimeout: .milliseconds(20))
		var reports = [String?]()
		let observer = NotificationCenter.default.publisher(for: .accountAccessWasDenied).sink { reports.append($0.object as? String) }
		defer { observer.cancel() }
		keeper.start()
		try await waitUntil(description: "the first call failed", pollInterval: .milliseconds(2)) { connectionCount > 1 }
		signInStatusManagerMock.isServerKeyChangedReturnValue = true
		try await waitUntil(description: "the change is reported", pollInterval: .milliseconds(2)) { !reports.isEmpty }
		XCTAssertEqual(["account-1"], reports)
	}

	func testRemovedVaultEndsTheKeeper() async throws {
		let keeper = try makeKeeper(summary: UploadSummary(isUnlocked: true, scheduledCount: 1))
		keeper.start()
		try await waitUntil(description: "the upload runs", pollInterval: .milliseconds(2)) { keeper.pendingUploads[vaultUID] != nil }
		try removeVault()
		try await waitUntilClosed()
		XCTAssertEqual([:], keeper.pendingUploads)
	}

	// MARK: - Unsent Files

	private func setReplyTimeout(_ timeout: Duration) {
		let replyTimeout = UnsentFiles.replyTimeout
		UnsentFiles.replyTimeout = timeout
		addTeardownBlock { @MainActor in
			UnsentFiles.replyTimeout = replyTimeout
		}
	}

	func testUnsentFilesOfSeveralVaults() async {
		setReplyTimeout(.seconds(600))
		for (counts, expectedFiles) in [([], UnsentFiles.count(0)), ([1, 2], .count(3)), ([1, nil], .unknown)] as [([Int?], UnsentFiles)] {
			connectorMock.connections.setProxy(UploadRetryingMock(unsentFiles: counts), for: .uploadRetryingService)
			let files = await connectorMock.countUnsentFiles(inVaultsWithUIDs: counts.indices.map { "\($0)" })
			XCTAssertEqual(expectedFiles, files)
		}
		// Of two vaults, only one answers.
		setReplyTimeout(.milliseconds(100))
		connectorMock.connections.setProxy(UploadRetryingMock(unsentFiles: [1]), for: .uploadRetryingService)
		let files = await connectorMock.countUnsentFiles(inVaultsWithUIDs: ["1", "2"])
		XCTAssertEqual(.unknown, files)
	}

	func testEveryScreenCountsTheFilesOfItsVaults() async throws {
		func countUnsentFiles(_ counts: [Int?], by count: () async -> UnsentFiles) async -> UnsentFiles {
			connectorMock = FileProviderConnectorMock()
			connectorMock.connections.setProxy(UploadRetryingMock(unsentFiles: counts), for: .uploadRetryingService)
			return await count()
		}
		func countedVaultUIDs() -> Set<String> {
			return Set(connectorMock.connections.openedDomainIdentifiers(for: .uploadRetryingService).compactMap { $0?.rawValue })
		}
		setReplyTimeout(.seconds(600))
		let keeper = try makeKeeper(summary: nil)
		try withDependencies { $0.database = database } operation: {
			try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: "account-2", cloudProviderType: .smb))
			for (vaultUID, accountUID) in [("vault-2", "account-1"), ("foreign", "account-2")] {
				try VaultAccountDBManager().saveNewAccount(VaultAccount(vaultUID: vaultUID, delegateAccountUID: accountUID, vaultPath: CloudPath("/\(vaultUID)"), vaultName: vaultUID))
			}
		}

		for (counts, expectedFiles) in [([1, 2], UnsentFiles.count(3)), ([0, 0], .count(0)), ([1, nil], .unknown)] as [([Int?], UnsentFiles)] {
			let files = await countUnsentFiles(counts) {
				await withDependencies { [database, connectorMock] in
					$0.database = database!
					$0.fileProviderConnector = connectorMock!
				} operation: {
					await AccountListViewModel(with: .smb, vaultAccountManager: VaultAccountDBManager()).countUnsentFiles(ofRowWithUID: "account-1")
				}
			}
			XCTAssertEqual(expectedFiles, files)
			XCTAssertEqual(["vault-1", "vault-2"], countedVaultUIDs())
		}

		for screen in ["list", "details"] {
			let files = await countUnsentFiles([2]) {
				await withDependencies { [connectorMock] in
					$0.fileProviderConnector = connectorMock!
				} operation: {
					if screen == "list" {
						await VaultListViewModel(dbManager: VaultListDatabaseManagerMock(vaults: []), vaultManager: VaultDBManager.shared, signInStatusManager: signInStatusManagerMock, uploadKeeper: keeper).countUnsentFiles(ofRowWithUID: "vault-1")
					} else {
						await makeDetailViewModel(vaultInfo: makeVaultInfo(), uploadKeeper: keeper).countUnsentFiles()
					}
				}
			}
			XCTAssertEqual(.count(2), files, screen)
			XCTAssertEqual(["vault-1"], countedVaultUIDs(), screen)
		}
	}

	/// An account whose vaults can't be read doesn't count as one without vaults.
	func testUnreadableVaultsMakeTheNumberOfAnAccountUnknown() async throws {
		let brokenDatabase = try DatabaseQueue()
		let viewModel = withDependencies {
			$0.database = brokenDatabase
			$0.fileProviderConnector = connectorMock
		} operation: {
			AccountListViewModel(with: .smb, vaultAccountManager: VaultAccountDBManager())
		}
		let files = await viewModel.countUnsentFiles(ofRowWithUID: "account-1")
		XCTAssertEqual(.unknown, files)
	}

	func testRemovalAlertsNameTheUnsentFiles() {
		for key in ["vaultList.remove.alert.message", "accountList.signOut.alert.message"] {
			XCTAssertEqual(LocalizedString.getValue(key), UnsentFiles.count(0).removalMessage(forKey: key))
			let messages = [UnsentFiles.count(1), .count(2), .unknown].map { $0.removalMessage(forKey: key) }
			XCTAssert(messages[0].contains(" 1 file hasn't "), messages[0])
			XCTAssert(messages[1].contains(" 2 files haven't "), messages[1])
			XCTAssert(messages[2].contains(" Files "), messages[2])
			for message in messages {
				XCTAssertFalse(message.contains("No encrypted data"), message)
			}
		}
	}
}

private class VaultListDatabaseManagerMock: DatabaseManager {
	private let vaults: [VaultInfo]

	init(vaults: [VaultInfo]) {
		self.vaults = vaults
		super.init()
	}

	override func getAllVaults() throws -> [VaultInfo] {
		return vaults
	}
}
