//
//  FileProviderEnumerator.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 24.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import FileProvider

/// @unchecked Sendable: every stored property is an immutable `let`
public class FileProviderEnumerator: NSObject, NSFileProviderEnumerator, @unchecked Sendable {
	private let enumeratedItemIdentifier: NSFileProviderItemIdentifier
	private let notificator: FileProviderNotificatorType
	private let domain: NSFileProviderDomain
	private let dbPath: URL
	private let adapterProvider: FileProviderAdapterProviding
	private let localURLProvider: LocalURLProviderType
	private let taskRegistrator: SessionTaskRegistrator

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

		var pageToken: String?
		if page != NSFileProviderPage.initialPageSortedByDate as NSFileProviderPage, page != NSFileProviderPage.initialPageSortedByName as NSFileProviderPage {
			pageToken = String(data: page.rawValue, encoding: .utf8)
		}
		DDLogDebug("enumerateItems called for identifier: \(enumeratedItemIdentifier) - initialPage \(pageToken == nil)")
		// nonisolated(unsafe): fileproviderd observer, used sequentially by a single closure until it finishes enumerating
		nonisolated(unsafe) let observer = observer
		adapterProvider.unlockMonitor.execute { [pageToken] in
			let adapter: FileProviderAdapterType
			do {
				adapter = try self.adapterProvider.getAdapter(forDomain: self.domain, dbPath: self.dbPath, delegate: self.localURLProvider, notificator: self.notificator, taskRegistrator: self.taskRegistrator)
			} catch {
				self.handleEnumerateItemsError(error, for: observer)
				return
			}
			if self.enumeratedItemIdentifier != .workingSet {
				self.notificator.trackListing(of: self.enumeratedItemIdentifier)
			}
			Task { @MainActor in
				do {
					let itemList = try await adapter.enumerateItems(for: self.enumeratedItemIdentifier, withPageToken: pageToken)
					DDLogDebug("enumerateItems returned \(itemList.items.count) items for identifier: \(self.enumeratedItemIdentifier)")
					observer.didEnumerate(itemList.items)
					observer.finishEnumerating(upTo: itemList.nextPageToken)
				} catch let error as NSFileProviderError where error.code == .notAuthenticated {
					// The vault is unlocked here, so the cloud refused the credential. Wrapping it shows the sign-in error.
					self.handleEnumerateItemsError(error, for: observer)
				} catch {
					DDLogError("enumerateItems failed with: \(error) for identifier: \(self.enumeratedItemIdentifier)")
					observer.finishEnumeratingWithError(error)
				}
			}
		}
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
			adapter = try adapterProvider.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProvider, notificator: notificator, taskRegistrator: taskRegistrator)
		} catch {
			if workingSetSyncAnchor.invalidated {
				DDLogDebug("Working set for \(domain.displayName) is already invalidated -> return empty array")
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
		let itemsDelete = notificator.getItemIdentifiersToDeleteFromWorkingSet()
		DDLogDebug("Remove \(itemsDelete.count) items from the working set")

		let itemsUpdate = notificator.popUpdateWorkingSetItems()
		DDLogDebug("Updated \(itemsUpdate.count) items from the working set")
		observer.didDeleteItems(withIdentifiers: itemsDelete)
		observer.didUpdate(itemsUpdate)
		observer.finishEnumeratingChanges(upTo: currentSyncAnchor, moreComing: false)
	}

	/// The change log keeps decrypted names after the vault locks, so they are read and handed to the observer only while the vault stays unlocked.
	private func enumerateContainerChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
		let limit = Self.changeLimit(for: observer)
		var currentAnchor: Data?
		_ = adapterProvider.performWhileUnlocked(domainIdentifier: domain.identifier) {
			guard case let .changes(items, changesAnchor) = notificator.containerChanges(for: enumeratedItemIdentifier, since: anchor.rawValue, limit: limit) else {
				return
			}
			DDLogDebug("Enumerate changes for: \(enumeratedItemIdentifier.rawValue) delivered: \(items.map(\.itemIdentifier.rawValue))")
			observer.didUpdate(items)
			currentAnchor = changesAnchor
		}
		guard let currentAnchor = currentAnchor else {
			DDLogDebug("Enumerate changes for: \(enumeratedItemIdentifier.rawValue) expired")
			observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
			return
		}
		observer.finishEnumeratingChanges(upTo: NSFileProviderSyncAnchor(currentAnchor), moreComing: false)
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

	 If this gets called for a working set enumerator, it reports an empty working set, so that recently accessed items cannot be found in the global Siri search or in Recents while the vault is locked. Invalidating the working set cache with `NSFileProviderErrorSyncAnchorExpired` is left to `enumerateChanges(for:from:)`, which does so when it finds the vault locked.

	 For all other enumerators the error gets wrapped and reported without delay, because the Files app keeps showing the vault's cached listing until it arrives.
	 */
	private func handleEnumerateItemsError(_ error: Error, for observer: NSFileProviderEnumerationObserver) {
		guard enumeratedItemIdentifier != .workingSet else {
			DDLogDebug("enumerateItems failed with: \(error) -> return empty working set array")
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
