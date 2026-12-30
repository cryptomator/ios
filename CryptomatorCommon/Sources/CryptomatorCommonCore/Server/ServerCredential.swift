//
//  ServerCredential.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import Foundation

/// The login of an account that the user sets up with a server address.
public protocol ServerCredential: Codable, Sendable {
	var identifier: String { get }

	/// Whether both open the same files as the same user, so that they can't belong to two accounts.
	func isSameLogin(as other: Self) -> Bool

	func withIdentifier(_ identifier: String) -> Self
}

extension SMBCredential: ServerCredential {
	public func isSameLogin(as other: SMBCredential) -> Bool {
		return port == other.port && host.isEqualIgnoringCase(to: other.host) && share.isEqualIgnoringCase(to: other.share) && username.isEqualIgnoringCase(to: other.username) && (domain ?? "").isEqualIgnoringCase(to: other.domain ?? "")
	}

	public func withIdentifier(_ identifier: String) -> SMBCredential {
		return SMBCredential(host: host, port: port, share: share, username: username, password: password, domain: domain, identifier: identifier)
	}

	/// The username as the login form takes it.
	public var qualifiedUsername: String {
		return domain.map { "\($0)\\\(username)" } ?? username
	}
}

extension SFTPCredential: ServerCredential {
	public func isSameLogin(as other: SFTPCredential) -> Bool {
		return isLogin(at: other.host, port: other.port) && username == other.username && basePath == other.basePath
	}

	public func isLogin(at host: String, port: UInt16) -> Bool {
		return self.port == port && self.host.isEqualIgnoringCase(to: host)
	}

	public func withIdentifier(_ identifier: String) -> SFTPCredential {
		return SFTPCredential(host: host, port: port, username: username, authentication: authentication, basePath: basePath, hostKey: hostKey, identifier: identifier)
	}

	public func withHostKey(_ hostKey: SFTPHostKey) -> SFTPCredential {
		return SFTPCredential(host: host, port: port, username: username, authentication: authentication, basePath: basePath, hostKey: hostKey, identifier: identifier)
	}
}

extension WebDAVCredential: ServerCredential {
	public func isSameLogin(as other: WebDAVCredential) -> Bool {
		guard username == other.username else {
			return false
		}
		guard let serverAddress = rootURL?.normalizedServerAddress, let otherServerAddress = other.rootURL?.normalizedServerAddress else {
			return baseURL == other.baseURL
		}
		return serverAddress == otherServerAddress
	}

	public func withIdentifier(_ identifier: String) -> WebDAVCredential {
		return WebDAVCredential(baseURL: baseURL, username: username, password: password, allowedCertificate: allowedCertificate, identifier: identifier)
	}

	/// The folder cloud-access-swift resolves vault paths against. `WebDAVClient` appends a slash only if the base URL's absolute string doesn't already end in one, so a query or fragment ending in a slash after a path without one (e.g. `…/webdav#/`) moves the root to the parent folder.
	private var rootURL: URL? {
		let base = baseURL.absoluteString.hasSuffix("/") ? baseURL : baseURL.appendingPathComponent("/")
		return URL(cloudPath: CloudPath("/"), relativeTo: base)?.absoluteURL
	}
}

extension WebDAVCredential: Equatable {
	public static func == (lhs: WebDAVCredential, rhs: WebDAVCredential) -> Bool {
		return lhs.baseURL == rhs.baseURL && lhs.username == rhs.username && lhs.password == rhs.password && lhs.allowedCertificate == rhs.allowedCertificate && lhs.identifier == rhs.identifier
	}
}

public extension String {
	/// Hosts and SMB names have no case.
	func isEqualIgnoringCase(to other: String) -> Bool {
		return compare(other, options: .caseInsensitive) == .orderedSame
	}
}
