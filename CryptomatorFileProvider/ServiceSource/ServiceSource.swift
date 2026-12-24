//
//  ServiceSource.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 03.05.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation

public class ServiceSource: NSObject, NSFileProviderServiceSource, NSXPCListenerDelegate {
	public var serviceName: NSFileProviderServiceName
	private let exportedInterface: NSXPCInterface

	private lazy var listener: NSXPCListener = {
		let listener = NSXPCListener.anonymous()
		listener.delegate = self
		listener.resume()
		return listener
	}()

	init(serviceName: NSFileProviderServiceName, exportedInterface: NSXPCInterface) {
		self.serviceName = serviceName
		self.exportedInterface = exportedInterface
	}

	public func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
		return listener.endpoint
	}

	// MARK: - NSXPCListenerDelegate

	public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
		newConnection.exportedInterface = exportedInterface
		newConnection.exportedObject = self
		weak var weakConnection = newConnection
		newConnection.interruptionHandler = {
			weakConnection?.invalidate()
		}
		let connectionID = ObjectIdentifier(newConnection)
		newConnection.invalidationHandler = {
			self.connectionDidInvalidate(connectionID)
		}
		newConnection.resume()
		return true
	}

	/// Called once a client closed its connection or is gone. The identifier is the one of the `NSXPCConnection.current()` that the client's calls saw.
	func connectionDidInvalidate(_ connectionID: ObjectIdentifier) {}
}
