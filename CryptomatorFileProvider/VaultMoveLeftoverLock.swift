//
//  VaultMoveLeftoverLock.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import os

/**
 Pauses folder deletes, renames and moves in a vault while a move may have left a reference to the moved folder's directory at its source.

 An entry is written with the move's receipt at the move's commit point and removed once the move returns cleanly or a cleanup resolves the receipt. While the vault has an entry, a folder delete, rename or move runs the cleanup first and proceeds only once no entry is left. A cleanup's `.resolved` speaks only for its receipt's source. If that leftover was renamed or moved away, the cleanup finds the source gone and resolves although two references to the moved directory remain, and deleting either one erases the other's content.

 Admissions, folder moves, folder deletes, cleanups and the maintenance hold run one at a time, in FIFO order, on one mutex per vault. One instance serves a vault for the life of the process, so the mutex spans adapter generations. A generation's token gates everything it does, so an evicted adapter's queued work never reaches the cloud and never removes a receipt that the active provider's directory-ID cache still needs.
 */
@MainActor
final class VaultMoveLeftoverLock {
	struct AdmissionTicket {
		fileprivate let ticket: FIFOMutex.Ticket
		fileprivate let token: UUID
	}

	private struct Activation: Sendable {
		let token: UUID
		let provider: VaultProvider
		let maintenanceFlag: @Sendable () -> Bool
	}

	nonisolated let binding: MoveLeftoverLockBinding
	private nonisolated let manager: MoveLeftoverLockManager
	private nonisolated let activation = OSAllocatedUnfairLock<Activation?>(initialState: nil)
	private let mutex = FIFOMutex()
	private var pendingAdmissions = 0

	nonisolated init(binding: MoveLeftoverLockBinding, manager: MoveLeftoverLockManager = MoveLeftoverLockDBManager()) {
		self.binding = binding
		self.manager = manager
	}

	// MARK: Generations

	/// - Parameter maintenanceFlag: Reads the vault's durable maintenance flag, and answers `true` if that read fails.
	nonisolated func activate(token: UUID, provider: VaultProvider, maintenanceFlag: @escaping @Sendable () -> Bool) {
		activation.withLock { $0 = Activation(token: token, provider: provider, maintenanceFlag: maintenanceFlag) }
	}

	nonisolated func deactivate(token: UUID) {
		activation.withLock { activation in
			if activation?.token == token {
				activation = nil
			}
		}
	}

	nonisolated var hasActiveProvider: Bool {
		activation.withLock { $0 != nil }
	}

	private nonisolated func activeActivation() -> Activation? {
		activation.withLock { $0 }
	}

	private nonisolated func isActive(_ token: UUID) -> Bool {
		activeActivation()?.token == token
	}

	/// Checks the token again after the maintenance read, because the manager can evict the generation during that read.
	private func usableActivation(for token: UUID) -> Activation? {
		guard let activation = activeActivation(), activation.token == token, !activation.maintenanceFlag(), isActive(token) else {
			return nil
		}
		return activation
	}

	// MARK: Cleanup

	func cleanUp() async -> MoveLeftoverCleanupOutcome {
		do {
			return try await mutex.withTicket(mutex.reserve()) {
				await runCleanUpHoldingMutex()
			}
		} catch {
			return .failed
		}
	}

	@discardableResult
	nonisolated func scheduleCleanUp() -> Task<Void, Never> {
		Task { @MainActor in
			_ = await self.cleanUp()
		}
	}

	private func runCleanUpHoldingMutex() async -> MoveLeftoverCleanupOutcome {
		let entries: [MoveLeftoverLockEntry]
		do {
			entries = try manager.entriesWithReceipts(accountUID: binding.accountUID, vaultPath: binding.vaultPath)
		} catch {
			DDLogError("Reading the move leftover locks failed with error: \(error)")
			return .failed
		}
		guard !entries.isEmpty else {
			return .noEntries
		}
		guard let activation = activeActivation() else {
			DDLogInfo("Skipped the move leftover cleanup, because the vault has no active provider")
			return .failed
		}
		guard !activation.maintenanceFlag() else {
			DDLogInfo("Skipped the move leftover cleanup, because the vault is in maintenance")
			return .failed
		}
		var failed = false
		for entry in entries {
			let succeeded = await cleanUp(entry, through: activation)
			failed = failed || !succeeded
		}
		do {
			if try manager.entries(accountUID: binding.accountUID, vaultPath: binding.vaultPath).isEmpty {
				return .noEntries
			}
		} catch {
			DDLogError("Reading the move leftover locks failed with error: \(error)")
			return .failed
		}
		return failed ? .failed : .entriesRemain
	}

	/// - Returns: `false` if the provider was evicted, the cleanup threw or the entry's removal failed, which fails the pass.
	private func cleanUp(_ entry: MoveLeftoverLockEntry, through activation: Activation) async -> Bool {
		let receipt: VaultMoveReceipt
		do {
			receipt = try JSONDecoder().decode(VaultMoveReceipt.self, from: entry.receipt)
		} catch {
			DDLogError("Decoding the receipt of move leftover lock \(entry.operationID) failed with error: \(error), so it stays in place")
			return true
		}
		// Locking or unlocking evicts the provider without cancelling this pass, so an evicted provider sends no further cleanup.
		guard isActive(activation.token) else {
			DDLogInfo("Skipped cleaning up move leftover lock \(entry.operationID), because its provider was evicted")
			return false
		}
		let result: VaultMoveCleanupResult
		do {
			result = try await activation.provider.cleanupMoveSource(receipt)
		} catch {
			DDLogError("Cleaning up move leftover lock \(entry.operationID) failed with error: \(error), so it stays in place")
			return false
		}
		// An evicted provider's result fails the pass, whatever it was. Another provider's directory-ID cache may still name a source it cleaned up, so only the active provider's own cleanup removes an entry.
		guard isActive(activation.token) else {
			DDLogInfo("Move leftover lock \(entry.operationID) was checked by an evicted provider, so it stays in place")
			return false
		}
		guard result == .resolved else {
			DDLogInfo("Move leftover lock \(entry.operationID) is unresolved, so it stays in place")
			return true
		}
		do {
			try manager.removeEntry(operationID: entry.operationID, accountUID: binding.accountUID, vaultPath: binding.vaultPath)
			DDLogInfo("Cleaned up move leftover lock \(entry.operationID)")
			return true
		} catch {
			DDLogError("Removing move leftover lock \(entry.operationID) failed with error: \(error), so it stays in place")
			return false
		}
	}

	/// Checks the generation again after the cleanup, because the vault may have been locked or unlocked while it ran.
	private func authorizedActivation(for token: UUID) async -> Activation? {
		guard usableActivation(for: token) != nil, await runCleanUpHoldingMutex() == .noEntries else {
			return nil
		}
		return usableActivation(for: token)
	}

	// MARK: Folder Mutations

	/// Whether a folder operation in the vault has to wait for its admission, because the vault may have an entry or an earlier admission still waits.
	func requiresAdmission() -> Bool {
		guard pendingAdmissions == 0, let entries = try? manager.entries(accountUID: binding.accountUID, vaultPath: binding.vaultPath) else {
			return true
		}
		return !entries.isEmpty
	}

	/// Reserves the admission's place in the mutex at once, so that admissions keep their submission order whichever task starts first.
	func reserveAdmission(token: UUID) -> AdmissionTicket {
		pendingAdmissions += 1
		return AdmissionTicket(ticket: mutex.reserve(), token: token)
	}

	/**
	 Waits for the admission's turn and calls `body` with whether the folder operation may proceed. `body` runs holding the mutex, so that its local write happens in submission order.

	 `body` gets `false` for an evicted generation, a vault in maintenance, or a cleanup that leaves an entry or fails.
	 */
	func withAdmission(_ admission: AdmissionTicket, _ body: (Bool) throws -> Void) async throws {
		defer {
			pendingAdmissions -= 1
		}
		try await mutex.withTicket(admission.ticket) {
			let isGranted = await authorizedActivation(for: admission.token) != nil
			try body(isGranted)
		}
	}

	/// Runs a folder mutation in the cloud holding the mutex, after the same checks as an admission, so that the check and the mutation form one critical section.
	func withFolderMutation<T>(token: UUID, refusal: MoveLeftoverLockError, _ body: (VaultProvider) async throws -> T) async throws -> T {
		try await mutex.withTicket(mutex.reserve()) {
			guard let activation = await authorizedActivation(for: token) else {
				DDLogInfo("Refused a folder mutation, because a move may have left leftovers in this vault")
				throw refusal
			}
			return try await body(activation.provider)
		}
	}

	/**
	 Moves a folder through the generation's provider, and writes an entry with the move's receipt at its commit point.

	 - Parameter checkBeforeMoving: Runs once the move holds its turn. An error that it throws ends the move before the move itself sends anything.
	 - Throws: `MoveLeftoverLockError.folderMoveLocked` for a move that an admission would refuse. `FolderMoveError.committed` for an error after the commit point, and the error of the check or the provider unchanged for one before it. A move that throws `CloudProviderError.moveCompletedWithSourceRemaining` returns normally, because its target is usable.
	 */
	func moveFolder(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath, name: String, token: UUID, checkBeforeMoving: () throws -> Void) async throws {
		let committedOperationID = OSAllocatedUnfairLock<String?>(initialState: nil)
		var keepsEntry = false
		defer {
			if keepsEntry {
				scheduleCleanUp()
			}
		}
		let manager = manager
		let binding = binding
		try await withFolderMutation(token: token, refusal: .folderMoveLocked(name: name)) { provider in
			try checkBeforeMoving()
			do {
				try await provider.moveFolder(from: sourceCloudPath, to: targetCloudPath) { receipt in
					let encodedReceipt = try JSONEncoder().encode(receipt)
					let operationID = try manager.addEntry(accountUID: binding.accountUID, vaultPath: binding.vaultPath, receipt: encodedReceipt)
					committedOperationID.withLock { $0 = operationID }
				}
			} catch CloudProviderError.moveCompletedWithSourceRemaining {
				keepsEntry = committedOperationID.withLock { $0 } != nil
				return
			} catch {
				guard committedOperationID.withLock({ $0 }) != nil else {
					throw error
				}
				keepsEntry = true
				throw FolderMoveError.committed(underlying: error)
			}
			guard let operationID = committedOperationID.withLock({ $0 }) else {
				return
			}
			guard isActive(token) else {
				DDLogInfo("Kept move leftover lock \(operationID), because its move's adapter was evicted")
				keepsEntry = true
				return
			}
			do {
				try manager.removeEntry(operationID: operationID, accountUID: binding.accountUID, vaultPath: binding.vaultPath)
			} catch {
				DDLogError("Removing move leftover lock \(operationID) failed with error: \(error), so it stays in place")
				keepsEntry = true
			}
		}
	}

	// MARK: Maintenance

	/// Sets the maintenance flag holding the mutex, so that it waits for running folder moves, folder deletes and cleanups, and every later one finds the flag set.
	func drainForMaintenance(_ setFlag: () throws -> Void) async throws {
		try await mutex.withTicket(mutex.reserve()) {
			try setFlag()
		}
	}
}

struct MoveLeftoverLockGeneration: Sendable {
	let lock: VaultMoveLeftoverLock
	let token: UUID
}

enum MoveLeftoverCleanupOutcome {
	case noEntries
	case entriesRemain
	case failed
}

enum FolderMoveError: Error {
	/// The move failed after its commit point, so its entry stays until a cleanup resolves it.
	case committed(underlying: Error)
}

enum MoveLeftoverLockError: Error, LocalizedError, CustomStringConvertible {
	case folderDeletionLocked(name: String)
	case folderMoveLocked(name: String)
	case missingVaultProvider

	/// Leaves out the cleartext folder name, because logs interpolate the error.
	var description: String {
		switch self {
		case .folderDeletionLocked:
			return "folderDeletionLocked"
		case .folderMoveLocked:
			return "folderMoveLocked"
		case .missingVaultProvider:
			return "missingVaultProvider"
		}
	}

	var errorDescription: String? {
		switch self {
		case let .folderDeletionLocked(name):
			return String(format: LocalizedString.getValue("fileProvider.error.moveLeftoverLock"), name)
		case let .folderMoveLocked(name):
			return String(format: LocalizedString.getValue("fileProvider.error.moveLeftoverLock.move"), name)
		case .missingVaultProvider:
			return nil
		}
	}
}

/// Grants one holder at a time in FIFO order. Unlike `ConcurrencyLimiter`, a holder reserves its place synchronously, before it awaits its turn.
@MainActor
final class FIFOMutex {
	@MainActor
	final class Ticket {
		fileprivate var isGranted = false
		fileprivate var continuation: CheckedContinuation<Void, Error>?
	}

	private var holder: Ticket?
	private var waitingTickets = [Ticket]()

	nonisolated init() {}

	func reserve() -> Ticket {
		let ticket = Ticket()
		if holder == nil {
			holder = ticket
			ticket.isGranted = true
		} else {
			waitingTickets.append(ticket)
		}
		return ticket
	}

	/// Waits for the ticket's turn and releases the ticket on every exit, also when the wait is cancelled.
	func withTicket<T>(_ ticket: Ticket, _ body: () async throws -> T) async throws -> T {
		defer {
			release(ticket)
		}
		try await wait(ticket)
		return try await body()
	}

	private func wait(_ ticket: Ticket) async throws {
		guard !ticket.isGranted else {
			return
		}
		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				if ticket.isGranted {
					continuation.resume()
				} else if Task.isCancelled {
					removeWaitingTicket(ticket)
					continuation.resume(throwing: CancellationError())
				} else {
					ticket.continuation = continuation
				}
			}
		} onCancel: {
			Task { @MainActor in
				self.cancelWaiting(ticket)
			}
		}
	}

	private func cancelWaiting(_ ticket: Ticket) {
		guard removeWaitingTicket(ticket) else {
			return
		}
		ticket.continuation?.resume(throwing: CancellationError())
		ticket.continuation = nil
	}

	@discardableResult
	private func removeWaitingTicket(_ ticket: Ticket) -> Bool {
		guard let index = waitingTickets.firstIndex(where: { $0 === ticket }) else {
			return false
		}
		waitingTickets.remove(at: index)
		return true
	}

	/// Idempotent, and removes a ticket that still waits.
	func release(_ ticket: Ticket) {
		if holder === ticket {
			holder = nil
			grantNext()
		} else {
			cancelWaiting(ticket)
		}
	}

	private func grantNext() {
		guard !waitingTickets.isEmpty else {
			return
		}
		let next = waitingTickets.removeFirst()
		holder = next
		next.isGranted = true
		next.continuation?.resume()
		next.continuation = nil
	}
}
