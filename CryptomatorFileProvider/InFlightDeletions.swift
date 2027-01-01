//
//  InFlightDeletions.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 09.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation
import os

/**
 The deletions whose workflow runs in this process, across every adapter of a vault.

 A deletion record outlives its adapter, so the adapter that a later unlock creates confirms the records it finds. A force lock leaves the old adapter's deletion running. The lock graph that both adapters share would only make the confirmation wait for it, and this registry tells the new adapter to leave the record to it. It also refuses a second deletion of the same item.
 */
final class InFlightDeletions: Sendable {
	static let shared = InFlightDeletions()

	private struct Entry: Hashable {
		let domainIdentifier: NSFileProviderDomainIdentifier
		let itemID: Int64
	}

	private let entries = OSAllocatedUnfairLock(initialState: Set<Entry>())

	/// Returns `false` when the deletion is already in flight.
	func claim(itemID: Int64, in domainIdentifier: NSFileProviderDomainIdentifier) -> Bool {
		entries.withLock { $0.insert(Entry(domainIdentifier: domainIdentifier, itemID: itemID)).inserted }
	}

	func release(itemID: Int64, in domainIdentifier: NSFileProviderDomainIdentifier) {
		_ = entries.withLock { $0.remove(Entry(domainIdentifier: domainIdentifier, itemID: itemID)) }
	}
}
