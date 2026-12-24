//
//  FileProviderConnectorMock.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 11.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation
import os
@testable import CryptomatorCommonCore

/// @unchecked Sendable: test double, never touched concurrently
final class FileProviderConnectorMock: FileProviderConnector, @unchecked Sendable {
	/// Serves every service without a proxy in `connections`.
	var proxy: Any?
	let connections = ServiceConnectionsMock()
	var passedServiceName: NSFileProviderServiceName?
	var passedDomainIdentifier: NSFileProviderDomainIdentifier?
	var passedDomainIdentifiers: [NSFileProviderDomainIdentifier] {
		passedDomainIdentifiersLock.withLock { $0 }
	}

	var passedDomain: NSFileProviderDomain?
	var doneHandler: (() -> Void)?
	var xpcInvalidationCallCount = 0
	/// Makes `getXPC(serviceName:domainIdentifier:)` hang, as when the File Provider extension doesn't respond.
	var hangs = false
	/// Delays `getXPC(serviceName:domainIdentifier:)`, as when the File Provider extension answers late.
	var connectionDelay: Duration?
	private let passedDomainIdentifiersLock = OSAllocatedUnfairLock(initialState: [NSFileProviderDomainIdentifier]())

	func getXPC<T>(serviceName: NSFileProviderServiceName, domainIdentifier: NSFileProviderDomainIdentifier) async throws -> XPC<T> {
		if hangs {
			try await Task.sleep(for: .seconds(3600))
		}
		if let connectionDelay {
			try await Task.sleep(for: connectionDelay)
		}
		passedServiceName = serviceName
		passedDomainIdentifier = domainIdentifier
		passedDomainIdentifiersLock.withLock { $0.append(domainIdentifier) }
		return try connect(to: serviceName, domainIdentifier: domainIdentifier)
	}

	func getXPC<T>(serviceName: NSFileProviderServiceName, domain: NSFileProviderDomain?) async throws -> XPC<T> {
		passedServiceName = serviceName
		passedDomain = domain
		return try connect(to: serviceName, domainIdentifier: domain?.identifier)
	}

	private func connect<T>(to serviceName: NSFileProviderServiceName, domainIdentifier: NSFileProviderDomainIdentifier?) throws -> XPC<T> {
		return try connections.connect(to: serviceName, domainIdentifier: domainIdentifier, proxy: connections.proxy(for: serviceName) ?? proxy, doneHandler: {
			self.doneHandler?()
			self.xpcInvalidationCallCount += 1
		})
	}
}
