//
//  URLComponents+ServerAddress.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

nonisolated extension URLComponents {
	/// - Parameter schemes: The accepted schemes. The first one is assumed if the address has none.
	init?(serverAddress: String, schemes: [String] = ["https", "http"], ignoresUser: Bool = false) {
		let trimmedServer = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
		// A leading scheme only: `URLComponents` parses `host:8443` as scheme `host`, and `://` may also occur inside a query.
		let hasScheme = trimmedServer.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
		guard let defaultScheme = schemes.first,
		      var components = URLComponents(string: hasScheme ? trimmedServer : "\(defaultScheme)://\(trimmedServer)"),
		      let scheme = components.scheme?.lowercased(), schemes.contains(scheme),
		      let host = components.host, !host.isEmpty,
		      ignoresUser || (components.percentEncodedUser == nil && components.percentEncodedPassword == nil) else {
			return nil
		}
		components.lowercaseScheme()
		components.trimTrailingSlashes()
		self = components
	}
}

/// The part of a server address that a server other than a web server needs. Whatever else a pasted address holds is ignored.
nonisolated struct ServerEndpoint: Equatable {
	let host: String
	/// `nil` if the address names no port.
	let port: UInt16?

	init?(serverAddress: String, scheme: String) {
		guard let components = URLComponents(serverAddress: serverAddress, schemes: [scheme], ignoresUser: true), let host = components.host else {
			return nil
		}
		// `URLComponents` keeps the brackets around an IPv6 address.
		self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
		guard let port = components.port else {
			self.port = nil
			return
		}
		guard let port = UInt16(exactly: port), port > 0 else {
			return nil
		}
		self.port = port
	}

	/// The address as a form or a list shows it, which leaves out the usual port.
	static func address(host: String, port: UInt16, defaultPort: UInt16) -> String {
		let host = host.contains(":") ? "[\(host)]" : host
		return port == defaultPort ? host : "\(host):\(port)"
	}
}
