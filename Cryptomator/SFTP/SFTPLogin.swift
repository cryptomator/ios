//
//  SFTPLogin.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import Foundation

/// What the user enters to sign in to a server, before they trust its key.
struct SFTPLogin: Equatable {
	static let defaultPort: UInt16 = 22

	let host: String
	let port: UInt16
	let username: String
	let authentication: SFTPAuthentication
	let startFolder: CloudPath?

	/// - Parameter startFolder: Relative to the home folder on the server unless it starts with a slash. An empty text stands for the home folder.
	init?(server: String, username: String, authentication: SFTPAuthentication, startFolder: String) {
		guard let endpoint = ServerEndpoint(serverAddress: server, scheme: "sftp") else {
			return nil
		}
		self.host = endpoint.host
		self.port = endpoint.port ?? Self.defaultPort
		self.username = username
		self.authentication = authentication
		self.startFolder = Self.parse(startFolder: startFolder)
	}

	private static func parse(startFolder: String) -> CloudPath? {
		var path = startFolder.trimmingCharacters(in: .whitespacesAndNewlines)
		while path.count > 1, path.hasSuffix("/") {
			path.removeLast()
		}
		if path == "~" {
			return nil
		} else if path.hasPrefix("~/") {
			path.removeFirst(2)
		}
		return path.isEmpty ? nil : CloudPath(path)
	}

	func credential(hostKey: SFTPHostKey, identifier: String) -> SFTPCredential {
		return SFTPCredential(host: host, port: port, username: username, authentication: authentication, basePath: startFolder, hostKey: hostKey, identifier: identifier)
	}
}
