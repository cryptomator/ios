//
//  FileLookupRegister.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation
import os

/**
 Tells whether the system looked a file up by path for the access that follows.

 The system also looks a file up by path when it creates an enumerator for it. On an iPhone, that can happen right between the lookup by identifier and the access of Quick Look, so an enumerator takes back one lookup by path.

 Lookups under different names stay apart, because an item can also have a file under its former name. Items and names are kept only as hash values, so that no name of a locked vault stays in memory.
 */
public final class FileLookupRegister: Sendable {
	private struct Lookup: Equatable {
		let item: Int
		let name: Int

		init(of identifier: NSFileProviderItemIdentifier, at url: URL) {
			self.item = identifier.hashValue
			self.name = url.nfcFileName.hashValue
		}
	}

	/// The lookups by path, each until an enumerator takes it back, or until a lookup by identifier or an access of the same item and name.
	private let lookupsByPath = OSAllocatedUnfairLock(initialState: [Lookup]())

	public init() {}

	public func recordLookup(byPathOf identifier: NSFileProviderItemIdentifier, at url: URL) {
		let lookup = Lookup(of: identifier, at: url)
		lookupsByPath.withLock { $0.append(lookup) }
	}

	public func recordLookup(byIdentifierOf identifier: NSFileProviderItemIdentifier, at url: URL) {
		_ = consumeLookup(of: identifier, at: url)
	}

	/// The system names no file when it creates an enumerator, but the lookup by path comes right before.
	public func recordEnumerator(for identifier: NSFileProviderItemIdentifier) {
		let item = identifier.hashValue
		lookupsByPath.withLock { lookups in
			if let index = lookups.lastIndex(where: { $0.item == item }) {
				lookups.remove(at: index)
			}
		}
	}

	/// Returns how the file was looked up and forgets it, so that the next access needs a lookup of its own. Without a recorded lookup, the access counts as one by identifier.
	public func consumeLookup(of identifier: NSFileProviderItemIdentifier, at url: URL) -> FileAccessKind {
		let lookup = Lookup(of: identifier, at: url)
		return lookupsByPath.withLock { lookups in
			guard lookups.contains(lookup) else {
				return .byIdentifier
			}
			lookups.removeAll { $0 == lookup }
			return .byPath
		}
	}
}
