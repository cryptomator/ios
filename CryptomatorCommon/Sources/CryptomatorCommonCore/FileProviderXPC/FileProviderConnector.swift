//
//  FileProviderConnector.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 26.07.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Dependencies
import FileProvider
import Foundation
import os

public protocol FileProviderConnector: Sendable {
	func getXPC<T>(serviceName: NSFileProviderServiceName, domain: NSFileProviderDomain?) async throws -> XPC<T>
	func getXPC<T>(serviceName: NSFileProviderServiceName, domainIdentifier: NSFileProviderDomainIdentifier) async throws -> XPC<T>
}

public extension FileProviderConnector {
	func invalidateXPC<T>(_ xpc: XPC<T>) {
		xpc.doneHandler()
	}

	/**
	 Calls a service through its reply API. Returns `fallback` if the connection fails, or at the deadline if it never comes up or the service never replies. An async wrapper can't be bounded like this, because its continuation never resumes without a reply.

	 Runs on the main actor, so that the deadline can't pass between its check and the call.
	 */
	@MainActor
	func callWithDeadline<Service, Value: Sendable>(serviceName: NSFileProviderServiceName, domainIdentifier: NSFileProviderDomainIdentifier, timeout: Duration, fallback: Value, _ call: @escaping @Sendable (Service, @escaping @Sendable (Value) -> Void) -> Void) async -> Value {
		let reply = OneShotSignal<Value>()
		let deadlinePassed = OSAllocatedUnfairLock(initialState: false)
		let deadline = Task {
			try await Task.sleep(for: timeout)
			deadlinePassed.withLock { $0 = true }
			DDLogError("The service \(serviceName.rawValue) for domain \(domainIdentifier.rawValue) didn't reply within \(timeout)")
			reply.fulfill(fallback)
		}
		Task {
			let xpc: XPC<Service>
			do {
				xpc = try await getXPC(serviceName: serviceName, domainIdentifier: domainIdentifier)
			} catch {
				DDLogError("Getting the service \(serviceName.rawValue) for domain \(domainIdentifier.rawValue) failed with error: \(error)")
				reply.fulfill(fallback)
				return
			}
			defer {
				invalidateXPC(xpc)
			}
			guard !deadlinePassed.withLock({ $0 }) else {
				return
			}
			let settleOnBrokenConnection: @Sendable (Error) -> Void = { error in
				DDLogError("The service \(serviceName.rawValue) for domain \(domainIdentifier.rawValue) failed with error: \(error)")
				reply.fulfill(fallback)
			}
			// The proxy from `getXPC` only logs a broken connection, so the call would wait for the deadline. A proxy derived from it settles the call instead. A test double that is no XPC proxy is called as it is.
			let derivedProxy = (xpc.proxy as? NSXPCProxyCreating)?.remoteObjectProxyWithErrorHandler(settleOnBrokenConnection) as? Service
			call(derivedProxy ?? xpc.proxy) { reply.fulfill($0) }
			// Holds the connection until the call settles. The deadline settles a call whose reply never comes.
			_ = try? await reply.value
		}
		let result = (try? await reply.value) ?? fallback
		deadline.cancel()
		return result
	}
}

private enum FileProviderConnectorKey: DependencyKey {
	static var liveValue: FileProviderConnector {
		FileProviderXPCConnector()
	}

	#if DEBUG
	static let testValue: FileProviderConnector = UnimplementedFileProviderConnector()
	#endif
}

public extension DependencyValues {
	var fileProviderConnector: FileProviderConnector {
		get { self[FileProviderConnectorKey.self] }
		set { self[FileProviderConnectorKey.self] = newValue }
	}
}

public struct XPC<T> {
	public let proxy: T
	let doneHandler: () -> Void
}

public enum FileProviderXPCConnectorError: Error {
	case serviceNotSupported
	case rawProxyCastingFailed
	case typeMismatch
	case domainNotFound
}

public final class FileProviderXPCConnector: FileProviderConnector {
	public func getXPC<T>(serviceName: NSFileProviderServiceName, domainIdentifier: NSFileProviderDomainIdentifier) async throws -> XPC<T> {
		let domains = try await NSFileProviderManager.domains()
		guard let domain = domains.first(where: { $0.identifier == domainIdentifier }) else {
			throw FileProviderXPCConnectorError.domainNotFound
		}
		return try await getXPC(serviceName: serviceName, domain: domain)
	}

	public func getXPC<T>(serviceName: NSFileProviderServiceName, domain: NSFileProviderDomain?) async throws -> XPC<T> {
		var url = NSFileProviderManager.default.documentStorageURL
		if let domain = domain {
			url.appendPathComponent(domain.pathRelativeToDocumentStorage)
		}
		let services = try await FileManager.default.fileProviderServicesForItem(at: url)
		guard let desiredService = services[serviceName] else {
			throw FileProviderXPCConnectorError.serviceNotSupported
		}
		let connection = try await desiredService.fileProviderConnection()
		guard let type = T.self as AnyObject as? Protocol else {
			throw FileProviderXPCConnectorError.typeMismatch
		}
		connection.remoteObjectInterface = NSXPCInterface(with: type)
		connection.resume()
		let rawProxy = connection.remoteObjectProxyWithErrorHandler { errorAccessingRemoteObject in
			DDLogError("remoteObjectProxy failed with error: \(errorAccessingRemoteObject)")
		}
		guard let proxy = rawProxy as? T else {
			throw FileProviderXPCConnectorError.rawProxyCastingFailed
		}
		return XPC(proxy: proxy, doneHandler: {
			connection.invalidate()
		})
	}
}

public extension XPC {
	init(proxy: T) {
		self.init(proxy: proxy, doneHandler: {})
	}
}

#if DEBUG
private struct UnimplementedFileProviderConnector: FileProviderConnector {
	func getXPC<T>(serviceName: NSFileProviderServiceName, domain: NSFileProviderDomain?) async throws -> XPC<T> {
		reportIssue("\(Self.self).getXPC(serviceName:domain:) not implemented")
		throw UnimplementedError()
	}

	func getXPC<T>(serviceName: NSFileProviderServiceName, domainIdentifier: NSFileProviderDomainIdentifier) async throws -> XPC<T> {
		reportIssue("\(Self.self).getXPC(serviceName:domainIdentifier:) not implemented")
		throw UnimplementedError()
	}

	private struct UnimplementedError: Error {}
}
#endif
