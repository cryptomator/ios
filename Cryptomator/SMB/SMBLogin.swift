//
//  SMBLogin.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

/// What the user enters to sign in to a server, before they choose a share.
struct SMBLogin: Equatable {
	static let defaultPort: UInt16 = 445

	let host: String
	let port: UInt16
	let username: String
	let password: String
	let domain: String?

	/// - Parameter username: Can name a domain in front of the user, as in `DOMAIN\name`.
	init?(server: String, username: String, password: String) {
		guard let endpoint = ServerEndpoint(serverAddress: server, scheme: "smb") else {
			return nil
		}
		self.host = endpoint.host
		self.port = endpoint.port ?? Self.defaultPort
		self.password = password
		let components = username.split(separator: "\\", maxSplits: 1, omittingEmptySubsequences: false)
		if components.count == 2 {
			self.domain = components[0].isEmpty ? nil : String(components[0])
			self.username = String(components[1])
		} else {
			self.domain = nil
			self.username = username
		}
	}

	func credential(share: String, identifier: String) -> SMBCredential {
		return SMBCredential(host: host, port: port, share: share, username: username, password: password, domain: domain, identifier: identifier)
	}
}
