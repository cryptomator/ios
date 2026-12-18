//
//  URLComponents+Normalization.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

public extension URLComponents {
	/// Foundation's `scheme` setter re-encodes the host, which turns the IPv6 zone `%25252` (interface 252) into `%252` (interface 2), so the host is put back afterwards.
	mutating func lowercaseScheme() {
		let encodedHost = encodedHost
		scheme = scheme?.lowercased()
		self.encodedHost = encodedHost
	}

	mutating func removeDefaultPort() {
		switch (scheme?.lowercased(), port) {
		case ("https", 443), ("http", 80):
			port = nil
		default:
			break
		}
	}

	mutating func trimTrailingSlashes() {
		let path = percentEncodedPath
		guard path.hasSuffix("/") else {
			return
		}
		percentEncodedPath = path.lastIndex { $0 != "/" }.map { String(path[...$0]) } ?? ""
	}
}

public extension URL {
	/// Equal for two URLs of the same server location that differ only in the case of scheme or host, an explicit default port, or trailing slashes.
	var normalizedServerAddress: String? {
		guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
			return nil
		}
		components.lowercaseScheme()
		components.encodedHost = components.encodedHost?.lowercased()
		components.removeDefaultPort()
		components.trimTrailingSlashes()
		return components.string
	}
}
