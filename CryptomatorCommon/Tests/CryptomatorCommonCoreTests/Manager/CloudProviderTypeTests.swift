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
	func testServerTypesDecodeFromStoredJSON() {
		for (type, storedValue) in [(CloudProviderType.sftp, #"{"sftp":{}}"#), (.smb, #"{"smb":{}}"#)] {
			XCTAssertEqual(type, CloudProviderType.fromDatabaseValue(storedValue.databaseValue))
			XCTAssertEqual(storedValue.databaseValue, type.databaseValue)
		}
	}

	func testOnlyTheServerTypesNeedARunningProcessForTheirUploads() {
		XCTAssert(CloudProviderType.sftp.uploadsNeedRunningProcess)
		XCTAssert(CloudProviderType.smb.uploadsNeedRunningProcess)
		for type in [CloudProviderType.box, .dropbox, .googleDrive, .localFileSystem(type: .custom), .microsoftGraph(type: .oneDrive), .pCloud, .s3(type: .custom), .webDAV(type: .custom)] {
			XCTAssertFalse(type.uploadsNeedRunningProcess, "\(type)")
		}
	}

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
