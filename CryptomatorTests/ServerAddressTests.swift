//
//  ServerAddressTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest
@testable import Cryptomator

class ServerAddressTests: XCTestCase {
	func testEndpointTakesOnlyHostAndPort() {
		let expectedEndpoints = [
			("nas.local", "nas.local", nil as UInt16?),
			(" nas.local ", "nas.local", nil),
			("nas.local:1445", "nas.local", 1445),
			("192.168.0.25", "192.168.0.25", nil),
			("[fd00::25]", "fd00::25", nil),
			("[fd00::25]:1445", "fd00::25", 1445),
			("smb://nas.local", "nas.local", nil),
			("SMB://nas.local:1445/Share/Folder?x=1#y", "nas.local", 1445),
			("smb://WORKGROUP;user:secret@nas.local/Share", "nas.local", nil),
			("user@nas.local", "nas.local", nil)
		]
		for (address, host, port) in expectedEndpoints {
			let endpoint = ServerEndpoint(serverAddress: address, scheme: "smb")
			XCTAssertEqual(host, endpoint?.host, address)
			XCTAssertEqual(port, endpoint?.port, address)
		}
	}

	func testEndpointRefusesOtherSchemesAndInvalidAddresses() {
		for address in ["sftp://nas.local", "https://nas.local", "", " ", "smb://", "smb://:445", ":445", "nas.local:0", "nas.local:65536", "fd00::25"] {
			XCTAssertNil(ServerEndpoint(serverAddress: address, scheme: "smb"), address)
		}
		XCTAssertEqual("example.com", ServerEndpoint(serverAddress: "sftp://example.com", scheme: "sftp")?.host)
	}

	func testWebAddressAssumesHTTPSAndRefusesAUser() {
		XCTAssertEqual("https://example.com", URLComponents(serverAddress: "example.com")?.string)
		XCTAssertEqual("http://example.com", URLComponents(serverAddress: "HTTP://example.com/")?.string)
		XCTAssertNil(URLComponents(serverAddress: "https://user@example.com"))
		XCTAssertNil(URLComponents(serverAddress: "smb://example.com"))
	}
}
