//
//  UploadTimeKeeperTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import FileProvider
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

@MainActor
class UploadTimeKeeperTests: UploadTimeKeeperTestCase {
	func testExpiryPausesRunningAndWaitingUploads() async throws {
		let vault = try makeVault(maxParallelUploads: 1)
		let running = try makeFile("Running", in: vault)
		let waitingForPermit = try makeFile("Waiting", in: vault)
		try save(running, in: vault)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		// Waits for the lock of the same path. The attempt of the running upload is no longer the current one.
		try save(running, as: "Later edit", in: vault)
		try save(waitingForPermit, in: vault)
		let currentAttempt = try getRecord(of: running, in: vault)
		await awaitSubmissions()
		XCTAssertEqual(1, activityProvider.requestCount)

		activityProvider.expire()

		// Nothing was awaited since, so iOS could suspend the process here.
		XCTAssertEqual(0, activityProvider.runningCount)
		try assertPaused(running, with: .outOfTime, in: vault)
		try assertPaused(waitingForPermit, with: .outOfTime, in: vault)
		try assertInvariant(in: vault)
		XCTAssert(timeKeeper.hasEndingUploads(in: vault.domainIdentifier))

		await awaitWorkflows(of: vault)
		XCTAssertEqual([], vault.provider.uploads)
		XCTAssertEqual(currentAttempt?.attemptID, try getRecord(of: running, in: vault)?.attemptID)
		try assertPaused(running, with: .outOfTime, in: vault, "The late cancellation replaced the pause")
		try assertPaused(waitingForPermit, with: .outOfTime, in: vault, "The late cancellation replaced the pause")
		XCTAssertFalse(timeKeeper.hasEndingUploads(in: vault.domainIdentifier))
	}

	func testOnlyAnUploadThatSentSomethingForLongNeedsTheApp() async throws {
		for (seconds, fraction, expectedPause) in [(24, 0.5, UploadPauseError.outOfTime), (25, 0.5, .needsOpenApp), (25, 0.2, .outOfTime)] {
			let vault = try makeVault("\(seconds) \(fraction)", maxParallelUploads: 1)
			vault.provider.configure { $0.fraction = fraction }
			let running = try makeFile("Running", in: vault)
			let waiting = try makeFile("Waiting", in: vault)
			try save(running, in: vault)
			await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
			try save(waiting, in: vault)
			await awaitSubmissions()

			advanceClock(by: .seconds(seconds))
			activityProvider.expire()

			try assertPaused(running, with: expectedPause, in: vault, "\(seconds) s, \(fraction)")
			try assertPaused(waiting, with: .outOfTime, in: vault)
			await awaitWorkflows(of: vault)
			try assertPaused(running, with: expectedPause, in: vault, "\(seconds) s, \(fraction)")
		}
	}

	/// The vault provider reports the encryption as progress, although nothing was sent yet.
	func testUploadThatStalledAfterItsEncryptionIsOnlyOutOfTime() async throws {
		for (fraction, expectedPause) in [(0.0, UploadPauseError.outOfTime), (0.5, .needsOpenApp)] {
			let vault = try makeVault("\(fraction)") { cloud in
				let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
				return try VaultProviderFactory.createLegacyVaultProvider(from: masterkey, vaultVersion: 7, vaultPath: CloudPath("/Vault"), with: cloud)
			}
			vault.provider.configure { $0.fraction = fraction }
			let file = try makeFile("File", in: vault)
			try save(file, in: vault)
			await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }

			advanceClock(by: .seconds(30))
			activityProvider.expire()

			try assertPaused(file, with: expectedPause, in: vault, "\(fraction)")
			await awaitWorkflows(of: vault)
		}
	}

	func testTransfersOfTheCloudVersionCountAsSent() async throws {
		for (operation, expectedPause) in [(StallingCloudProvider.Operation.lookup, UploadPauseError.outOfTime), (.download, .needsOpenApp), (.upload, .needsOpenApp)] {
			let vault = try makeVault("\(operation)")
			vault.provider.configure { state in
				state.held = [operation]
				state.cloudFiles[CloudPath("/File")] = ("Another device", Date(timeIntervalSince1970: 200))
			}
			let file = try makeFile("File", in: vault, baseDate: Date(timeIntervalSince1970: 100))
			try save(file, in: vault)
			await waitUntil("\(operation) runs") { vault.provider.runningCount(operation) == 1 }

			advanceClock(by: .seconds(30))
			activityProvider.expire()

			try assertPaused(file, with: expectedPause, in: vault, "\(operation)")
			await awaitWorkflows(of: vault)
			try assertPaused(file, with: expectedPause, in: vault, "\(operation)")
		}
	}

	func testSaveWhileTheCancelledUploadStillEndsGetsTimeOfItsOwn() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.cancellation = .onRelease }
		let file = try makeFile("File", in: vault)
		try save(file, in: vault)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		activityProvider.expire()

		try save(file, as: "Later edit", in: vault)
		await awaitSubmissions()

		XCTAssertEqual(2, activityProvider.requestCount)
		try assertInvariant(in: vault)
		let laterAttempt = try getRecord(of: file, in: vault)
		vault.provider.configure { $0.cancellation = .atOnce }
		vault.provider.release()
		await waitUntil("the later upload runs") { vault.provider.runningCount(.upload) == 1 && !timeKeeper.hasEndingUploads(in: vault.domainIdentifier) }
		XCTAssertEqual(laterAttempt?.attemptID, try getRecord(of: file, in: vault)?.attemptID)
		XCTAssertNil(try getError(of: file, in: vault))

		vault.provider.release()
		await awaitWorkflows(of: vault)
		XCTAssertEqual(["/File Later edit"], vault.provider.uploads)
		try assertUploaded(file, in: vault)
		XCTAssertEqual(0, activityProvider.runningCount)
	}

	func testUploadThatStillFinishesAfterTheExpiryCountsAsFinished() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.cancellation = .ignored }
		let file = try makeFile("File", in: vault)
		try save(file, in: vault)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		activityProvider.expire()
		try assertPaused(file, with: .outOfTime, in: vault)

		vault.provider.release()
		await awaitWorkflows(of: vault)

		try assertUploaded(file, in: vault)
	}

	func testExpiryPausesTheFilesOfAPackage() async throws {
		let vault = try makeVault(maxParallelUploads: 1)
		let packageURL = vault.folderURL.appendingPathComponent("Source.rtfd", isDirectory: true)
		try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
		for name in ["One", "Two"] {
			try Data(name.utf8).write(to: packageURL.appendingPathComponent(name))
		}
		vault.adapter.importDocument(at: packageURL, toParentItemIdentifier: .rootContainer) { _, error in
			XCTAssertNil(error)
		}
		await waitUntil("one file runs and one waits") { vault.provider.runningCount(.upload) == 1 && (try? vault.uploadTaskManager.getActiveUploadTaskRecords().count) == 2 }
		try assertInvariant(in: vault)

		activityProvider.expire()

		XCTAssertEqual(2, try vault.uploadTaskManager.getPausedUploadTaskRecords(with: [.outOfTime]).count)
		await awaitWorkflows(of: vault)
		XCTAssertEqual(2, try vault.uploadTaskManager.getPausedUploadTaskRecords(with: [.outOfTime]).count)
		try assertInvariant(in: vault)
	}

	func testVaultWhoseDatabaseRefusesThePauseKeepsNoOtherVaultFromPausing() async throws {
		let refusingVault = try makeVault("Refusing")
		let vault = try makeVault()
		refusingVault.provider.configure { $0.cancellation = .onRelease }
		let refusedFile = try makeFile("Refused", in: refusingVault)
		let file = try makeFile("File", in: vault)
		try save(refusedFile, in: refusingVault)
		try save(file, in: vault)
		await waitUntil("both uploads run") { refusingVault.provider.runningCount(.upload) + vault.provider.runningCount(.upload) == 2 }
		try await refusingVault.database.write { db in
			try db.execute(sql: "CREATE TRIGGER refuse BEFORE UPDATE ON uploadTasks BEGIN SELECT RAISE(ABORT, 'Disk full'); END")
		}

		activityProvider.expire()

		try assertPaused(file, with: .outOfTime, in: vault)
		XCTAssertNil(try getError(of: refusedFile, in: refusingVault))
		try await refusingVault.database.write { try $0.execute(sql: "DROP TRIGGER refuse") }
		refusingVault.provider.release()
		await awaitWorkflows(of: refusingVault)
		await awaitWorkflows(of: vault)
		try assertPaused(refusedFile, with: .outOfTime, in: refusingVault, "The late cancellation didn't store the pause")
		try assertInvariant(in: refusingVault, vault)
	}

	func testPausedFileWhoseCachedFileIsGoneFails() async throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault)
		try save(file, in: vault)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		activityProvider.expire()
		await awaitWorkflows(of: vault)
		try FileManager.default.removeItem(at: file.url)

		vault.adapter.continueUploads(.outOfTime)
		await awaitWorkflows(of: vault)

		XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, try getError(of: file, in: vault), "The file would stay paused for good")
	}

	/// A lock only drops the adapter.
	func testUploadOfALockedVaultIsStillPaused() async throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault)
		var adapter: FileProviderAdapter? = try vault.makeAdapter()
		adapter?.itemChanged(at: file.url)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		adapter = nil

		activityProvider.expire()

		try assertPaused(file, with: .outOfTime, in: vault)
		await waitUntil("the upload ended") { !timeKeeper.hasEndingUploads(in: vault.domainIdentifier) }
		try assertPaused(file, with: .outOfTime, in: vault)
	}

	/// Creates each adapter with the vault's provider.
	private func makeAdapterManager(for vault: TestVault, uploadsNeedRunningProcess: Bool = true) throws -> FileProviderAdapterManager {
		let notificatorManager = FileProviderNotificatorManagerTypeMock()
		notificatorManager.getFileProviderNotificatorForReturnValue = FileProviderNotificatorTypeMock()
		let masterkeyCacheManager = MasterkeyCacheManagerMock()
		masterkeyCacheManager.getMasterkeyForVaultUIDReturnValue = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
		let vaultKeepUnlockedHelper = VaultKeepUnlockedHelperMock()
		vaultKeepUnlockedHelper.shouldAutoUnlockVaultWithVaultUIDReturnValue = true
		let vaultManager = VaultManagerMock()
		vaultManager.createVaultProviderWithUIDMasterkeyReturnValue = vault.provider
		return FileProviderAdapterManager(masterkeyCacheManager: masterkeyCacheManager, vaultKeepUnlockedHelper: vaultKeepUnlockedHelper, vaultKeepUnlockedSettings: VaultKeepUnlockedSettingsMock(), vaultManager: vaultManager, adapterCache: FileProviderAdapterCache(), notificatorManager: notificatorManager, unlockMonitor: UnlockMonitor(), providerIdentifier: "Test", uploadsNeedRunningProcess: { _ in uploadsNeedRunningProcess }, uploadTimeKeeper: timeKeeper)
	}

	/// Caches the adapter, so that the vault counts as unlocked.
	private func unlock(_ vault: TestVault, with adapterManager: FileProviderAdapterManager) throws -> FileProviderAdapter {
		let domain = NSFileProviderDomain(identifier: vault.domainIdentifier, displayName: "Vault", pathRelativeToDocumentStorage: "")
		return try XCTUnwrap(adapterManager.getAdapter(forDomain: domain, dbPath: vault.folderURL.appendingPathComponent("db.sqlite"), delegate: vault.localURLProvider, notificator: FileProviderNotificatorTypeMock(), taskRegistrator: SessionTaskRegistratorMock()) as? FileProviderAdapter)
	}

	func testUnlockedVaultGetsTimeOnlyIfItsUploadsNeedTheProcess() async throws {
		for uploadsNeedRunningProcess in [true, false] {
			let vault = try makeVault("\(uploadsNeedRunningProcess)")
			vault.provider.configure { $0.held = [.upload, .createFolder] }
			let file = try makeFile("File", in: vault)
			let requestCount = activityProvider.requestCount
			let adapter = try unlock(vault, with: makeAdapterManager(for: vault, uploadsNeedRunningProcess: uploadsNeedRunningProcess))

			adapter.createDirectory(withName: "Folder", inParentItemIdentifier: .rootContainer) { _, _ in }
			await waitUntil("the folder is being created") { vault.provider.runningCount(.createFolder) == 1 }
			XCTAssertEqual(uploadsNeedRunningProcess ? 1 : 0, activityProvider.requestCount - requestCount, "folder")

			adapter.itemChanged(at: file.url)
			await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
			XCTAssertEqual(uploadsNeedRunningProcess ? 2 : 0, activityProvider.requestCount - requestCount, "upload")
			vault.provider.configure { $0.held = [] }
			try await waitUntil("the upload ended") { try getRecord(of: file, in: vault) == nil }
		}
	}

	func testMaintenanceModeWaitsForUploadsThatStillEnd() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.cancellation = .onRelease }
		let adapterManager = try makeAdapterManager(for: vault)
		let adapter = try unlock(vault, with: adapterManager)
		let maintenanceManager = MaintenanceDBManager(database: vault.database)
		func enableMaintenanceMode() throws {
			try adapterManager.enableMaintenanceModeAndLockVault(with: vault.domainIdentifier, maintenanceManager: maintenanceManager, operationID: "Test", movesVault: false, isAbandoned: { false })
		}
		let file = try makeFile("File", in: vault)
		adapter.itemChanged(at: file.url)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		XCTAssertThrowsError(try enableMaintenanceMode()) { XCTAssertEqual(.runningCloudTask, $0 as? MaintenanceModeError) }

		activityProvider.expire()

		let logger = try CapturingLogger.capture {
			XCTAssertThrowsError(try enableMaintenanceMode(), "The upload could still change the vault") { XCTAssertEqual(.runningCloudTask, $0 as? MaintenanceModeError) }
		}
		XCTAssert(logger.messages(with: .error).contains { $0.contains("vault \(vault.domainIdentifier.rawValue), because an upload is still ending") }, "\(logger.messages)")
		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
		vault.provider.release()
		await adapter.awaitWorkflows()
		XCTAssertNoThrow(try enableMaintenanceMode())
	}

	/// The pause then hides the upload from the check for running tasks.
	func testMaintenanceModeRefusesAnUploadThatIsPausedRightBeforeItsWrite() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.cancellation = .onRelease }
		let adapterManager = try makeAdapterManager(for: vault)
		let adapter = try unlock(vault, with: adapterManager)
		let maintenanceManager = MaintenanceDBManager(database: vault.database)
		let expiringMaintenanceManager = MaintenanceManagerMock()
		expiringMaintenanceManager.enableMaintenanceModeClosure = { [activityProvider] operationID, requirement, locking in
			MainActor.assumeIsolated { activityProvider!.expire() }
			try maintenanceManager.enableMaintenanceMode(operationID: operationID, requiring: requirement, locking: locking)
		}
		try adapter.itemChanged(at: makeFile("File", in: vault).url)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }

		XCTAssertThrowsError(try adapterManager.enableMaintenanceModeAndLockVault(with: vault.domainIdentifier, maintenanceManager: expiringMaintenanceManager, operationID: "Test", movesVault: false, isAbandoned: { false })) { XCTAssertEqual(.runningCloudTask, $0 as? MaintenanceModeError) }

		XCTAssertFalse(try maintenanceManager.isMaintenanceModeEnabled())
		vault.provider.release()
		await adapter.awaitWorkflows()
	}

	/// The second save's upload waits for the first one, which claims the newer attempt once it may start.
	func testAttemptOfTwoUploadsIsPausedByTheOneThatSendsIt() async throws {
		let vault = try makeVault(maxParallelUploads: 1)
		let blocking = try makeFile("Blocking", in: vault)
		let file = try makeFile("File", in: vault)
		try save(blocking, in: vault)
		await waitUntil("the first upload runs") { vault.provider.runningCount(.upload) == 1 }
		try save(file, in: vault)
		await awaitSubmissions()
		try save(file, as: "Later edit", in: vault)
		await awaitSubmissions()
		vault.provider.release()
		await waitUntil("the file is being sent") { vault.provider.configure { $0.running.contains { $0.operation == .upload && $0.cloudPath == CloudPath("/File") } } }

		advanceClock(by: .seconds(30))
		activityProvider.expire()

		try assertPaused(file, with: .needsOpenApp, in: vault)
		await awaitWorkflows(of: vault)
		try assertPaused(file, with: .needsOpenApp, in: vault)
	}

	func testPauseGivesWayToAFailureButReplacesNone() throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault)
		try seedRecord(of: file, error: UploadPauseError.outOfTime, in: vault)
		let record = try XCTUnwrap(getRecord(of: file, in: vault))
		let error = CancellationError() as NSError

		_ = try vault.uploadTaskManager.recordFailure(of: record, error: error, finishedTransfer: nil)
		XCTAssertEqual(error.domain, try getError(of: file, in: vault)?.domain)

		_ = try vault.uploadTaskManager.recordFailure(of: record, error: UploadPauseError.outOfTime as NSError, finishedTransfer: nil)
		XCTAssertEqual(error.domain, try getError(of: file, in: vault)?.domain, "A late pause replaced a failure")
	}

	func testUploadIsPausedWhenIOSRefusesTheTime() async throws {
		let vault = try makeVault()
		activityProvider.refusesActivities = true
		let file = try makeFile("File", in: vault)

		try save(file, in: vault)
		await awaitSubmissions()
		await awaitWorkflows(of: vault)

		try assertPaused(file, with: .outOfTime, in: vault)
		XCTAssertEqual(0, activityProvider.runningCount)
	}

	func testOtherChangesHoldTheTimeAndAreNeverCancelled() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.held = [.createFolder] }
		let created = XCTestExpectation(description: "Reported")
		vault.adapter.createDirectory(withName: "Folder", inParentItemIdentifier: .rootContainer) { _, error in
			XCTAssertNil(error)
			created.fulfill()
		}
		await fulfillment(of: [created], timeout: 120)
		await waitUntil("the folder is being created") { vault.provider.runningCount(.createFolder) == 1 }
		XCTAssertEqual(1, activityProvider.runningCount)

		activityProvider.expire()
		XCTAssertEqual(0, activityProvider.runningCount)
		vault.provider.release()
		await awaitWorkflows(of: vault)

		let statusCodes = try await vault.database.read { try String.fetchAll($0, sql: "SELECT statusCode FROM itemMetadata WHERE name = 'Folder'") }
		XCTAssertEqual(["isUploaded"], statusCodes)
	}

	func testDeletionAndMoveHoldTheTime() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.held = [.delete, .move] }
		let baseDate = Date(timeIntervalSince1970: 100)
		let moved = try makeFile("Moved", in: vault, baseDate: baseDate)
		let deleted = try makeFile("Deleted", in: vault, baseDate: baseDate)

		vault.adapter.renameItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: moved.id), toName: "Renamed") { _, _ in }
		await waitUntil("the move runs") { vault.provider.runningCount(.move) == 1 }
		XCTAssertEqual(1, activityProvider.runningCount)
		vault.provider.release()
		await awaitWorkflows(of: vault)
		XCTAssertEqual(0, activityProvider.runningCount)

		vault.adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: deleted.id)) { _ in }
		await waitUntil("the deletion runs") { vault.provider.runningCount(.delete) == 1 }
		XCTAssertEqual(1, activityProvider.runningCount)
		vault.provider.release()
		await awaitWorkflows(of: vault)
	}

	func testVaultWhoseUploadsTheSystemFinishesNeverAsksForTime() async throws {
		let vault = try makeVault(usesTimeKeeper: false)
		let file = try makeFile("File", in: vault)
		let failedFile = try makeFile("Failed", in: vault)
		let pausedFile = try makeFile("Paused", in: vault)
		try seedRecord(of: failedFile, error: NSFileProviderError(.serverUnreachable), in: vault)
		try seedRecord(of: pausedFile, error: UploadPauseError.outOfTime, in: vault)

		try save(file, in: vault)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		XCTAssertEqual(0, activityProvider.requestCount)
		vault.provider.release()
		await awaitWorkflows(of: vault)

		XCTAssertEqual(["/File Edit of File"], vault.provider.uploads, "A save continued other uploads")
	}

	// MARK: - Process Activity

	/// iOS runs the block on a thread of its own, and once more when the time runs out. The activity lasts until both calls returned.
	func testProcessActivityLastsUntilItEnds() async {
		let (activity, block) = beginProcessActivity { XCTFail("Expired") }
		let hasReturned = OSAllocatedUnfairLock(initialState: false)
		DispatchQueue.global().async {
			block(false)
			hasReturned.withLock { $0 = true }
		}
		try? await Task.sleep(for: .milliseconds(100))
		XCTAssertFalse(hasReturned.withLock { $0 }, "iOS could suspend the process")

		activity.end()
		activity.end()
		await waitUntil("the block returned") { hasReturned.withLock { $0 } }

		// Too late to matter.
		await run { block(true) }
	}

	func testProcessActivityReportsItsExpiryBeforeTheBlockReturns() async {
		for isRefused in [false, true] {
			var expirationCount = 0
			let (_, block) = beginProcessActivity { expirationCount += 1 }
			let returned = XCTestExpectation(description: "The block returned")
			if isRefused {
				returned.fulfill()
			} else {
				DispatchQueue.global().async {
					block(false)
					returned.fulfill()
				}
			}
			await run { block(true) }
			XCTAssertEqual(1, expirationCount)
			await fulfillment(of: [returned], timeout: 120)
		}
	}

	private func beginProcessActivity(onExpiration: @escaping @MainActor () -> Void) -> (ExpiringActivity, @Sendable (Bool) -> Void) {
		let block = OSAllocatedUnfairLock<(@Sendable (Bool) -> Void)?>(initialState: nil)
		let activity = ProcessActivityProvider(performExpiringActivity: { _, body in block.withLock { $0 = body } }).beginActivity(onExpiration: onExpiration)
		return (activity, block.withLock { $0! })
	}

	private func run(_ body: @escaping @Sendable () -> Void) async {
		await withCheckedContinuation { continuation in
			DispatchQueue.global().async {
				body()
				continuation.resume()
			}
		}
	}
}
