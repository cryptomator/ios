//
//  WebDAVServerProductDetectorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import os
import Security
import XCTest
@testable import Cryptomator

@MainActor
class WebDAVServerProductDetectorTests: XCTestCase {
	private var detector: WebDAVServerProductDetector!

	override func setUp() async throws {
		try await super.setUp()
		StatusURLProtocolStub.reset()
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [StatusURLProtocolStub.self]
		detector = WebDAVServerProductDetector(configuration: configuration)
	}

	func testFallsBackToOriginKeepingPort() async throws {
		StatusURLProtocolStub.stub("https://host:8443/status.php", status: 200, body: #"{"installed":true,"productname":"Nextcloud"}"#)

		let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: "https://host:8443/cloud/")), allowedCertificate: nil)

		XCTAssertEqual("https://host:8443", detectedServer?.base.absoluteString)
		XCTAssertEqual(.nextcloud, detectedServer?.type)
		XCTAssertEqual(["https://host:8443/cloud/status.php", "https://host:8443/status.php"], StatusURLProtocolStub.requestedURLs)
	}

	func testReturnsEnteredBaseThatAnswers() async throws {
		StatusURLProtocolStub.stub("https://host:8443/cloud/status.php", status: 200, body: #"{"productname":"ownCloud"}"#)

		let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: "https://host:8443/cloud")), allowedCertificate: nil)

		XCTAssertEqual("https://host:8443/cloud", detectedServer?.base.absoluteString)
		XCTAssertEqual(.ownCloud, detectedServer?.type)
		XCTAssertEqual(["https://host:8443/cloud/status.php"], StatusURLProtocolStub.requestedURLs)
	}

	func testCutsPastedServerPathBeforeFallingBackToOrigin() async throws {
		StatusURLProtocolStub.stub("https://host/nextcloud/status.php", status: 200, body: #"{"productname":"Nextcloud"}"#)

		let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: "https://host/nextcloud/remote.php/dav?x=1")), allowedCertificate: nil)

		XCTAssertEqual("https://host/nextcloud", detectedServer?.base.absoluteString)
		XCTAssertEqual(.nextcloud, detectedServer?.type)
		XCTAssertEqual(["https://host/nextcloud/remote.php/dav/status.php", "https://host/nextcloud/status.php"], StatusURLProtocolStub.requestedURLs)
	}

	func testProbesEnteredInstallationPathWithMarkerSegment() async throws {
		StatusURLProtocolStub.stub("https://host/apps/team/status.php", status: 200, body: #"{"productname":"Nextcloud"}"#)

		let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: "https://host/apps/team")), allowedCertificate: nil)

		XCTAssertEqual("https://host/apps/team", detectedServer?.base.absoluteString)
		XCTAssertEqual(["https://host/apps/team/status.php"], StatusURLProtocolStub.requestedURLs)
	}

	func testProbesInstallationPathBeforePastedBrowserPath() async throws {
		StatusURLProtocolStub.stub("https://host/apps/team/status.php", status: 200, body: #"{"productname":"Nextcloud"}"#)

		let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: "https://host/apps/team/index.php/apps/files")), allowedCertificate: nil)

		XCTAssertEqual("https://host/apps/team", detectedServer?.base.absoluteString)
		XCTAssertEqual(["https://host/apps/team/index.php/apps/files/status.php", "https://host/apps/team/index.php/status.php", "https://host/apps/team/status.php"], StatusURLProtocolStub.requestedURLs)
	}

	func testTrimsSlashesBeforeCutMarker() async throws {
		StatusURLProtocolStub.stub("https://host/team/status.php", status: 200, body: #"{"productname":"Nextcloud"}"#)

		let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: "https://host/team//remote.php/dav")), allowedCertificate: nil)

		XCTAssertEqual("https://host/team", detectedServer?.base.absoluteString)
		XCTAssertEqual(["https://host/team//remote.php/dav/status.php", "https://host/team/status.php"], StatusURLProtocolStub.requestedURLs)
	}

	func testKeepsEnteredPathWithoutMarker() async throws {
		let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: "https://host/team//cloud")), allowedCertificate: nil)

		XCTAssertNil(detectedServer)
		XCTAssertEqual(["https://host/team//cloud/status.php", "https://host/status.php"], StatusURLProtocolStub.requestedURLs)
	}

	func testNormalizedBase() throws {
		let expectations = [
			("HTTPS://user:secret@Host/NextCloud/remote.php//?q=1#files", "https://Host/NextCloud/remote.php"),
			("https://host///", "https://host"),
			("http://[fe80::1%25252]:8080/Cloud/", "http://[fe80::1%25252]:8080/Cloud"),
			("HTTP://[fe80::1%25252]:8080", "http://[fe80::1%25252]:8080")
		]
		for (input, expected) in expectations {
			XCTAssertEqual(expected, try WebDAVServerProductDetector.normalizedBase(of: XCTUnwrap(URL(string: input)))?.absoluteString, input)
		}
	}

	func testProbesNormalizedBasesOnce() async throws {
		for enteredURL in ["https://host/remote.php/webdav/", "HTTPS://user:secret@host/remote.php/webdav#files"] {
			StatusURLProtocolStub.reset()

			let detectedServer = try await detector.detect(at: XCTUnwrap(URL(string: enteredURL)), allowedCertificate: nil)

			XCTAssertNil(detectedServer, enteredURL)
			XCTAssertEqual(["https://host/remote.php/webdav/status.php", "https://host/status.php"], StatusURLProtocolStub.requestedURLs, enteredURL)
		}
	}

	func testOversizedStatusCountsAsNoAnswerAndStopsLoading() async throws {
		let stopped = expectation(description: "status.php stopped loading")
		stopped.assertForOverFulfill = false
		StatusURLProtocolStub.observeStops { url in
			if url == "https://host/status.php" {
				stopped.fulfill()
			}
		}
		let padding = String(repeating: "x", count: 70 * 1024)
		StatusURLProtocolStub.stub("https://host/status.php", status: 200, body: #"{"productname":"Nextcloud","padding":""# + padding + #""}"#, finishes: false)
		let detected = expectation(description: "detection finished")
		let detector = try XCTUnwrap(detector)
		Task {
			let detectedServer = await detector.detect(at: URL(string: "https://host")!, allowedCertificate: nil)
			XCTAssertNil(detectedServer)
			detected.fulfill()
		}

		await fulfillment(of: [detected, stopped], timeout: 120)
	}

	func testTrustDecisionAcceptsOnlyTheAcceptedLeafCertificate() throws {
		let serverTrust = try Self.makeTrust(certificate: Self.certificateA)
		let decide = { (method: String, allowedCertificate: Data?) in
			WebDAVServerProductDetector.trustDecision(authenticationMethod: method, serverTrust: serverTrust, allowedCertificate: allowedCertificate)
		}

		let accepted = decide(NSURLAuthenticationMethodServerTrust, Self.certificateA)
		XCTAssertEqual(.useCredential, accepted.disposition)
		XCTAssertNotNil(accepted.credential)
		for (method, allowedCertificate) in [(NSURLAuthenticationMethodServerTrust, Self.certificateB), (NSURLAuthenticationMethodServerTrust, nil), (NSURLAuthenticationMethodHTTPBasic, Self.certificateA)] {
			let decision = decide(method, allowedCertificate)
			XCTAssertEqual(.performDefaultHandling, decision.disposition, method)
			XCTAssertNil(decision.credential, method)
		}
	}

	// Throwaway self-signed certificates for the trust decision, no private key kept.
	private static let certificateA = Data(base64Encoded: "MIIBZjCCAQ6gAwIBAgIUKp+rgPqEpdbHE5Pdjs6tv3pU9gUwCgYIKoZIzj0EAwIwGjEYMBYGA1UEAwwPcHJvYmUtYS5leGFtcGxlMB4XDTI2MTIwMzE1NTQxNFoXDTM2MTEzMDE1NTQxNFowGjEYMBYGA1UEAwwPcHJvYmUtYS5leGFtcGxlMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEuEuVW/Kj+K+Z8pqJnieSImDo7a18rXKJBCCV/jollOafXNeMBc69Ropc/dawEmhT7oW+VPfCuMrwvUdzmxOyaqMyMDAwHQYDVR0OBBYEFLAemJ+EAvbBm7aq87YnQcBrIHXUMA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDRgAwQwIgVwX8eMc1iIH04DEPEMWKwQ4HS6ETJ+20O4+yztEsmBsCH3gyx4UDynLvu+XPS2Mut3FYElQRm16LDuFTGxjuzcM=")!
	private static let certificateB = Data(base64Encoded: "MIIBZzCCAQ6gAwIBAgIUaC0RSExfBaWANmVjSbPnhISMynowCgYIKoZIzj0EAwIwGjEYMBYGA1UEAwwPcHJvYmUtYi5leGFtcGxlMB4XDTI2MTIwMzE1NTQxNFoXDTM2MTEzMDE1NTQxNFowGjEYMBYGA1UEAwwPcHJvYmUtYi5leGFtcGxlMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEFB9bBxptMpokpTLPq8Cg0Siw1SEcip5V//vGbdmPnU0pci+TVBnfnyu/HmziGe0sB5hJYvYH7U6IPeLqZ6M0cKMyMDAwHQYDVR0OBBYEFOb0tp0+kvpRpK8AESCPkZxQeOzcMA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDRwAwRAIgLuGWNtwBDqFZ95wnCkFeNKi0bOfeQoCghocsOSoZ4r8CID7U+NPa+K8pOmPfu9Y4j5KPEB9wugpwzTTGoCxl25Vk")!

	private static func makeTrust(certificate: Data) throws -> SecTrust {
		let secCertificate = try XCTUnwrap(SecCertificateCreateWithData(nil, certificate as CFData))
		var trust: SecTrust?
		XCTAssertEqual(errSecSuccess, SecTrustCreateWithCertificates(secCertificate, SecPolicyCreateBasicX509(), &trust))
		return try XCTUnwrap(trust)
	}

	func testIgnoresOtherProductsInvalidBodiesAndErrors() async throws {
		let url = try XCTUnwrap(URL(string: "https://host/cloud"))
		for (status, body) in [(200, #"{"productname":"Seafile"}"#), (200, "<html></html>"), (500, #"{"productname":"Nextcloud"}"#)] {
			StatusURLProtocolStub.reset()
			StatusURLProtocolStub.stub("https://host/cloud/status.php", status: status, body: body)
			StatusURLProtocolStub.stub("https://host/status.php", status: status, body: body)

			let detectedServer = await detector.detect(at: url, allowedCertificate: nil)

			XCTAssertNil(detectedServer, body)
		}
	}

	func testRedirectCountsAsNoAnswer() async throws {
		let url = try XCTUnwrap(URL(string: "https://host/cloud"))
		for location in ["/login", "https://other.example/status.php", "http://host/status.php"] {
			StatusURLProtocolStub.reset()
			StatusURLProtocolStub.stub("https://host/cloud/status.php", status: 302, headers: ["Location": location])
			StatusURLProtocolStub.stub("https://host/status.php", status: 302, headers: ["Location": location])
			StatusURLProtocolStub.stub("https://host/login", status: 200, body: #"{"productname":"Nextcloud"}"#)
			StatusURLProtocolStub.stub("https://other.example/status.php", status: 200, body: #"{"productname":"Nextcloud"}"#)
			StatusURLProtocolStub.stub("http://host/status.php", status: 200, body: #"{"productname":"Nextcloud"}"#)

			let detectedServer = await detector.detect(at: url, allowedCertificate: nil)

			XCTAssertNil(detectedServer, location)
			XCTAssertEqual(["https://host/cloud/status.php", "https://host/status.php"], StatusURLProtocolStub.requestedURLs, location)
		}
	}
}

private final nonisolated class StatusURLProtocolStub: URLProtocol, @unchecked Sendable {
	private struct Stub {
		let status: Int
		let headers: [String: String]
		let body: Data
		let finishes: Bool
	}

	private static let state = OSAllocatedUnfairLock(initialState: (stubs: [String: Stub](), requestedURLs: [String]()))
	private static let stopObserver = OSAllocatedUnfairLock<(@Sendable (String) -> Void)?>(initialState: nil)

	static var requestedURLs: [String] {
		state.withLock { $0.requestedURLs }
	}

	static func reset() {
		state.withLock { $0 = ([:], []) }
		stopObserver.withLock { $0 = nil }
	}

	static func stub(_ url: String, status: Int, headers: [String: String] = [:], body: String = "", finishes: Bool = true) {
		state.withLock { $0.stubs[url] = Stub(status: status, headers: headers, body: Data(body.utf8), finishes: finishes) }
	}

	static func observeStops(_ observer: @escaping @Sendable (String) -> Void) {
		stopObserver.withLock { $0 = observer }
	}

	override static func canInit(with request: URLRequest) -> Bool {
		true
	}

	override static func canonicalRequest(for request: URLRequest) -> URLRequest {
		request
	}

	override func startLoading() {
		guard let url = request.url else {
			return
		}
		let stub = Self.state.withLock { state in
			state.requestedURLs.append(url.absoluteString)
			return state.stubs[url.absoluteString]
		} ?? Stub(status: 404, headers: [:], body: Data(), finishes: true)
		guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers) else {
			return
		}
		if let location = stub.headers["Location"], let target = URL(string: location, relativeTo: url) {
			client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target.absoluteURL), redirectResponse: response)
		}
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: stub.body)
		if stub.finishes {
			client?.urlProtocolDidFinishLoading(self)
		}
	}

	override func stopLoading() {
		if let url = request.url?.absoluteString, let observer = Self.stopObserver.withLock({ $0 }) {
			observer(url)
		}
	}
}
