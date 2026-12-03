//
//  WebDAVServerProductDetector.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation
import Security

/**
 Detects a Nextcloud or ownCloud server via its `status.php`: first at the entered address, then at that address cut before each pasted WebDAV or browser path segment, longest first, then at its origin.

 A redirect counts as no answer, so the returned base always has the scheme, host and port the user entered, never ones a redirect chose.
 */
nonisolated struct WebDAVServerProductDetector {
	private static let detectableTypes: [String: WebDAVType] = ["Nextcloud": .nextcloud, "ownCloud": .ownCloud]
	private static let maxStatusLength = 64 * 1024

	private let configuration: URLSessionConfiguration

	init(configuration: URLSessionConfiguration = .ephemeral) {
		self.configuration = configuration
	}

	/// - Parameter allowedCertificate: The certificate the user accepted for this server, trusted in place of the system's trust evaluation when the server presents it.
	func detect(at url: URL, allowedCertificate: Data?) async -> (base: URL, type: WebDAVType)? {
		let session = URLSession(configuration: configuration, delegate: ProbeDelegate(allowedCertificate: allowedCertificate), delegateQueue: nil)
		defer {
			session.finishTasksAndInvalidate()
		}
		for base in Self.candidateBases(for: url) {
			if let type = await serverType(at: base, session: session) {
				return (base, type)
			}
		}
		return nil
	}

	static func normalizedBase(of url: URL) -> URL? {
		guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
			return nil
		}
		components.lowercaseScheme()
		components.percentEncodedUser = nil
		components.percentEncodedPassword = nil
		components.percentEncodedQuery = nil
		components.percentEncodedFragment = nil
		components.percentEncodedPath = trimmingTrailingSlashes(components.percentEncodedPath)
		return components.url
	}

	static func trustDecision(authenticationMethod: String, serverTrust: SecTrust?, allowedCertificate: Data?) -> (disposition: URLSession.AuthChallengeDisposition, credential: URLCredential?) {
		guard authenticationMethod == NSURLAuthenticationMethodServerTrust,
		      let serverTrust,
		      let allowedCertificate,
		      serverTrust.leafCertificateData == allowedCertificate else {
			return (.performDefaultHandling, nil)
		}
		return (.useCredential, URLCredential(trust: serverTrust))
	}

	private static func candidateBases(for url: URL) -> [URL] {
		guard let enteredBase = normalizedBase(of: url), var components = URLComponents(url: enteredBase, resolvingAgainstBaseURL: false) else {
			return []
		}
		let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
		let cutPaths = segments.indices.reversed().filter { WebDAVType.isServerPathMarker(segments[$0]) }.map { segments[..<$0].joined(separator: "/") }
		var bases = [enteredBase]
		for path in cutPaths + [""] {
			components.percentEncodedPath = trimmingTrailingSlashes(path)
			if let base = components.url, !bases.contains(base) {
				bases.append(base)
			}
		}
		return bases
	}

	private static func trimmingTrailingSlashes(_ path: String) -> String {
		guard let lastNonSlash = path.lastIndex(where: { $0 != "/" }) else {
			return ""
		}
		return String(path[...lastNonSlash])
	}

	private func serverType(at base: URL, session: URLSession) async -> WebDAVType? {
		do {
			let (bytes, response) = try await session.bytes(from: base.appending(path: "status.php"))
			defer {
				bytes.task.cancel()
			}
			guard (response as? HTTPURLResponse)?.statusCode == 200 else {
				return nil
			}
			var data = Data()
			for try await byte in bytes {
				data.append(byte)
				guard data.count <= Self.maxStatusLength else {
					return nil
				}
			}
			return try Self.detectableTypes[JSONDecoder().decode(ServerStatus.self, from: data).productname]
		} catch {
			return nil
		}
	}
}

private nonisolated struct ServerStatus: Decodable {
	let productname: String
}

private final nonisolated class ProbeDelegate: NSObject, URLSessionTaskDelegate, Sendable {
	private let allowedCertificate: Data?

	init(allowedCertificate: Data?) {
		self.allowedCertificate = allowedCertificate
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
		completionHandler(nil)
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
		let decision = WebDAVServerProductDetector.trustDecision(authenticationMethod: challenge.protectionSpace.authenticationMethod, serverTrust: challenge.protectionSpace.serverTrust, allowedCertificate: allowedCertificate)
		completionHandler(decision.disposition, decision.credential)
	}
}

private nonisolated extension SecTrust {
	var leafCertificateData: Data? {
		guard let certificate = (SecTrustCopyCertificateChain(self) as? [SecCertificate])?.first else {
			return nil
		}
		return SecCertificateCopyData(certificate) as Data
	}
}
