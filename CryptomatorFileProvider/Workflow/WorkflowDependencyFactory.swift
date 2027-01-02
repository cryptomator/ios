//
//  WorkflowDependencyFactory.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 30.03.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation
import os

/**
 Workflow Dependency Factory

 The workflow dependency factory holds a collection of currently running/pending tasks allowing it to create a dependency graph between such tasks. This prevents, for example, that a file is uploaded before the folder that holds it is created.

 In case of such dependent tasks, it is required to invoke this factory in the correct order.

 All adapters of a vault share one factory, because an adapter that a lock evicted can still work on the same items as the next one.
 */
@MainActor
final class WorkflowDependencyFactory {
	typealias Registry = [LockKey: [Int: OneShotSignal<Void>]]

	/// Counts across all vaults, because their lines share one log.
	private static var lastLockNumber = 0

	private(set) var readers = Registry()
	private(set) var writers = Registry()
	/// The registered moves and deletions by lock number.
	private(set) var itemChanges = [Int: ItemChange]()
	nonisolated let waitingDeletions = WaitingDeletions()

	nonisolated init() {}

	/**
	 The workflow waits on every writer registered on the item, its places and the folders above it, and a writing workflow also on every reader registered on the item and its places. It registers itself on the item and its places with the passed lock type and as a reader on the folders.
	 */
	func createDependencies(for scope: LockScope, lockType: LockType, changeKind: ItemChange.Kind? = nil) -> WorkflowDependency {
		let registrations = createRegistrations(for: scope, lockType: lockType)
		var predecessors = [Int: OneShotSignal<Void>]()
		for registration in registrations {
			predecessors.merge(writers[registration.key] ?? [:]) { current, _ in current }
			if registration.lockType == .write {
				predecessors.merge(readers[registration.key] ?? [:]) { current, _ in current }
			}
		}
		Self.lastLockNumber += 1
		let lockNumber = Self.lastLockNumber
		let completion = OneShotSignal<Void>()
		for registration in registrations {
			updateRegistry(for: registration.lockType) { $0[registration.key, default: [:]][lockNumber] = completion }
		}
		if let changeKind = changeKind {
			itemChanges[lockNumber] = ItemChange(itemID: scope.itemID, kind: changeKind, predecessorLockNumbers: Set(predecessors.keys))
		}
		return WorkflowDependency(lockNumber: lockNumber, lockType: lockType, predecessors: predecessors, completion: completion, registrations: registrations, factory: self)
	}

	/// Whether a move of the item holds its locks or waits for them. A move of a folder above the item doesn't count.
	func hasMove(ofItemWithID id: Int64) -> Bool {
		return itemChanges.values.contains { $0.itemID == id && $0.kind != .deletion }
	}

	/// The items with a move that was registered before the lock and that still holds its locks or waits for them.
	func getIDsOfItems(withMoveRegisteredBefore lockNumber: Int) -> Set<Int64> {
		return Set(itemChanges.filter { $0.key < lockNumber && $0.value.kind != .deletion }.map(\.value.itemID))
	}

	/// Whether the move that wrote the item's record waits for the lock. The cloud then still holds the item where that record starts. Only valid while the lock is held, because a move that waited for it still counts afterwards.
	fileprivate func hasRecordedMove(ofItemWithID id: Int64, waitingFor lockNumber: Int) -> Bool {
		return itemChanges.values.contains { $0.itemID == id && $0.kind == .move && $0.predecessorLockNumbers.contains(lockNumber) }
	}

	/// Whether a deletion of the item, or the confirmation of one, holds its locks or waits for them. A deletion of a folder above the item doesn't count.
	func hasDeletion(ofItemWithID id: Int64) -> Bool {
		return itemChanges.values.contains { $0.itemID == id && $0.kind == .deletion }
	}

	fileprivate func unregister(lockNumber: Int, registrations: Set<LockRegistration>) {
		itemChanges[lockNumber] = nil
		for registration in registrations {
			updateRegistry(for: registration.lockType) { registry in
				registry[registration.key]?[lockNumber] = nil
				if registry[registration.key]?.isEmpty == true {
					registry[registration.key] = nil
				}
			}
		}
	}

	private func createRegistrations(for scope: LockScope, lockType: LockType) -> Set<LockRegistration> {
		let lockedKeys = [.item(scope.itemID)] + scope.itemPlaces.map(LockKey.place)
		return Set(lockedKeys.map { LockRegistration(key: $0, lockType: lockType) } + scope.folderIDs.map { LockRegistration(key: .item($0), lockType: .read) })
	}

	private func updateRegistry(for lockType: LockType, _ update: (inout Registry) -> Void) {
		switch lockType {
		case .read:
			update(&readers)
		case .write:
			update(&writers)
		}
	}
}

/**
 The deletions that Files asked for and that aren't recorded yet, because they wait for the main actor or for the admission of the leftover lock.

 When a move fails or only a lookup finds its item, recorded deletions that could reach the item are cancelled, see `KeptItems`. The waiting ones are refused here, in the same stretch on the main actor as the write that ends the move, so that no deletion is recorded in between.
 */
final class WaitingDeletions: Sendable {
	private struct Entry {
		let itemID: Int64
		var isRefused = false
	}

	private let entries = OSAllocatedUnfairLock(initialState: [UUID: Entry]())

	/// Returns the id to pass to `remove(_:)`.
	func add(ofItemWithID id: Int64) -> UUID {
		let deletionID = UUID()
		entries.withLock { $0[deletionID] = Entry(itemID: id) }
		return deletionID
	}

	func refuse(ofItemsWithIDs ids: Set<Int64>) {
		entries.withLock { entries in
			for (deletionID, entry) in entries where ids.contains(entry.itemID) {
				entries[deletionID]?.isRefused = true
			}
		}
	}

	/// Returns whether the deletion was refused while it waited.
	@discardableResult
	func remove(_ deletionID: UUID) -> Bool {
		return entries.withLock { $0.removeValue(forKey: deletionID)?.isRefused ?? false }
	}
}

enum LockType {
	case read
	case write
}

struct ItemChange {
	enum Kind {
		case move
		/// Waits for another move of the item, or settles the record that one left behind. While it waits, a record of the item comes from an earlier move, which may have landed.
		case moveWithoutOwnRecord
		case deletion
	}

	let itemID: Int64
	let kind: Kind
	/// Also of the workflows that have ended meanwhile.
	let predecessorLockNumbers: Set<Int>
}

enum LockKey: Hashable {
	case item(Int64)
	/// Makes work on two items that use the same name in a folder run one after the other.
	case place(ItemPlace)
}

struct LockRegistration: Hashable {
	let key: LockKey
	let lockType: LockType
}

@MainActor
struct WorkflowDependency {
	let lockNumber: Int
	let lockType: LockType
	private let predecessors: [Int: OneShotSignal<Void>]
	private let completion: OneShotSignal<Void>
	let registrations: Set<LockRegistration>
	private let factory: WorkflowDependencyFactory

	var predecessorDescription: String {
		return predecessors.isEmpty ? "nothing" : predecessors.keys.sorted().map(String.init).joined(separator: ", ")
	}

	fileprivate init(lockNumber: Int, lockType: LockType, predecessors: [Int: OneShotSignal<Void>], completion: OneShotSignal<Void>, registrations: Set<LockRegistration>, factory: WorkflowDependencyFactory) {
		self.lockNumber = lockNumber
		self.lockType = lockType
		self.predecessors = predecessors
		self.completion = completion
		self.registrations = registrations
		self.factory = factory
	}

	var waitingDeletions: WaitingDeletions {
		return factory.waitingDeletions
	}

	/// The items with a move that was registered before this workflow and hasn't ended.
	func getIDsOfItemsMovedEarlier() -> Set<Int64> {
		return factory.getIDsOfItems(withMoveRegisteredBefore: lockNumber)
	}

	/**
	 Whether the cloud still holds every item that has a move record where that record starts. Otherwise another item can be there.

	 A record proves that only while the move that wrote it waits for this workflow. Without one that waits, the move can be running at the same time, or can have landed already. A record of an earlier version can also have a wrong source.
	 */
	func provesMoveSources(ofItemsWithIDs itemIDs: some Sequence<Int64>, recordedIn reparentTaskManager: ReparentTaskManager) throws -> Bool {
		return try itemIDs.allSatisfy { try getUnprovenMove(ofItemWithID: $0, recordedIn: reparentTaskManager) == nil }
	}

	/// The item's move record, if it doesn't prove where the cloud holds the item, see `provesMoveSources(ofItemsWithIDs:recordedIn:)`.
	func getUnprovenMove(ofItemWithID id: Int64, recordedIn reparentTaskManager: ReparentTaskManager) throws -> ReparentTaskRecord? {
		guard let taskRecord = try reparentTaskManager.getTaskRecord(for: id), !factory.hasRecordedMove(ofItemWithID: id, waitingFor: lockNumber) else {
			return nil
		}
		return taskRecord
	}

	func awaitPreconditions() async throws {
		for predecessor in predecessors.values {
			_ = try? await predecessor.value
		}
		try Task.checkCancellation()
	}

	/// Also releases the locks of a task that never got a workflow. A second call changes nothing.
	func notifyDependents() {
		factory.unregister(lockNumber: lockNumber, registrations: registrations)
		completion.fulfill(())
	}
}

extension CloudPath: @retroactive Hashable {
	public func hash(into hasher: inout Hasher) {
		hasher.combine(path)
	}
}
