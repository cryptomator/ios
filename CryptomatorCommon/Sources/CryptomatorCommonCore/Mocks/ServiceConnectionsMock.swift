//
//  ServiceConnectionsMock.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 24.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import FileProvider
import Foundation
import os

/**
 The connections that a connector mock hands out, recorded per service.

 @unchecked Sendable: `state` is guarded by its lock
 */
final class ServiceConnectionsMock: @unchecked Sendable {
	private struct State {
		var proxies = [NSFileProviderServiceName: Any]()
		var errors = [NSFileProviderServiceName: [Error?]]()
		var openedDomainIdentifiers = [NSFileProviderServiceName: [NSFileProviderDomainIdentifier?]]()
		var invalidatedConnections = [NSFileProviderServiceName: [Int]]()
	}

	private let state = OSAllocatedUnfairLock(uncheckedState: State())

	func setProxy(_ proxy: Any, for serviceName: NSFileProviderServiceName) {
		state.withLockUnchecked { $0.proxies[serviceName] = proxy }
	}

	/// The next connections to the service break with the given errors, in order. A connection whose error is `nil` works, and so does every connection after the last error. A call reaches the service in every case, but the reply of a broken connection comes after its error.
	func setErrors(_ errors: [Error?], for serviceName: NSFileProviderServiceName) {
		state.withLockUnchecked { $0.errors[serviceName] = errors }
	}

	func openedDomainIdentifiers(for serviceName: NSFileProviderServiceName) -> [NSFileProviderDomainIdentifier?] {
		state.withLockUnchecked { $0.openedDomainIdentifiers[serviceName] ?? [] }
	}

	/// The positions of the service's connections in the order they were opened, sorted by when they were invalidated.
	func invalidatedConnections(for serviceName: NSFileProviderServiceName) -> [Int] {
		state.withLockUnchecked { $0.invalidatedConnections[serviceName] ?? [] }
	}

	func proxy(for serviceName: NSFileProviderServiceName) -> Any? {
		state.withLockUnchecked { $0.proxies[serviceName] }
	}

	func connect<T>(to serviceName: NSFileProviderServiceName, domainIdentifier: NSFileProviderDomainIdentifier?, proxy: Any?, doneHandler: @escaping () -> Void) throws -> XPC<T> {
		guard let castedProxy = proxy as? T else {
			throw FileProviderXPCConnectorError.typeMismatch
		}
		let (connection, error) = state.withLockUnchecked { state -> (Int, Error?) in
			let connection = state.openedDomainIdentifiers[serviceName, default: []].count
			state.openedDomainIdentifiers[serviceName, default: []].append(domainIdentifier)
			guard let error = state.errors[serviceName]?.first else {
				return (connection, nil)
			}
			state.errors[serviceName]?.removeFirst()
			return (connection, error)
		}
		let invalidate = {
			let isFirstInvalidation = self.state.withLockUnchecked { state in
				guard state.invalidatedConnections[serviceName]?.contains(connection) != true else {
					return false
				}
				state.invalidatedConnections[serviceName, default: []].append(connection)
				return true
			}
			if isFirstInvalidation {
				doneHandler()
			}
		}
		return XPC(proxy: castedProxy, doneHandler: invalidate, makeProxy: { onError in
			if let error {
				onError(error)
			}
			return castedProxy
		})
	}
}

#endif
