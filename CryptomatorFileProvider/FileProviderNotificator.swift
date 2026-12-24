//
//  FileProviderNotificator.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 13.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import FileProvider
import Foundation

public protocol FileProviderNotificatorType: FileProviderItemUpdateDelegate {
	var currentSyncAnchor: Data { get }
	var currentContainerSyncAnchor: Data { get }
	func invalidatedWorkingSet()
	func getItemIdentifiersToDeleteFromWorkingSet() -> [NSFileProviderItemIdentifier]
	func popUpdateWorkingSetItems() -> [NSFileProviderItem]
	func containerChanges(for containerIdentifier: NSFileProviderItemIdentifier, since anchorData: Data, limit: Int?) -> ContainerChanges
	func expireContainerChanges()
	func trackListing(of containerIdentifier: NSFileProviderItemIdentifier)
	func relistTrackedContainers()
}

public enum ContainerChanges {
	case expired
	case changes([NSFileProviderItem], anchor: Data)
}

/// @unchecked Sendable: state confined to `queue`
public final class FileProviderNotificator: FileProviderNotificatorType, @unchecked Sendable {
	private var signalDeleteWorkingSetItemIdentifier = Set<NSFileProviderItemIdentifier>()
	private var signalUpdateWorkingSetItem = [NSFileProviderItemIdentifier: NSFileProviderItem]()
	private static let changeLogCapacity = 1000
	private var epoch = UUID()
	private var generation: UInt64 = 0
	/// Every entry with a generation above it is still in `changeLog`, unless `forgetItems(withIdentifiers:)` removed it.
	private var floor: UInt64 = 0
	private var changeLog = [ChangeLogEntry]()
	private var trackedContainerIdentifiers = Set<NSFileProviderItemIdentifier>()

	/**
	 The current sync anchor of the working set. Folders and file subscriptions use `currentContainerSyncAnchor` instead.

	 The current anchor is the date and time of the `signalEnumerator` call as this guarantees us a different sync anchor each time  `signalEnumerator` gets called.
	 This is necessary as `finishEnumeratingChanges(upTo:, moreComing:)` expects "[...] that the sync anchor passed here be different than the sync
	 anchor that the enumeration started at, unless the client was already up to
	 date on all the changes on the server, and didn't have any pending updates or deletions." (from the SDK documentation).
	 */
	public var currentSyncAnchor: Data {
		do {
			let anchor = queue.sync {
				return currentAnchor
			}
			return try JSONEncoder().encode(anchor)
		} catch {
			return Data()
		}
	}

	public var currentContainerSyncAnchor: Data {
		let anchor = queue.sync {
			return ContainerSyncAnchor(epoch: epoch, generation: generation)
		}
		return Self.encode(anchor)
	}

	private(set) var currentAnchor: SyncAnchor
	private let queue = DispatchQueue(label: "FileProviderNotificator", attributes: .concurrent)
	private let manager: EnumerationSignaling

	public init(manager: EnumerationSignaling) {
		self.manager = manager
		self.currentAnchor = .initial
	}

	public func invalidatedWorkingSet() {
		let anchor = SyncAnchor(invalidated: true, date: Date())
		DDLogDebug("Invalidated Working Set new anchor -> \(anchor)")
		setSyncAnchor(to: anchor)
		queue.sync(flags: .barrier) {
			signalDeleteWorkingSetItemIdentifier.removeAll()
			signalUpdateWorkingSetItem.removeAll()
		}
	}

	public func refreshWorkingSet() {
		signalEnumerator(for: [.workingSet])
	}

	public func getItemIdentifiersToDeleteFromWorkingSet() -> [NSFileProviderItemIdentifier] {
		return queue.sync {
			return Array(signalDeleteWorkingSetItemIdentifier)
		}
	}

	public func popUpdateWorkingSetItems() -> [NSFileProviderItem] {
		return queue.sync(flags: .barrier) {
			let items = signalUpdateWorkingSetItem.map { $0.value }
			signalUpdateWorkingSetItem.removeAll()
			return items
		}
	}

	/**
	 Reads the container's changes since `anchorData` without consuming them, because several enumerators can read the same container.

	 A folder receives the updates of its children and those that `signalUpdate(for:alsoNotifying:)` also addressed to it. A file subscription receives only the updates of its own item. Each arrives as the item's latest snapshot.
	 */
	public func containerChanges(for containerIdentifier: NSFileProviderItemIdentifier, since anchorData: Data, limit: Int?) -> ContainerChanges {
		do {
			let (items, anchor) = try queue.sync {
				let anchor = try readableAnchor(from: anchorData)
				var latestSnapshots = [NSFileProviderItemIdentifier: NSFileProviderItem]()
				var changedItemIdentifiers = Set<NSFileProviderItemIdentifier>()
				for entry in changeLog where entry.generation > anchor.generation {
					switch entry.kind {
					case let .relist(identifier):
						if identifier == containerIdentifier {
							throw ContainerChangesExpiry.relistRequested
						}
					case let .update(item, scopes):
						latestSnapshots[item.itemIdentifier] = item
						if scopes.contains(containerIdentifier) {
							changedItemIdentifiers.insert(item.itemIdentifier)
						}
					}
				}
				if let limit = limit, changedItemIdentifiers.count > limit {
					throw ContainerChangesExpiry.overLimit
				}
				return (changedItemIdentifiers.compactMap { latestSnapshots[$0] }, ContainerSyncAnchor(epoch: epoch, generation: generation))
			}
			return .changes(items, anchor: Self.encode(anchor))
		} catch {
			DDLogInfo("Changes of \(containerIdentifier) expired: \(error)")
			return .expired
		}
	}

	/// Drops the logged changes and expires every container anchor handed out so far. Call it whenever the vault locks or unlocks, so that no reader receives a snapshot logged before.
	public func expireContainerChanges() {
		queue.sync(flags: .barrier) {
			epoch = UUID()
			generation = 0
			floor = 0
			changeLog.removeAll()
		}
	}

	public func trackListing(of containerIdentifier: NSFileProviderItemIdentifier) {
		queue.sync(flags: .barrier) {
			_ = trackedContainerIdentifiers.insert(containerIdentifier)
		}
	}

	/// Call it after `expireContainerChanges()`, whose expired anchors make Files list the signaled containers again. It forgets them, because Files answers a signal with a change enumeration, which locks a vault again whose keep-unlocked time has run out. Signaling the same containers at each lock would therefore never end.
	public func relistTrackedContainers() {
		let containerIdentifiers = queue.sync(flags: .barrier) {
			let containerIdentifiers = Array(trackedContainerIdentifiers)
			trackedContainerIdentifiers.removeAll()
			return containerIdentifiers
		}
		guard !containerIdentifiers.isEmpty else {
			return
		}
		signalEnumerator(for: containerIdentifiers)
	}

	/// Must run on `queue`.
	private func readableAnchor(from anchorData: Data) throws -> ContainerSyncAnchor {
		guard let anchor = try? JSONDecoder().decode(ContainerSyncAnchor.self, from: anchorData) else {
			throw ContainerChangesExpiry.unreadable
		}
		guard anchor.epoch == epoch else {
			throw ContainerChangesExpiry.foreignEpoch
		}
		guard anchor.generation <= generation else {
			throw ContainerChangesExpiry.future
		}
		guard anchor.generation >= floor else {
			throw ContainerChangesExpiry.belowFloor
		}
		return anchor
	}

	public func signalUpdate(for item: NSFileProviderItem) {
		signalUpdate(for: item, alsoNotifying: [])
	}

	public func signalUpdate(for item: NSFileProviderItem, alsoNotifying extraContainers: [NSFileProviderItemIdentifier]) {
		var scopes = Set([item.parentItemIdentifier] + extraContainers)
		if Self.isFolder(item) {
			scopes.remove(item.itemIdentifier)
		} else {
			scopes.insert(item.itemIdentifier)
		}
		appendToChangeLog([.update(item, scopes: scopes)])
		signalEnumerator(for: [item.parentItemIdentifier, item.itemIdentifier] + extraContainers)
	}

	public func requestRelist(of containerIdentifiers: [NSFileProviderItemIdentifier]) {
		var distinctIdentifiers = [NSFileProviderItemIdentifier]()
		for identifier in containerIdentifiers where !distinctIdentifiers.contains(identifier) {
			distinctIdentifiers.append(identifier)
		}
		appendToChangeLog(distinctIdentifiers.map { .relist($0) })
		signalEnumerator(for: distinctIdentifiers)
	}

	/// Leaves `generation` and `floor` as they are, so that the anchors readers hold stay valid. Also drops the items' queued working set updates.
	public func forgetItems(withIdentifiers identifiers: [NSFileProviderItemIdentifier]) {
		let identifiers = Set(identifiers)
		queue.sync(flags: .barrier) {
			for identifier in identifiers {
				signalUpdateWorkingSetItem[identifier] = nil
			}
			changeLog.removeAll { entry in
				guard case let .update(item, _) = entry.kind else {
					return false
				}
				return identifiers.contains(item.itemIdentifier)
			}
		}
	}

	public func removeItemFromWorkingSet(with identifier: NSFileProviderItemIdentifier) {
		appendIdentifierToDeleteWorkingSet(identifier)
		signalEnumerator(for: [.workingSet])
	}

	private func appendIdentifierToDeleteWorkingSet(_ identifier: NSFileProviderItemIdentifier) {
		queue.sync(flags: .barrier) {
			_ = signalDeleteWorkingSetItemIdentifier.insert(identifier)
		}
	}

	private func appendToChangeLog(_ kinds: [ChangeLogEntry.Kind]) {
		queue.sync(flags: .barrier) {
			for kind in kinds {
				generation += 1
				changeLog.append(ChangeLogEntry(generation: generation, kind: kind))
			}
			let overflow = changeLog.count - Self.changeLogCapacity
			if overflow > 0 {
				floor = changeLog[overflow - 1].generation
				changeLog.removeFirst(overflow)
			}
		}
	}

	private static func isFolder(_ item: NSFileProviderItem) -> Bool {
		return (item as? FileProviderItem)?.metadata.type == .folder
	}

	/// Sorts the keys, so that the same anchor always encodes to the same bytes.
	private static func encode(_ anchor: ContainerSyncAnchor) -> Data {
		let encoder = JSONEncoder()
		encoder.outputFormatting = .sortedKeys
		return (try? encoder.encode(anchor)) ?? Data()
	}

	/**
	 Signal the enumerator with a small delay of 0.2 seconds, because otherwise some items in the `FileProvider` are not updated correctly.
	 */
	private func signalEnumerator(for containerItemIdentifiers: [NSFileProviderItemIdentifier]) {
		DDLogDebug("Signal enumerator for: \(containerItemIdentifiers)")
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
			self.setSyncAnchor(to: SyncAnchor(invalidated: false, date: Date()))
			for containerItemIdentifier in containerItemIdentifiers {
				self.manager.signalEnumerator(for: containerItemIdentifier) { error in
					if let error = error {
						DDLogDebug("SignalEnumerator for \(containerItemIdentifier) returned error: \(error)")
					}
				}
			}
		}
	}

	/// Also drops the items' queued updates, which would otherwise be delivered after the deletions and bring them back.
	public func removeItemsFromWorkingSet(with identifiers: [NSFileProviderItemIdentifier]) {
		queue.sync(flags: .barrier) {
			for identifier in identifiers {
				signalDeleteWorkingSetItemIdentifier.insert(identifier)
				signalUpdateWorkingSetItem[identifier] = nil
			}
		}
	}

	public func updateWorkingSetItems(_ items: [NSFileProviderItem]) {
		queue.sync(flags: .barrier) {
			for item in items {
				signalDeleteWorkingSetItemIdentifier.remove(item.itemIdentifier)
				signalUpdateWorkingSetItem[item.itemIdentifier] = item
			}
		}
	}

	private func setSyncAnchor(to updatedSyncAnchor: SyncAnchor) {
		queue.sync(flags: .barrier) {
			currentAnchor = updatedSyncAnchor
		}
	}
}

public protocol FileProviderItemUpdateDelegate: AnyObject, Sendable {
	func signalUpdate(for item: NSFileProviderItem)
	func signalUpdate(for item: NSFileProviderItem, alsoNotifying extraContainers: [NSFileProviderItemIdentifier])
	func requestRelist(of containerIdentifiers: [NSFileProviderItemIdentifier])
	func forgetItems(withIdentifiers identifiers: [NSFileProviderItemIdentifier])
	func removeItemFromWorkingSet(with identifier: NSFileProviderItemIdentifier)
	func removeItemsFromWorkingSet(with identifiers: [NSFileProviderItemIdentifier])
	func refreshWorkingSet()
	func updateWorkingSetItems(_ items: [NSFileProviderItem])
}

public protocol EnumerationSignaling {
	func signalEnumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, completionHandler completion: @escaping @Sendable (Error?) -> Void)
}

extension NSFileProviderManager: EnumerationSignaling {}

public struct SyncAnchor: Codable {
	/// Indicates if since the last call of `enumerateChanges(for:from:)` the enumeration cache of the Files app was invalidated with a `.syncAnchorExpired` error.
	public let invalidated: Bool
	/// The creation date of the sync anchor
	public let date: Date
}

extension SyncAnchor {
	static var initial: SyncAnchor {
		return SyncAnchor(invalidated: false, date: Date())
	}
}

struct ContainerSyncAnchor: Codable {
	let epoch: UUID
	let generation: UInt64
}

private struct ChangeLogEntry {
	enum Kind {
		case update(NSFileProviderItem, scopes: Set<NSFileProviderItemIdentifier>)
		case relist(NSFileProviderItemIdentifier)
	}

	let generation: UInt64
	let kind: Kind
}

private enum ContainerChangesExpiry: Error {
	case unreadable
	case foreignEpoch
	case future
	case belowFloor
	case relistRequested
	case overLimit
}
