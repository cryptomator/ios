//
//  FileProviderEnumerator.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 24.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import FileProvider
import Foundation
import os

/// @unchecked Sendable: every stored property is an immutable `let`, and `listingState` guards its own state
public class FileProviderEnumerator: NSObject, NSFileProviderEnumerator, @unchecked Sendable {
	private let enumeratedItemIdentifier: NSFileProviderItemIdentifier
	private let notificator: FileProviderNotificatorType
	private let domain: NSFileProviderDomain
	private let dbPath: URL
	private let adapterProvider: FileProviderAdapterProviding
	private let localURLProvider: LocalURLProviderType
	private let taskRegistrator: SessionTaskRegistrator
	private let listingState = OSAllocatedUnfairLock(initialState: ListingState())
	/// The system stops asking for pages once a listing holds 10,000 items, so a listing goes on only while another page of 500 still fits.
	private static let maxItemCountBeforeNextPage = 9500

	private struct ListingState {
		/// The anchor of the listing that this enumerator began.
		var start: Data?
		/// Where the finished listing goes on when the system asks for changes.
		var anchor: Data?
	}

	public convenience init(enumeratedItemIdentifier: NSFileProviderItemIdentifier, notificator: FileProviderNotificatorType, domain: NSFileProviderDomain, dbPath: URL, localURLProvider: LocalURLProviderType, taskRegistrator: SessionTaskRegistrator) {
		self.init(enumeratedItemIdentifier: enumeratedItemIdentifier,
		          notificator: notificator,
		          domain: domain,
		          dbPath: dbPath,
		          localURLProvider: localURLProvider,
		          adapterProvider: FileProviderAdapterManager.shared,
		          taskRegistrator: taskRegistrator)
	}

	init(enumeratedItemIdentifier: NSFileProviderItemIdentifier, notificator: FileProviderNotificatorType, domain: NSFileProviderDomain, dbPath: URL, localURLProvider: LocalURLProviderType, adapterProvider: FileProviderAdapterProviding, taskRegistrator: SessionTaskRegistrator) {
		self.enumeratedItemIdentifier = enumeratedItemIdentifier
		self.notificator = notificator
		self.domain = domain
		self.dbPath = dbPath
		self.localURLProvider = localURLProvider
		self.adapterProvider = adapterProvider
		self.taskRegistrator = taskRegistrator
		super.init()
	}

	public func invalidate() {}

	/**
	 Since unexpected behavior can occur in combination with the FileProviderExtensionUI in the unauthenticated state, two special cases must be considered here:
	 1. Biometric Unlock:
	 Triggering the biometric unlock results in the FileProviderExtensionUI being closed too quickly, so that the FileProviderAdapter is not yet deposited and we would again report a notAuthenticated Error.
	 This is fixed by using the BiometricalUnlockSemaphore so that the adapter is not retrieved too soon.

	 2. Open in Files app:
	 From time to time the FileProviderExtensionUI is dismissed directly, so the user only sees the password input for a short moment and has to trigger it manually again.
	 This is mitigated by cancelling the FileProviderExtensionUI request when the Files app moves to the background (see `RootViewController.extensionHostDidEnterBackground`).
	 */
	public func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
		/* TODO:
		 - inspect the page to determine whether this is an initial or a follow-up request

		 If this is an enumerator for a directory, the root container or all directories:
		 - perform a server request to fetch directory contents
		 If this is an enumerator for the active set:
		 - perform a server request to update your local database
		 - fetch the active set from your local database

		 - inform the observer about the items returned by the server (possibly multiple times)
		 - inform the observer that you are finished with this page
		 */

		let isInitialPage = page == NSFileProviderPage.initialPageSortedByDate as NSFileProviderPage || page == NSFileProviderPage.initialPageSortedByName as NSFileProviderPage
		DDLogDebug("enumerateItems called for identifier: \(enumeratedItemIdentifier) - initialPage \(isInitialPage)")
		// nonisolated(unsafe): fileproviderd observer, used sequentially by a single closure until it finishes enumerating
		nonisolated(unsafe) let observer = observer
		adapterProvider.unlockMonitor.execute {
			let adapter: FileProviderAdapterType
			do {
				adapter = try self.getAdapter()
			} catch {
				self.handleEnumerateItemsError(error, for: observer)
				return
			}
			var listingPage: ListingPage?
			if self.enumeratedItemIdentifier != .workingSet {
				self.notificator.trackListing(of: self.enumeratedItemIdentifier)
				// Only after `getAdapter()`, because it can unlock the vault, which expires every earlier anchor. It also throws after a lock between two pages, which has to be reported as a locked vault rather than as an expired page.
				listingPage = isInitialPage ? self.beginListing() : self.resumeListing(at: page)
				guard listingPage != nil else {
					DDLogInfo("enumerateItems got a page of an earlier listing for identifier: \(self.enumeratedItemIdentifier)")
					observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
					return
				}
			}
			Task { @MainActor [listingPage] in
				do {
					let itemList = try await adapter.enumerateItems(for: self.enumeratedItemIdentifier, withPageToken: listingPage?.pageToken)
					DDLogDebug("enumerateItems returned \(itemList.items.count) items for identifier: \(self.enumeratedItemIdentifier)")
					self.deliver(itemList, of: listingPage, to: observer)
				} catch let error as NSFileProviderError where error.code == .notAuthenticated {
					// The vault is unlocked here, so the cloud refused the credential. Wrapping it shows the sign-in error.
					self.handleEnumerateItemsError(error, for: observer)
				} catch {
					DDLogError("enumerateItems failed with: \(error.domainAndCode) for identifier: \(self.enumeratedItemIdentifier)")
					observer.finishEnumeratingWithError(error)
				}
			}
		}
	}

	private func getAdapter() throws -> FileProviderAdapterType {
		return try adapterProvider.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProvider, notificator: notificator, taskRegistrator: taskRegistrator)
	}

	private func beginListing() -> ListingPage {
		let start = notificator.currentContainerSyncAnchor
		listingState.withLock { $0 = ListingState(start: start) }
		return ListingPage(start: start, deliveredItemCount: 0, pageToken: nil)
	}

	/// Returns `nil` when the page is unreadable, the vault was locked since the listing began, or the page's token was dropped.
	private func resumeListing(at page: NSFileProviderPage) -> ListingPage? {
		// The epoch as well as the token, because the numbers of the tokens start over with the process.
		guard let pageData = ListingPageData(page), notificator.isCurrent(pageData.start), let pageToken = notificator.pageToken(for: pageData.nextPage) else {
			return nil
		}
		if listingState.withLock({ $0.start }) != pageData.start {
			notificator.listingMayBeIncomplete(of: enumeratedItemIdentifier)
		}
		return ListingPage(start: pageData.start, deliveredItemCount: pageData.deliveredItemCount, pageToken: pageToken)
	}

	/// Hands over the items only while the vault stays unlocked, and those of a listing page only if it wasn't locked since the listing began.
	private func deliver(_ itemList: FileProviderItemList, of listingPage: ListingPage?, to observer: NSFileProviderEnumerationObserver) {
		var nextPage: NSFileProviderPage?
		var isExpired = false
		let isUnlocked = adapterProvider.performWhileUnlocked(domainIdentifier: domain.identifier) {
			if let listingPage = listingPage {
				guard notificator.isCurrent(listingPage.start) else {
					isExpired = true
					return
				}
				nextPage = finish(listingPage, with: itemList)
			} else {
				notificator.isListedWorkingSetEmpty = false
			}
			observer.didEnumerate(itemList.items)
		}
		guard isUnlocked else {
			handleEnumerateItemsError(adapterProvider.unlockMonitor.getUnlockError(forVaultUID: domain.identifier.rawValue), for: observer)
			return
		}
		guard !isExpired else {
			DDLogInfo("enumerateItems expired during the fetch for identifier: \(enumeratedItemIdentifier)")
			observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
			return
		}
		observer.finishEnumerating(upTo: nextPage)
	}

	/// Returns the next page to ask for, or `nil` when the listing ends. If the cloud has more pages then, they follow as changes.
	private func finish(_ listingPage: ListingPage, with itemList: FileProviderItemList) -> NSFileProviderPage? {
		let deliveredItemCount = listingPage.deliveredItemCount + itemList.items.count
		let nextPage = keepNextPageToken(of: itemList)
		if let nextPage = nextPage, deliveredItemCount <= Self.maxItemCountBeforeNextPage {
			return ListingPageData(start: listingPage.start, deliveredItemCount: deliveredItemCount, nextPage: nextPage).page
		}
		if let nextPage = nextPage {
			DDLogInfo("enumerateItems ended the listing after \(deliveredItemCount) items for identifier: \(enumeratedItemIdentifier), the rest follows as changes from page \(nextPage)")
			notificator.listingMayBeIncomplete(of: enumeratedItemIdentifier)
		}
		let anchor = notificator.anchor(listingPage.start, continuingAt: nextPage)
		listingState.withLock { $0.anchor = anchor }
		return nil
	}

	private func keepNextPageToken(of itemList: FileProviderItemList) -> Int? {
		return itemList.nextPageToken.map(notificator.keepPageToken)
	}

	public func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
		/* TODO:
		 - query the server for updates since the passed-in sync anchor

		 If this is an enumerator for the active set:
		 - note the changes in your local database

		 - inform the observer about item deletions and updates (modifications + insertions)
		 - inform the observer when you have finished enumerating up to a subsequent sync anchor
		 */

		guard enumeratedItemIdentifier == .workingSet else {
			enumerateContainerChanges(for: observer, from: anchor)
			return
		}
		DDLogDebug("Enumerate changes for: \(enumeratedItemIdentifier.rawValue) anchor: \(String(describing: try? JSONDecoder().decode(SyncAnchor.self, from: anchor.rawValue)))")
		let currentSyncAnchor = NSFileProviderSyncAnchor(notificator.currentSyncAnchor)
		let workingSetSyncAnchor: SyncAnchor
		do {
			workingSetSyncAnchor = try JSONDecoder().decode(SyncAnchor.self, from: anchor.rawValue)
		} catch {
			DDLogDebug("Invalidate working set because the sync anchor for vault \(domain.displayName) is invalid")
			invalidateWorkingSet(observer: observer)
			return
		}

		let adapter: FileProviderAdapterType
		do {
			adapter = try getAdapter()
		} catch {
			if notificator.isListedWorkingSetEmpty {
				DDLogDebug("Working set for \(domain.displayName) is already empty -> return empty array")
				observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
			} else {
				DDLogDebug("Invalidate working set because the vault \(domain.displayName) is locked")
				invalidateWorkingSet(observer: observer)
			}
			return
		}
		guard adapter.lastUnlockedDate <= workingSetSyncAnchor.date else {
			invalidateWorkingSet(observer: observer)
			return
		}
		let isUnlocked = adapterProvider.performWhileUnlocked(domainIdentifier: domain.identifier) {
			let itemsDelete = notificator.getItemIdentifiersToDeleteFromWorkingSet()
			DDLogDebug("Remove \(itemsDelete.count) items from the working set")

			let itemsUpdate = notificator.popUpdateWorkingSetItems()
			DDLogDebug("Updated \(itemsUpdate.count) items from the working set")
			notificator.isListedWorkingSetEmpty = false
			observer.didDeleteItems(withIdentifiers: itemsDelete)
			observer.didUpdate(itemsUpdate)
		}
		guard isUnlocked else {
			DDLogDebug("Invalidate working set because the vault \(domain.displayName) was locked during the request")
			invalidateWorkingSet(observer: observer)
			return
		}
		observer.finishEnumeratingChanges(upTo: currentSyncAnchor, moreComing: false)
	}

	/// The change log keeps decrypted names after the vault locks, so they are read and handed to the observer only while the vault stays unlocked.
	private func enumerateContainerChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
		let limit = Self.changeLimit(for: observer)
		var changes = ContainerChanges.expired
		_ = adapterProvider.performWhileUnlocked(domainIdentifier: domain.identifier) {
			changes = notificator.containerChanges(for: enumeratedItemIdentifier, since: anchor.rawValue, listingAnchor: listingState.withLock { $0.anchor }, limit: limit)
			if case let .changes(items, _) = changes {
				DDLogDebug("Enumerate changes for: \(enumeratedItemIdentifier.rawValue) delivered: \(items.map(\.itemIdentifier.rawValue))")
				observer.didUpdate(items)
			}
		}
		switch changes {
		case .expired:
			expireContainerChanges(for: observer)
		case let .changes(_, anchor):
			observer.finishEnumeratingChanges(upTo: NSFileProviderSyncAnchor(anchor), moreComing: false)
		case let .rest(pageToken, anchor):
			enumerateRest(for: observer, from: anchor, withPageToken: pageToken)
		}
	}

	private func expireContainerChanges(for observer: NSFileProviderChangeObserver) {
		DDLogDebug("Enumerate changes for: \(enumeratedItemIdentifier.rawValue) expired")
		observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
	}

	// MARK: Rest of a Listing

	/// Delivers one page of a listing that ended before its last page. The system asks for the next one by itself, and for the ordinary changes after the last one.
	private func enumerateRest(for observer: NSFileProviderChangeObserver, from anchor: Data, withPageToken pageToken: String) {
		let adapter: FileProviderAdapterType
		do {
			// Unlike an ordinary change request, it counts as a use of the vault, as the pages of a listing do.
			adapter = try getAdapter()
		} catch {
			expireContainerChanges(for: observer)
			return
		}
		// nonisolated(unsafe): fileproviderd observer, used only by this task from here on
		nonisolated(unsafe) let observer = observer
		Task { @MainActor in
			do {
				let itemList = try await adapter.enumerateItems(for: self.enumeratedItemIdentifier, withPageToken: pageToken)
				self.deliverRest(itemList, from: anchor, to: observer)
			} catch {
				self.handleEnumerateRestError(error, from: anchor, for: observer)
			}
		}
	}

	private func deliverRest(_ itemList: FileProviderItemList, from anchor: Data, to observer: NSFileProviderChangeObserver) {
		var nextAnchor: Data?
		_ = adapterProvider.performWhileUnlocked(domainIdentifier: domain.identifier) {
			// Checked before the token is kept, because the token of an expired listing could push out those of current ones.
			guard notificator.isCurrent(anchor) else {
				return
			}
			nextAnchor = notificator.anchor(anchor, continuingAt: keepNextPageToken(of: itemList))
			if nextAnchor != nil {
				observer.didUpdate(itemList.items)
			}
		}
		guard let nextAnchor = nextAnchor else {
			expireContainerChanges(for: observer)
			return
		}
		DDLogInfo("Enumerate the rest of: \(enumeratedItemIdentifier.rawValue) delivered \(itemList.items.count) items, goes on from: \(String(describing: try? JSONDecoder().decode(ContainerSyncAnchor.self, from: nextAnchor)))")
		observer.finishEnumeratingChanges(upTo: NSFileProviderSyncAnchor(nextAnchor), moreComing: true)
	}

	private func handleEnumerateRestError(_ error: Error, from anchor: Data, for observer: NSFileProviderChangeObserver) {
		DDLogError("Enumerate the rest of: \(enumeratedItemIdentifier.rawValue) failed with: \(error.domainAndCode)")
		var isCurrent = false
		_ = adapterProvider.performWhileUnlocked(domainIdentifier: domain.identifier) {
			isCurrent = notificator.isCurrent(anchor)
		}
		guard isCurrent else {
			expireContainerChanges(for: observer)
			return
		}
		if (error as? NSFileProviderError)?.code == .notAuthenticated {
			observer.finishEnumeratingWithError(ErrorWrapper.wrapError(error, domain: domain))
		} else {
			observer.finishEnumeratingWithError(error)
		}
	}

	/// The system enforces at most 100 times the suggested batch size, so more changes than that expire the anchor instead.
	private static func changeLimit(for observer: NSFileProviderChangeObserver) -> Int? {
		guard let suggestedBatchSize = observer.suggestedBatchSize, suggestedBatchSize > 0 else {
			return nil
		}
		let (limit, overflow) = suggestedBatchSize.multipliedReportingOverflow(by: 100)
		return overflow ? nil : limit
	}

	public func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
		guard enumeratedItemIdentifier == .workingSet else {
			let containerSyncAnchor = notificator.currentContainerSyncAnchor
			DDLogDebug("currentSyncAnchor for \(enumeratedItemIdentifier.rawValue) called -> return: \(String(describing: try? JSONDecoder().decode(ContainerSyncAnchor.self, from: containerSyncAnchor)))")
			completionHandler(NSFileProviderSyncAnchor(containerSyncAnchor))
			return
		}
		DDLogDebug("currentSyncAnchor for \(enumeratedItemIdentifier.rawValue) called -> return: \(String(describing: try? JSONDecoder().decode(SyncAnchor.self, from: notificator.currentSyncAnchor))) ")
		let syncAnchor = NSFileProviderSyncAnchor(notificator.currentSyncAnchor)
		completionHandler(syncAnchor)
	}

	/**
	 Handle errors from `enumerateItems(for:, startingAt:)` calls.

	 If this gets called for a working set enumerator, it reports an empty working set, so that recently accessed items cannot be found in the global Siri search or in Recents while the vault is locked. Invalidating the working set cache with `NSFileProviderErrorSyncAnchorExpired` is left to `enumerateChanges(for:from:)`, which does so when it finds the vault locked, unless the system was last handed this empty working set.

	 For all other enumerators the error gets wrapped and reported without delay, because the Files app keeps showing the vault's cached listing until it arrives.
	 */
	private func handleEnumerateItemsError(_ error: Error, for observer: NSFileProviderEnumerationObserver) {
		guard enumeratedItemIdentifier != .workingSet else {
			DDLogDebug("enumerateItems failed with: \(error) -> return empty working set array")
			notificator.isListedWorkingSetEmpty = true
			observer.didEnumerate([])
			observer.finishEnumerating(upTo: nil)
			return
		}
		DDLogError("enumerateItems failed with: \(error) for identifier: \(enumeratedItemIdentifier)")
		observer.finishEnumeratingWithError(ErrorWrapper.wrapError(error, domain: domain))
	}

	private func invalidateWorkingSet(observer: NSFileProviderChangeObserver) {
		notificator.invalidatedWorkingSet()
		observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
	}
}

private struct ListingPage {
	/// The anchor from before the first page, so that no change since then is lost.
	let start: Data
	let deliveredItemCount: Int
	let pageToken: String?
}

/// The page data that the system hands back for the next page of a listing.
struct ListingPageData: Codable {
	let start: Data
	let deliveredItemCount: Int
	/// The number of the kept page token.
	let nextPage: Int

	var page: NSFileProviderPage {
		return NSFileProviderPage((try? JSONEncoder().encode(self)) ?? Data())
	}
}

extension ListingPageData {
	init?(_ page: NSFileProviderPage) {
		guard let pageData = try? JSONDecoder().decode(ListingPageData.self, from: page.rawValue) else {
			return nil
		}
		self = pageData
	}
}
