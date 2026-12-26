//
//  CacheManaging.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 10.05.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation

@objc public protocol CacheManaging: NSFileProviderServiceSource {
	/**
	 Evicts the local file belonging to the given `identifier` from the cache.

	 A file gets evicted from the cache only if it is stored in the cloud, there is no pending (or failed) upload for that file, and it can't hold an edit that was never reported.

	 `Reply` will be called with `nil` if the call was successful, otherwise the error will be passed as an `NSError`.
	 "Because communication over XPC is asynchronous, all methods in the protocol must have a return type of void. If you need to return data, you can define a reply block [...]" see: https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html
	 */
	func evictFileFromCache(with identifier: NSFileProviderItemIdentifier, reply: @escaping (NSError?) -> Void)

	/**
	 Clears the entire cache of all FileProviderDomains.

	 Only files that do not have a pending or failed upload are removed from the cache.

	 `Reply` will be called with `nil` if the call was successful, otherwise the error will be passed as an `NSError`.
	 "Because communication over XPC is asynchronous, all methods in the protocol must have a return type of void. If you need to return data, you can define a reply block [...]" see: https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html
	 */
	func clearCache(reply: @escaping (NSError?) -> Void)

	/**
	 Returns the total local cache size in bytes currently used by all FileProviderDomains.

	 - Note: Only files that do not have a pending or failed upload are counted towards the cache.

	 `Reply` will be called with the size of the local cache size in bytes if the call was successful, otherwise the error will be passed as an `NSError`.
	 "Because communication over XPC is asynchronous, all methods in the protocol must have a return type of void. If you need to return data, you can define a reply block [...]" see: https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html
	 */
	func getLocalCacheSizeInBytes(reply: @escaping (NSNumber?, NSError?) -> Void)
}

public extension CacheManaging {
	/**
	 Evicts the local file belonging to the given `identifier` from the cache.

	 A file gets evicted from the cache only if it is stored in the cloud, there is no pending (or failed) upload for that file, and it can't hold an edit that was never reported.
	 */
	func evictFileFromCache(with itemIdentifier: NSFileProviderItemIdentifier) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.evictFileFromCache(with: itemIdentifier, reply: { error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			})
		}
	}

	/// Goes on after a file that could not be evicted, and throws the first error at the end.
	func evictFilesFromCache(with itemIdentifiers: [NSFileProviderItemIdentifier]) async throws {
		var firstError: Error?
		for itemIdentifier in itemIdentifiers {
			do {
				try await evictFileFromCache(with: itemIdentifier)
			} catch {
				firstError = firstError ?? error
			}
		}
		if let firstError = firstError {
			throw firstError
		}
	}

	/**
	 Clears the entire cache of all FileProviderDomains.

	 Only files that do not have a pending or failed upload are removed from the cache.
	 */
	func clearCache() async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.clearCache { error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			}
		}
	}

	/**
	 Returns the total local cache size in bytes currently used by all FileProviderDomains.

	 - Note: Only files that do not have a pending or failed upload are counted towards the cache.
	 */
	func getLocalCacheSizeInBytes() async throws -> NSNumber? {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NSNumber?, Error>) in
			self.getLocalCacheSizeInBytes { localCacheSize, error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume(returning: localCacheSize)
				}
			}
		}
	}
}

public extension NSFileProviderServiceName {
	static let cacheManaging = NSFileProviderServiceName("org.cryptomator.ios.cache-managing")
}
