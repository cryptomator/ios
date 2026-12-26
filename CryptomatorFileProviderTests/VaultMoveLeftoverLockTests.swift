//
//  VaultMoveLeftoverLockTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import os
import XCTest
@testable import CryptomatorFileProvider

class VaultMoveLeftoverLockTests: CloudTaskExecutorTestCase {
	var provider: VaultProviderMock!
	var lock: VaultMoveLeftoverLock!
	var generation: MoveLeftoverLockGeneration!

	override func setUp() async throws {
		try await super.setUp()
		provider = VaultProviderMock()
		lock = createMoveLeftoverLock()
		generation = activateGeneration(of: lock, provider: provider)
	}

	private func moveFolder(token: UUID? = nil, checkBeforeMoving: () throws -> Void = {}) async throws {
		try await lock.moveFolder(from: CloudPath("/a"), to: CloudPath("/b"), name: "a", token: token ?? generation.token, checkBeforeMoving: checkBeforeMoving)
	}

	// MARK: Moves

	func testMoveFailingBeforeCommitWritesNoEntry() async throws {
		provider.responses.moveFolder = { _, _, _ in
			throw CloudProviderError.noInternetConnection
		}
		await XCTAssertThrowsAsyncError(try await moveFolder()) { error in
			XCTAssertEqual(.noInternetConnection, error as? CloudProviderError)
		}
		XCTAssert(moveLeftoverLockManagerMock.calls.isEmpty)
	}

	func testEntryIsWrittenAtCommitBeforeCopying() async throws {
		let manager = try XCTUnwrap(moveLeftoverLockManagerMock)
		let entriesAtCopy = OSAllocatedUnfairLock(initialState: -1)
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			entriesAtCopy.withLock { $0 = manager.storedOperationIDs.count }
		}
		try await moveFolder()
		XCTAssertEqual(1, entriesAtCopy.withLock { $0 })
		XCTAssertEqual(["addEntry", "removeEntry"], moveLeftoverLockManagerMock.calls)
	}

	func testErrorAfterCommitKeepsEntry() async throws {
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.noInternetConnection
		}
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		await XCTAssertThrowsAsyncError(try await moveFolder()) { error in
			guard case let FolderMoveError.committed(underlying) = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
			XCTAssertEqual(.noInternetConnection, underlying as? CloudProviderError)
		}
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testFailedEntryWriteFailsMoveBeforeCopying() async throws {
		moveLeftoverLockManagerMock.failAddEntry(with: CloudTaskTestError.correctPassthrough)
		let copied = OSAllocatedUnfairLock(initialState: false)
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			copied.withLock { $0 = true }
		}
		await XCTAssertThrowsAsyncError(try await moveFolder()) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(copied.withLock { $0 })
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	// MARK: Cleanup Outcomes

	func testUnresolvedCleanupKeepsEntry() async {
		moveLeftoverLockManagerMock.seedEntry()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.entriesRemain, outcome)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testThrownCleanupKeepsEntryAndFails() async {
		moveLeftoverLockManagerMock.seedEntry()
		provider.responses.cleanupMoveSource = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.failed, outcome)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testUndecodableReceiptKeepsOnlyItsEntry() async {
		let undecodable = moveLeftoverLockManagerMock.seedEntry(receipt: Data("not a receipt".utf8))
		moveLeftoverLockManagerMock.seedEntry()
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.entriesRemain, outcome)
		XCTAssertEqual([undecodable], moveLeftoverLockManagerMock.storedOperationIDs)
	}

	func testCleanupWithoutActiveProviderKeepsEntries() async {
		moveLeftoverLockManagerMock.seedEntry()
		let outcome = await createMoveLeftoverLock().cleanUp()
		XCTAssertEqual(.failed, outcome)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testCleanupInMaintenanceKeepsEntries() async {
		moveLeftoverLockManagerMock.seedEntry()
		let lock = createMoveLeftoverLock()
		_ = activateGeneration(of: lock, provider: provider) { true }
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.failed, outcome)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
		XCTAssert(provider.calls.isEmpty)
	}

	func testMixedPassFailsAndKeepsOnlyThrownEntry() async {
		moveLeftoverLockManagerMock.seedEntry(receipt: VaultProviderMock.encodedReceipt(sourceName: "resolves"))
		let throwing = moveLeftoverLockManagerMock.seedEntry(receipt: VaultProviderMock.encodedReceipt(sourceName: "throws"))
		provider.responses.cleanupMoveSource = { receipt in
			guard receipt == VaultProviderMock.receipt(sourceName: "resolves") else {
				throw CloudProviderError.noInternetConnection
			}
			return .resolved
		}
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.failed, outcome)
		XCTAssertEqual([throwing], moveLeftoverLockManagerMock.storedOperationIDs)
	}

	func testEntryResolvedByEvictedProviderStaysUntilActiveProviderResolvesIt() async {
		let lock: VaultMoveLeftoverLock = self.lock
		moveLeftoverLockManagerMock.seedEntry()
		let newProvider = VaultProviderMock()
		let evictedToken = generation.token
		provider.responses.cleanupMoveSource = { _ in
			lock.deactivate(token: evictedToken)
			lock.activate(token: UUID(), provider: newProvider) { false }
			return .resolved
		}
		let firstOutcome = await lock.cleanUp()
		XCTAssertEqual(.failed, firstOutcome)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)

		let secondOutcome = await lock.cleanUp()
		XCTAssertEqual(.noEntries, secondOutcome)
		XCTAssertEqual([VaultProviderMock.receipt()], newProvider.cleanedUpReceipts)
	}

	func testResolvedEntryWhoseRemovalFailedFailsCleanup() async {
		moveLeftoverLockManagerMock.seedEntry()
		moveLeftoverLockManagerMock.failRemoveEntry(with: CloudTaskTestError.correctPassthrough)
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.failed, outcome)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testCleanupStopsOnceItsProviderIsEvicted() async {
		let lock: VaultMoveLeftoverLock = self.lock
		moveLeftoverLockManagerMock.seedEntry(receipt: VaultProviderMock.encodedReceipt(sourceName: "first"))
		moveLeftoverLockManagerMock.seedEntry(receipt: VaultProviderMock.encodedReceipt(sourceName: "second"))
		let evictedToken = generation.token
		provider.responses.cleanupMoveSource = { _ in
			lock.deactivate(token: evictedToken)
			return .resolved
		}
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.failed, outcome)
		XCTAssertEqual([VaultProviderMock.receipt(sourceName: "first")], provider.cleanedUpReceipts)
		XCTAssertEqual(2, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testEvictionDuringUnresolvedCleanupOfOnlyEntryFails() async {
		let lock: VaultMoveLeftoverLock = self.lock
		moveLeftoverLockManagerMock.seedEntry()
		let evictedToken = generation.token
		provider.responses.cleanupMoveSource = { _ in
			lock.deactivate(token: evictedToken)
			return .unresolved
		}
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.failed, outcome)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	// MARK: Mutex

	func testCleanupWaitsForMoveSuspendedBeforeCommit() async throws {
		try await assertCleanupWaitsForMove(suspendingAfterCommit: false)
	}

	func testCleanupWaitsForMoveSuspendedAfterCommit() async throws {
		try await assertCleanupWaitsForMove(suspendingAfterCommit: true)
	}

	/// The move fails after its commit point, so its entry is left for the cleanup to read.
	private func assertCleanupWaitsForMove(suspendingAfterCommit: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
		let moveSuspended = XCTestExpectation(description: "Move suspended")
		let releaseMove = OneShotSignal<Void>()
		provider.responses.moveFolder = { _, _, onCommit in
			if suspendingAfterCommit {
				try await onCommit(VaultProviderMock.receipt())
			}
			moveSuspended.fulfill()
			try await releaseMove.value
			if !suspendingAfterCommit {
				try await onCommit(VaultProviderMock.receipt())
			}
			throw CloudProviderError.noInternetConnection
		}
		let move = Task {
			try await moveFolder()
		}
		await fulfillment(of: [moveSuspended], timeout: 120.0)
		let cleanup = Task {
			await lock.cleanUp()
		}
		await assertStaysBlocked { _ = await cleanup.value }
		releaseMove.fulfill(())
		_ = try? await move.value
		let outcome = await cleanup.value
		XCTAssertEqual(.noEntries, outcome, file: file, line: line)
		XCTAssertEqual(["moveFolder /a /b", "cleanupMoveSource"], provider.calls, file: file, line: line)
		XCTAssertFalse(provider.overlapDetected, file: file, line: line)
	}

	func testMoveWaitsForRunningCleanup() async throws {
		moveLeftoverLockManagerMock.seedEntry()
		let cleanupStarted = XCTestExpectation(description: "Cleanup started")
		let releaseCleanup = OneShotSignal<Void>()
		provider.responses.cleanupMoveSource = { _ in
			cleanupStarted.fulfill()
			try await releaseCleanup.value
			return .resolved
		}
		lock.scheduleCleanUp()
		await fulfillment(of: [cleanupStarted], timeout: 120.0)
		let move = Task {
			try await moveFolder()
		}
		await assertStaysBlocked { try await move.value }
		releaseCleanup.fulfill(())
		try await move.value
		XCTAssertEqual(["cleanupMoveSource", "moveFolder /a /b"], provider.calls)
		XCTAssertFalse(provider.overlapDetected)
	}

	func testMoveIsCheckedOnceItHoldsItsTurn() async throws {
		moveLeftoverLockManagerMock.seedEntry()
		let cleanupStarted = XCTestExpectation(description: "Cleanup started")
		let releaseCleanup = OneShotSignal<Void>()
		provider.responses.cleanupMoveSource = { _ in
			cleanupStarted.fulfill()
			try await releaseCleanup.value
			return .resolved
		}
		lock.scheduleCleanUp()
		await fulfillment(of: [cleanupStarted], timeout: 120.0)
		let isRefused = OSAllocatedUnfairLock(initialState: false)
		let moveStarted = XCTestExpectation(description: "Move started")
		let move = Task {
			// Runs on the main actor up to the wait for its turn, so the fulfillment below resumes only after that.
			moveStarted.fulfill()
			try await moveFolder {
				if isRefused.withLock({ $0 }) {
					throw CloudProviderError.invalidPath
				}
			}
		}
		await fulfillment(of: [moveStarted], timeout: 120.0)
		await assertStaysBlocked { try await move.value }
		isRefused.withLock { $0 = true }
		releaseCleanup.fulfill(())

		await XCTAssertThrowsAsyncError(try await move.value) { error in
			XCTAssertEqual(.invalidPath, error as? CloudProviderError)
		}
		XCTAssertEqual(["cleanupMoveSource"], provider.calls)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	func testFolderMutationsOfTwoGenerationsNeverOverlap() async throws {
		let lock: VaultMoveLeftoverLock = self.lock
		let moveStarted = XCTestExpectation(description: "Move started")
		let releaseMove = OneShotSignal<Void>()
		provider.responses.moveFolder = { _, _, onCommit in
			moveStarted.fulfill()
			try await releaseMove.value
			try await onCommit(VaultProviderMock.receipt())
		}
		let move = Task {
			try await moveFolder()
		}
		await fulfillment(of: [moveStarted], timeout: 120.0)
		let newProvider = VaultProviderMock()
		let newGeneration = activateGeneration(of: lock, provider: newProvider)
		let deletion = Task {
			try await lock.withFolderMutation(token: newGeneration.token, refusal: .folderDeletionLocked(name: "a")) { provider in
				try await provider.deleteFolder(at: CloudPath("/a"))
			}
		}
		await assertStaysBlocked { try await deletion.value }
		releaseMove.fulfill(())
		try await move.value
		try await deletion.value
		XCTAssertEqual(["deleteFolder /a"], newProvider.calls.filter { $0.hasPrefix("deleteFolder") })
	}

	func testWaitersRunInReservationOrder() async throws {
		let lock: VaultMoveLeftoverLock = self.lock
		let firstAdmission = lock.reserveAdmission(token: generation.token)
		let secondAdmission = lock.reserveAdmission(token: generation.token)
		let thirdAdmission = lock.reserveAdmission(token: generation.token)
		let order = OSAllocatedUnfairLock(initialState: [Int]())
		// Started in reverse order, but granted in the order of reservation.
		let tasks = [(3, thirdAdmission), (2, secondAdmission), (1, firstAdmission)].map { number, admission in
			Task {
				try await lock.withAdmission(admission) { _ in
					order.withLock { $0.append(number) }
				}
			}
		}
		for task in tasks {
			try await task.value
		}
		XCTAssertEqual([1, 2, 3], order.withLock { $0 })
	}

	func testCancelledWaiterLeavesQueue() async throws {
		let lock: VaultMoveLeftoverLock = self.lock
		let firstAdmission = lock.reserveAdmission(token: generation.token)
		let cancelledCleanup = Task {
			await lock.cleanUp()
		}
		await assertStaysBlocked { _ = await cancelledCleanup.value }
		cancelledCleanup.cancel()
		let cancelledOutcome = await cancelledCleanup.value
		XCTAssertEqual(.failed, cancelledOutcome)
		try await lock.withAdmission(firstAdmission) { _ in }
		await assertFinishes {
			try await lock.drainForMaintenance {}
		}
	}

	// MARK: Generations

	func testStaleDeactivationKeepsActiveProvider() {
		let newGeneration = activateGeneration(of: lock, provider: VaultProviderMock())
		lock.deactivate(token: generation.token)
		XCTAssert(lock.hasActiveProvider)
		lock.deactivate(token: newGeneration.token)
		XCTAssertFalse(lock.hasActiveProvider)
	}

	func testFolderMutationWithStaleTokenIsRefused() async {
		_ = activateGeneration(of: lock, provider: VaultProviderMock())
		await XCTAssertThrowsAsyncError(try await lock.withFolderMutation(token: generation.token, refusal: .folderDeletionLocked(name: "a")) { _ in }) { error in
			guard case MoveLeftoverLockError.folderDeletionLocked(name: "a") = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
	}

	func testCleanMoveWithStaleTokenKeepsEntryForActiveProvider() async throws {
		let lock: VaultMoveLeftoverLock = self.lock
		let newProvider = VaultProviderMock()
		let cleanedUp = XCTestExpectation(description: "Active provider cleaned up")
		newProvider.responses.cleanupMoveSource = { _ in
			cleanedUp.fulfill()
			return .resolved
		}
		let evictedToken = generation.token
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			lock.deactivate(token: evictedToken)
			lock.activate(token: UUID(), provider: newProvider) { false }
		}
		try await moveFolder()
		XCTAssertEqual(["addEntry"], moveLeftoverLockManagerMock.calls)
		await fulfillment(of: [cleanedUp], timeout: 120.0)
		let outcome = await lock.cleanUp()
		XCTAssertEqual(.noEntries, outcome)
		XCTAssertEqual(["addEntry", "removeEntry"], moveLeftoverLockManagerMock.calls)
	}

	func testAdmissionOfEvictedGenerationIsRefused() async throws {
		let heldAdmission = lock.reserveAdmission(token: generation.token)
		let evictedAdmission = lock.reserveAdmission(token: generation.token)
		lock.deactivate(token: generation.token)
		_ = activateGeneration(of: lock, provider: provider)
		try await lock.withAdmission(heldAdmission) { _ in }
		let isGranted = OSAllocatedUnfairLock<Bool?>(initialState: nil)
		try await lock.withAdmission(evictedAdmission) { granted in
			isGranted.withLock { $0 = granted }
		}
		XCTAssertEqual(false, isGranted.withLock { $0 })
	}

	func testAdmissionEvictedWhileItsCleanupRanIsRefused() async throws {
		evictGenerationOnEntryRemoval()
		let admission = lock.reserveAdmission(token: generation.token)
		let isGranted = OSAllocatedUnfairLock<Bool?>(initialState: nil)
		try await lock.withAdmission(admission) { granted in
			isGranted.withLock { $0 = granted }
		}
		XCTAssertEqual(false, isGranted.withLock { $0 })
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	func testFolderMutationEvictedWhileItsCleanupRanIsRefused() async {
		evictGenerationOnEntryRemoval()
		await XCTAssertThrowsAsyncError(try await lock.withFolderMutation(token: generation.token, refusal: .folderDeletionLocked(name: "a")) { provider in
			try await provider.deleteFolder(at: CloudPath("/a"))
		})
		XCTAssertEqual(["cleanupMoveSource"], provider.calls)
	}

	/// Seeds an entry whose cleanup resolves, and evicts the generation once the entry is removed, after the cleanup's last token check.
	private func evictGenerationOnEntryRemoval() {
		let lock: VaultMoveLeftoverLock = self.lock
		let evictedToken = generation.token
		moveLeftoverLockManagerMock.seedEntry()
		moveLeftoverLockManagerMock.onRemoveEntry {
			lock.deactivate(token: evictedToken)
		}
	}

	func testGenerationEvictedDuringFinalMaintenanceReadIsRefused() async throws {
		let lock = createMoveLeftoverLock()
		let token = UUID()
		let maintenanceReads = OSAllocatedUnfairLock(initialState: 0)
		lock.activate(token: token, provider: provider) {
			// The admission reads the flag before and after its cleanup; the manager evicts the generation during the second read.
			if maintenanceReads.withLock({ reads in
				reads += 1
				return reads
			}) == 2 {
				lock.deactivate(token: token)
			}
			return false
		}
		let admission = lock.reserveAdmission(token: token)
		let isGranted = OSAllocatedUnfairLock<Bool?>(initialState: nil)
		try await lock.withAdmission(admission) { granted in
			isGranted.withLock { $0 = granted }
		}
		XCTAssertEqual(2, maintenanceReads.withLock { $0 })
		XCTAssertEqual(false, isGranted.withLock { $0 })
	}

	func testErrorDescriptionLeavesOutFolderName() {
		for error in [MoveLeftoverLockError.folderDeletionLocked(name: "Secret Folder"), .folderMoveLocked(name: "Secret Folder")] {
			XCTAssertFalse("\(error)".contains("Secret Folder"))
		}
	}

	func testLockKeysKeepUnicodeNormalizationsApart() {
		let nfc = MoveLeftoverLockKey(MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Caf\u{E9}")))
		let nfd = MoveLeftoverLockKey(MoveLeftoverLockBinding(accountUID: "S3Account", vaultPath: CloudPath("/Cafe\u{301}")))
		XCTAssertNotEqual(nfc, nfd)
	}
}
