//
//  CacheManagingServiceSource.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 10.05.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import FileProvider
import Foundation

/// @unchecked Sendable: `signalItemUpdate` is assigned before the service source is handed to fileproviderd, and nothing else is mutated after init
public class CacheManagingServiceSource: ServiceSource, CacheManaging, @unchecked Sendable {
	let domainProvider: NSFileProviderDomainProvider
	let cachedManagerFactory: CachedFileManagerFactory
	/// Signals in order with the admission of a deletion, which a lookup followed by a signal would not.
	public var signalItemUpdate: ((NSFileProviderItemIdentifier) -> Void)?

	public convenience init() {
		self.init(cachedManagerFactory: CachedFileDBManagerFactory.shared, domainProvider: NSFileProviderManager.default)
	}

	init(cachedManagerFactory: CachedFileManagerFactory, domainProvider: NSFileProviderDomainProvider) {
		self.cachedManagerFactory = cachedManagerFactory
		self.domainProvider = domainProvider
		super.init(serviceName: .cacheManaging, exportedInterface: NSXPCInterface(with: CacheManaging.self))
	}

	public func evictFileFromCache(with identifier: NSFileProviderItemIdentifier, reply: @escaping (NSError?) -> Void) {
		guard let domainIdentifier = identifier.domainIdentifier else {
			DDLogError("Evict file from cache no domainIdentifier found for itemIdentifier: \(identifier)")
			reply(XPCErrorHelper.bridgeError(FileProviderXPCConnectorError.domainNotFound))
			return
		}
		let domain = NSFileProviderDomain(identifier: domainIdentifier)
		do {
			try VaultDatabaseError.wrapDatabaseError(during: "Evicting a file from the cache") {
				let cacheManager = try cachedManagerFactory.createCachedFileManager(for: domain)
				try cacheManager.evictCachedFile(for: identifier)
			}
			signalItemUpdate?(identifier)
			reply(nil)
		} catch {
			DDLogError("Evict file from cache failed with error: \(error)")
			reply(XPCErrorHelper.bridgeError(error))
		}
	}

	public func clearCache(reply: @escaping (NSError?) -> Void) {
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		Task {
			do {
				let domains = try await domainProvider.getDomains()
				try clearCache(for: domains)
				reply(nil)
			} catch {
				reply(XPCErrorHelper.bridgeError(error))
			}
		}
	}

	public func getLocalCacheSizeInBytes(reply: @escaping (NSNumber?, NSError?) -> Void) {
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		Task {
			do {
				let domains = try await domainProvider.getDomains()
				let totalCacheSize = try getLocalCacheSizeInBytes(for: domains)
				reply(totalCacheSize as NSNumber, nil)
			} catch {
				reply(nil, XPCErrorHelper.bridgeError(error))
			}
		}
	}

	private func clearCache(for domains: [NSFileProviderDomain]) throws {
		var firstError: Error?
		for domain in domains {
			do {
				try VaultDatabaseError.wrapDatabaseError(during: "Clearing the cache") {
					let cacheManager = try cachedManagerFactory.createCachedFileManager(for: domain)
					try cacheManager.clearCache()
				}
			} catch {
				DDLogError("Clearing the cache of vault \(domain.identifier.rawValue) failed with error: \(error)")
				firstError = firstError ?? error
			}
		}
		if let firstError = firstError {
			throw firstError
		}
	}

	private func getLocalCacheSizeInBytes(for domains: [NSFileProviderDomain]) throws -> Int {
		return try VaultDatabaseError.wrapDatabaseError(during: "Reading the cache size") {
			try domains.reduce(0) {
				let cacheManager = try cachedManagerFactory.createCachedFileManager(for: $1)
				let cacheSizeInBytes = try cacheManager.getLocalCacheSizeInBytes()
				return $0 + cacheSizeInBytes
			}
		}
	}
}
