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
	/// Whether the system was last handed the empty working set of a locked vault. If not, a change request to the locked vault expires the anchor, so that no names stay behind. The anchor can't tell, because the system reads it before the listing that it belongs to.
	var isListedWorkingSetEmpty: Bool { get set }
	func invalidatedWorkingSet()
	func getItemIdentifiersToDeleteFromWorkingSet() -> [NSFileProviderItemIdentifier]
	func popUpdateWorkingSetItems() -> [NSFileProviderItem]
	func containerChanges(for containerIdentifier: NSFileProviderItemIdentifier, since anchorData: Data, listingAnchor: Data?, limit: Int?) -> ContainerChanges
	/// Returns `base` as the answer to a change request. It goes on with the kept page token of the given number, or with the ordinary changes without one. Returns `nil` if `base` is unreadable or from another epoch.
	func anchor(_ base: Data, continuingAt nextPage: Int?) -> Data?
	/// Whether the vault was neither locked nor unlocked since the anchor was handed out.
	func isCurrent(_ anchor: Data) -> Bool
	/// Keeps the token of a listing's next page until the changes expire or newer tokens push it out by their number or size, and returns the number that stands for it in anchors and page data. The system limits both to 500 bytes, and a page token can be a whole URL.
	func keepPageToken(_ pageToken: String) -> Int
	func pageToken(for number: Int) -> String?
	/// Makes an enumerator without a listing of its own list the folder, because the folder's listing ended before its last page or was begun by another enumerator.
	func listingMayBeIncomplete(of containerIdentifier: NSFileProviderItemIdentifier)
	func expireContainerChanges()
	func trackListing(of containerIdentifier: NSFileProviderItemIdentifier)
	func relistTrackedContainers()
}

public enum ContainerChanges {
	case expired
	case changes([NSFileProviderItem], anchor: Data)
	/// The folder's listing ended before its last page, and the page of `pageToken` comes next. `anchor` still stands for that page, so the anchor after it has to come from `anchor(_:continuingAt:)`.
	case rest(pageToken: String, anchor: Data)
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
	private var incompleteContainerIdentifiers = Set<NSFileProviderItemIdentifier>()
	private static let pageTokenCapacity = 512
	/// Each token repeats the items that wait for the listing's last page, and the extension's memory is small.
	private static let maxTotalPageTokenSize = 1_000_000
	private var pageTokens = [Int: String]()
	private var lastPageTokenNumber = 0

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
			return ContainerSyncAnchor(epoch: epoch, generation: generation, nextPage: nil, isAnswer: false)
		}
		return Self.encode(anchor)
	}

	private(set) var currentAnchor: SyncAnchor
	private var listedWorkingSetIsEmpty = false
	private let queue = DispatchQueue(label: "FileProviderNotificator", attributes: .concurrent)
	private let manager: EnumerationSignaling

	public init(manager: EnumerationSignaling) {
		self.manager = manager
		self.currentAnchor = .initial
	}

	public var isListedWorkingSetEmpty: Bool {
		get {
			return queue.sync { listedWorkingSetIsEmpty }
		}
		set {
			queue.sync(flags: .barrier) { listedWorkingSetIsEmpty = newValue }
		}
	}

	public func invalidatedWorkingSet() {
		let anchor = SyncAnchor(date: Date())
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

	 - Parameter listingAnchor: Where the reader's own listing goes on. It replaces an anchor that is no answer to an earlier request, because the system asks with the anchor it got before the listing's first page. That one is foreign when the first page unlocked the vault, and too new when the reader resumed the listing of another one.
	 */
	public func containerChanges(for containerIdentifier: NSFileProviderItemIdentifier, since anchorData: Data, listingAnchor: Data?, limit: Int?) -> ContainerChanges {
		do {
			return try queue.sync {
				let anchor = try readableAnchor(from: anchorData, listingAnchor: listingAnchor, containerIdentifier: containerIdentifier)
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
				if let nextPage = anchor.nextPage {
					guard let pageToken = pageTokens[nextPage] else {
						throw ContainerChangesExpiry.pageTokenDropped
					}
					return .rest(pageToken: pageToken, anchor: Self.encode(anchor))
				}
				if let limit = limit, changedItemIdentifiers.count > limit {
					throw ContainerChangesExpiry.overLimit
				}
				let currentAnchor = ContainerSyncAnchor(epoch: epoch, generation: generation, nextPage: nil, isAnswer: true)
				return .changes(changedItemIdentifiers.compactMap { latestSnapshots[$0] }, anchor: Self.encode(currentAnchor))
			}
		} catch {
			DDLogInfo("Changes of \(containerIdentifier) expired: \(error)")
			return .expired
		}
	}

	public func anchor(_ base: Data, continuingAt nextPage: Int?) -> Data? {
		guard let base = anchorOfCurrentEpoch(from: base) else {
			return nil
		}
		return Self.encode(ContainerSyncAnchor(epoch: base.epoch, generation: base.generation, nextPage: nextPage, isAnswer: true))
	}

	public func isCurrent(_ anchor: Data) -> Bool {
		return anchorOfCurrentEpoch(from: anchor) != nil
	}

	private func anchorOfCurrentEpoch(from anchorData: Data) -> ContainerSyncAnchor? {
		guard let anchor = try? decodeAnchor(anchorData), anchor.epoch == queue.sync(execute: { epoch }) else {
			return nil
		}
		return anchor
	}

	/// Uses no number twice while the process runs, so that a number whose token was dropped can't stand for another page.
	public func keepPageToken(_ pageToken: String) -> Int {
		return queue.sync(flags: .barrier) {
			lastPageTokenNumber += 1
			pageTokens[lastPageTokenNumber] = pageToken
			pageTokens[lastPageTokenNumber - Self.pageTokenCapacity] = nil
			var totalSize = pageTokens.values.reduce(0) { $0 + $1.utf8.count }
			for (number, olderToken) in pageTokens.sorted(by: { $0.key < $1.key }).dropLast() where totalSize > Self.maxTotalPageTokenSize {
				pageTokens[number] = nil
				totalSize -= olderToken.utf8.count
			}
			return lastPageTokenNumber
		}
	}

	public func pageToken(for number: Int) -> String? {
		return queue.sync {
			return pageTokens[number]
		}
	}

	public func listingMayBeIncomplete(of containerIdentifier: NSFileProviderItemIdentifier) {
		queue.sync(flags: .barrier) {
			_ = incompleteContainerIdentifiers.insert(containerIdentifier)
		}
	}

	/// Drops the logged changes and the kept page tokens, and expires every container anchor handed out so far. Call it whenever the vault locks or unlocks, so that no reader receives a snapshot logged before.
	public func expireContainerChanges() {
		queue.sync(flags: .barrier) {
			epoch = UUID()
			generation = 0
			floor = 0
			changeLog.removeAll()
			pageTokens.removeAll()
			incompleteContainerIdentifiers.removeAll()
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
	private func readableAnchor(from anchorData: Data, listingAnchor: Data?, containerIdentifier: NSFileProviderItemIdentifier) throws -> ContainerSyncAnchor {
		var anchor = try decodeAnchor(anchorData)
		if !anchor.isAnswer {
			if let listingAnchor = listingAnchor {
				anchor = try decodeAnchor(listingAnchor)
			} else if incompleteContainerIdentifiers.contains(containerIdentifier) {
				throw ContainerChangesExpiry.incompleteListing
			}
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

	private func decodeAnchor(_ anchorData: Data) throws -> ContainerSyncAnchor {
		guard let anchor = try? JSONDecoder().decode(ContainerSyncAnchor.self, from: anchorData) else {
			throw ContainerChangesExpiry.unreadable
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
			self.setSyncAnchor(to: SyncAnchor(date: Date()))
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
	/// The creation date of the sync anchor
	public let date: Date
}

extension SyncAnchor {
	static var initial: SyncAnchor {
		return SyncAnchor(date: Date())
	}
}

struct ContainerSyncAnchor: Codable {
	let epoch: UUID
	let generation: UInt64
	/// The number of the kept token of the listing's next page, for a listing that ended before its last page.
	let nextPage: Int?
	/// Whether the anchor says where its reader goes on, unlike one that `currentContainerSyncAnchor` handed out.
	let isAnswer: Bool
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
	case incompleteListing
	case relistRequested
	case pageTokenDropped
	case overLimit
}
