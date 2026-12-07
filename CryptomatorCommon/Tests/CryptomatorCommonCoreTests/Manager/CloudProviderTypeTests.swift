//
//  CloudProviderTypeTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import GRDB
import XCTest
@testable import CryptomatorCommonCore

class CloudProviderTypeTests: XCTestCase {
	func testS3TypesDecodeFromStoredJSON() {
		let storedNames: [S3Type: String] = [
			.custom: "custom",
			.akamai: "akamai",
			.amazonS3: "amazonS3",
			.backblazeB2: "backblazeB2",
			.cloudflareR2: "cloudflareR2",
			.digitalOceanSpaces: "digitalOceanSpaces",
			.exoscale: "exoscale",
			.googleCloudStorage: "googleCloudStorage",
			.hetzner: "hetzner",
			.ionos: "ionos",
			.minIO: "minIO",
			.ovhCloud: "ovhCloud",
			.scaleway: "scaleway",
			.storj: "storj",
			.vultr: "vultr",
			.wasabi: "wasabi"
		]
		XCTAssertEqual(Set(S3Type.allCases), Set(storedNames.keys))
		for (type, name) in storedNames {
			let storedValue = #"{"s3":{"type":{"\#(name)":{}}}}"#.databaseValue
			XCTAssertEqual(.s3(type: type), CloudProviderType.fromDatabaseValue(storedValue), name)
		}
	}
}
