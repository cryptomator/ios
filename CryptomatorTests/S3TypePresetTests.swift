//
//  S3TypePresetTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest
@testable import Cryptomator

@MainActor
class S3TypePresetTests: XCTestCase {
	private struct AndroidPreset {
		let displayName: String
		let assetName: String
		let endpointTemplate: String
		let choices: [String]
		let fixedRegion: String?
		let hint: String?
	}

	/// Transcribed from Android's `S3Provider.kt`, `strings.xml` and drawable names (cryptomator/android #688). `assetName` swaps the drawables' underscores for hyphens, and `hint` is this app's localization key for each preset Android shows a hint for.
	private let androidPresets: [S3Type: AndroidPreset] = [
		.akamai: AndroidPreset(displayName: "Akamai Object Storage", assetName: "s3-akamai", endpointTemplate: "https://{choice}.linodeobjects.com", choices: ["us-east-1", "us-southeast-1", "us-mia-1", "us-iad-1", "us-iad-10", "us-iad-18", "us-ord-1", "us-ord-10", "us-lax-1", "us-lax-4", "us-sea-1", "us-sea-9", "br-gru-1", "eu-central-1", "de-fra-1", "fr-par-1", "fr-par-13", "gb-lon-1", "nl-ams-1", "es-mad-1", "it-mil-1", "se-sto-1", "ap-south-1", "sg-sin-1", "in-maa-1", "in-maa-5", "in-bom-1", "id-cgk-1", "jp-osa-1", "jp-osa-3", "jp-tyo-1", "au-mel-1"], fixedRegion: "us-east-1", hint: "s3Authentication.hint.akamai"),
		.amazonS3: AndroidPreset(displayName: "Amazon S3", assetName: "s3-amazon-s3", endpointTemplate: "https://s3.{choice}.amazonaws.com", choices: ["us-east-1", "us-east-2", "us-west-1", "us-west-2", "ca-central-1", "ca-west-1", "mx-central-1", "sa-east-1", "eu-central-1", "eu-central-2", "eu-west-1", "eu-west-2", "eu-west-3", "eu-north-1", "eu-south-1", "eu-south-2", "il-central-1", "me-central-1", "me-south-1", "af-south-1", "ap-south-1", "ap-south-2", "ap-east-1", "ap-east-2", "ap-northeast-1", "ap-northeast-2", "ap-northeast-3", "ap-southeast-1", "ap-southeast-2", "ap-southeast-3", "ap-southeast-4", "ap-southeast-5", "ap-southeast-6", "ap-southeast-7", "cn-north-1", "cn-northwest-1"], fixedRegion: nil, hint: nil),
		.backblazeB2: AndroidPreset(displayName: "Backblaze B2", assetName: "s3-backblaze-b2", endpointTemplate: "https://s3.{choice}.backblazeb2.com", choices: ["us-west-000", "us-west-001", "us-west-002", "us-west-004", "us-east-005", "eu-central-003", "ca-east-006"], fixedRegion: nil, hint: "s3Authentication.hint.backblazeB2"),
		.cloudflareR2: AndroidPreset(displayName: "Cloudflare R2", assetName: "s3-cloudflare-r2", endpointTemplate: "https://{account-id}.r2.cloudflarestorage.com", choices: [], fixedRegion: "auto", hint: "s3Authentication.hint.cloudflareR2"),
		.digitalOceanSpaces: AndroidPreset(displayName: "DigitalOcean Spaces", assetName: "s3-digitalocean-spaces", endpointTemplate: "https://{choice}.digitaloceanspaces.com", choices: ["nyc3", "sfo2", "sfo3", "atl1", "tor1", "ams3", "fra1", "lon1", "blr1", "sgp1", "syd1"], fixedRegion: nil, hint: nil),
		.exoscale: AndroidPreset(displayName: "Exoscale Object Storage", assetName: "s3-exoscale", endpointTemplate: "https://sos-{choice}.exo.io", choices: ["at-vie-1", "at-vie-2", "bg-sof-1", "ch-dk-2", "ch-gva-2", "de-fra-1", "de-muc-1", "hr-zag-1"], fixedRegion: nil, hint: nil),
		.googleCloudStorage: AndroidPreset(displayName: "Google Cloud Storage", assetName: "s3-google-cloud-storage", endpointTemplate: "https://storage.googleapis.com", choices: [], fixedRegion: "auto", hint: "s3Authentication.hint.googleCloudStorage"),
		.hetzner: AndroidPreset(displayName: "Hetzner Object Storage", assetName: "s3-hetzner", endpointTemplate: "https://{choice}.your-objectstorage.com", choices: ["fsn1", "nbg1", "hel1"], fixedRegion: nil, hint: nil),
		.ionos: AndroidPreset(displayName: "IONOS Object Storage", assetName: "s3-ionos", endpointTemplate: "https://s3.{choice}.ionoscloud.com", choices: ["eu-central-1", "eu-central-2", "eu-central-3", "eu-central-4", "eu-south-2", "us-central-1"], fixedRegion: nil, hint: nil),
		.minIO: AndroidPreset(displayName: "MinIO", assetName: "s3-minio", endpointTemplate: "{server}", choices: ["us-east-1"], fixedRegion: nil, hint: nil),
		.ovhCloud: AndroidPreset(displayName: "OVHcloud Object Storage", assetName: "s3-ovhcloud", endpointTemplate: "https://s3.{choice}.io.cloud.ovh.net", choices: ["gra", "rbx", "sbg", "eu-west-par", "eu-south-mil", "de", "uk", "waw", "bhs", "ca-east-tor", "sgp", "ap-southeast-syd", "ap-south-mum"], fixedRegion: nil, hint: nil),
		.scaleway: AndroidPreset(displayName: "Scaleway Object Storage", assetName: "s3-scaleway", endpointTemplate: "https://s3.{choice}.scw.cloud", choices: ["fr-par", "nl-ams", "pl-waw", "it-mil"], fixedRegion: nil, hint: nil),
		.storj: AndroidPreset(displayName: "Storj", assetName: "s3-storj", endpointTemplate: "https://gateway.storjshare.io", choices: [], fixedRegion: "us-east-1", hint: "s3Authentication.hint.storj"),
		.vultr: AndroidPreset(displayName: "Vultr Object Storage", assetName: "s3-vultr", endpointTemplate: "https://{choice}.vultrobjects.com", choices: ["ewr1", "ewr2", "atl1", "atl2", "chi3", "lax1", "sea1", "sjc1", "ams1", "ams2", "lhr1", "mxp1", "blr1", "blr2", "del1", "nrt1", "sgp1", "sgp2", "syd1"], fixedRegion: "us-east-1", hint: "s3Authentication.hint.vultr"),
		.wasabi: AndroidPreset(displayName: "Wasabi", assetName: "s3-wasabi", endpointTemplate: "https://s3.{choice}.wasabisys.com", choices: ["us-east-1", "us-east-2", "us-central-1", "us-west-1", "us-west-2", "ca-central-1", "eu-central-1", "eu-central-2", "eu-west-1", "eu-west-2", "eu-west-3", "eu-south-1", "ap-northeast-1", "ap-northeast-2", "ap-southeast-1", "ap-southeast-2"], fixedRegion: nil, hint: nil)
	]

	func testPresetsMatchAndroid() {
		XCTAssertEqual(15, S3Type.presets.count)
		XCTAssertEqual(Set(androidPresets.keys), Set(S3Type.presets))
		for (type, androidPreset) in androidPresets {
			XCTAssertEqual(androidPreset.displayName, type.displayName, "\(type)")
			XCTAssertEqual(androidPreset.assetName, CloudProviderType.s3(type: type).storageAssetName, "\(type)")
			XCTAssertEqual(androidPreset.endpointTemplate, type.endpointTemplate, "\(type)")
			XCTAssertEqual(androidPreset.choices, type.choices, "\(type)")
			XCTAssertEqual(androidPreset.fixedRegion, type.fixedRegion, "\(type)")
			XCTAssertEqual(androidPreset.hint, type.hintKey, "\(type)")
			if let hintKey = type.hintKey {
				XCTAssertNotEqual(hintKey, LocalizedString.getValue(hintKey), "\(type)")
			}
			XCTAssertEqual(androidPreset.endpointTemplate.contains("{server}"), type.requiresServer, "\(type)")
			XCTAssertEqual(androidPreset.endpointTemplate.contains("{account-id}"), type.requiresAccountID, "\(type)")
			XCTAssertEqual(!androidPreset.choices.isEmpty && androidPreset.fixedRegion != nil, type.choiceIsEndpointName, "\(type)")
		}
		XCTAssertEqual("S3", S3Type.custom.displayName)
		XCTAssertEqual("s3", CloudProviderType.s3(type: .custom).storageAssetName)
	}

	func testOnlyMinIOForcesPathStyle() {
		XCTAssertEqual([.minIO], S3Type.allCases.filter(\.forcesPathStyle))
	}

	func testPresetsAreSortedByDisplayName() {
		XCTAssertEqual(["Akamai Object Storage", "Amazon S3", "Backblaze B2", "Cloudflare R2", "DigitalOcean Spaces", "Exoscale Object Storage", "Google Cloud Storage", "Hetzner Object Storage", "IONOS Object Storage", "MinIO", "OVHcloud Object Storage", "Scaleway Object Storage", "Storj", "Vultr Object Storage", "Wasabi"], S3Type.presets.map(\.displayName))
	}

	// MARK: - Composition

	func testComposeEveryPresetWithItsFirstChoice() throws {
		let expected: [S3Type: (endpoint: String, region: String)] = [
			.akamai: ("https://us-east-1.linodeobjects.com", "us-east-1"),
			.amazonS3: ("https://s3.us-east-1.amazonaws.com", "us-east-1"),
			.backblazeB2: ("https://s3.us-west-000.backblazeb2.com", "us-west-000"),
			.cloudflareR2: ("https://0123abcd.r2.cloudflarestorage.com", "auto"),
			.digitalOceanSpaces: ("https://nyc3.digitaloceanspaces.com", "nyc3"),
			.exoscale: ("https://sos-at-vie-1.exo.io", "at-vie-1"),
			.googleCloudStorage: ("https://storage.googleapis.com", "auto"),
			.hetzner: ("https://fsn1.your-objectstorage.com", "fsn1"),
			.ionos: ("https://s3.eu-central-1.ionoscloud.com", "de"),
			.minIO: ("https://minio.example.org", "us-east-1"),
			.ovhCloud: ("https://s3.gra.io.cloud.ovh.net", "gra"),
			.scaleway: ("https://s3.fr-par.scw.cloud", "fr-par"),
			.storj: ("https://gateway.storjshare.io", "us-east-1"),
			.vultr: ("https://ewr1.vultrobjects.com", "us-east-1"),
			.wasabi: ("https://s3.us-east-1.wasabisys.com", "us-east-1")
		]
		XCTAssertEqual(Set(S3Type.presets), Set(expected.keys))
		for (type, expectation) in expected {
			let composed = try type.compose(server: "minio.example.org", accountID: "0123abcd", choice: type.choices.first ?? "")
			XCTAssertEqual(expectation.endpoint, composed.endpoint.absoluteString, "\(type)")
			XCTAssertEqual(expectation.region, composed.region, "\(type)")
		}
	}

	func testComposeAmazonPartitionDomains() throws {
		XCTAssertEqual("https://s3.cn-north-1.amazonaws.com.cn", try compose(.amazonS3, choice: "cn-north-1").endpoint)
		XCTAssertEqual("https://s3.eusc-de-east-1.amazonaws.eu", try compose(.amazonS3, choice: "eusc-de-east-1").endpoint)
		XCTAssertEqual("eusc-de-east-1", try compose(.amazonS3, choice: "eusc-de-east-1").region)
	}

	func testComposeNormalizesHostValuesForEndpointAndRegion() throws {
		assertComposed(("https://fsn1.your-objectstorage.com", "fsn1"), try compose(.hetzner, choice: " FSN1 "))
		assertComposed(("https://s3.eu-central-1.ionoscloud.com", "de"), try compose(.ionos, choice: "EU-CENTRAL-1"))
		assertComposed(("https://0123abcd.r2.cloudflarestorage.com", "auto"), try compose(.cloudflareR2, accountID: " 0123ABCD "))
	}

	func testComposeRejectsInvalidHostValues() {
		for choice in ["a.b", "-a", "a-", "a_b", String(repeating: "a", count: 64)] {
			XCTAssertThrowsError(try compose(.hetzner, choice: choice), choice) { error in
				XCTAssertEqual(.invalidRegion, error as? S3AuthenticationError, choice)
			}
		}
		XCTAssertThrowsError(try compose(.akamai, choice: "us.east")) { error in
			XCTAssertEqual(.invalidEndpointName, error as? S3AuthenticationError)
		}
		for accountID in ["a.b", String(repeating: "a", count: 64)] {
			XCTAssertThrowsError(try compose(.cloudflareR2, accountID: accountID), accountID) { error in
				XCTAssertEqual(.invalidAccountID, error as? S3AuthenticationError, accountID)
			}
		}
	}

	func testComposeRejectsEmptyInput() {
		XCTAssertThrowsError(try compose(.hetzner, choice: "  ")) { error in
			XCTAssertEqual(.emptyField, error as? S3AuthenticationError)
		}
		XCTAssertThrowsError(try compose(.cloudflareR2, accountID: "")) { error in
			XCTAssertEqual(.emptyField, error as? S3AuthenticationError)
		}
		XCTAssertThrowsError(try compose(.minIO, server: "minio.example.org", choice: " ")) { error in
			XCTAssertEqual(.emptyField, error as? S3AuthenticationError)
		}
	}

	func testComposeLimitsComposedHostLabelLength() throws {
		let longestChoice = String(repeating: "a", count: 59)
		XCTAssertEqual("https://sos-\(longestChoice).exo.io", try compose(.exoscale, choice: longestChoice).endpoint)
		XCTAssertThrowsError(try compose(.exoscale, choice: longestChoice + "a")) { error in
			XCTAssertEqual(.invalidRegion, error as? S3AuthenticationError)
		}
	}

	func testComposeMinIOServer() throws {
		XCTAssertEqual("https://minio.example.org:9000", try compose(.minIO, server: " minio.example.org:9000 ", choice: "us-east-1").endpoint)
		XCTAssertEqual("https://example.org/minio/s3", try compose(.minIO, server: "https://example.org/minio/s3//", choice: "us-east-1").endpoint)
		XCTAssertEqual("http://10.0.0.1:9000", try compose(.minIO, server: "HTTP://10.0.0.1:9000/", choice: "us-east-1").endpoint)
		XCTAssertEqual("http://[fe80::1%25en0]:9000", try compose(.minIO, server: "http://[fe80::1%25en0]:9000", choice: "us-east-1").endpoint)
		let percentEscapedHost = try XCTUnwrap(URL(string: compose(.minIO, server: "vb%6bi\u{e9}", choice: "us-east-1").endpoint))
		XCTAssertEqual("xn--vbki-gva", percentEscapedHost.host)
	}

	func testComposeRejectsInvalidMinIOServer() {
		for server in ["https://user:password@example.org", "https://%FF@example.org", "https://example.org?x=1", "https://example.org/#files", "ftp://example.org", "https://", ""] {
			XCTAssertThrowsError(try compose(.minIO, server: server, choice: "us-east-1"), server) { error in
				XCTAssertEqual(.invalidServerAddress, error as? S3AuthenticationError, server)
			}
		}
	}

	func testComposeMinIORegionAsTyped() throws {
		XCTAssertEqual("MyRegion", try compose(.minIO, server: "minio.example.org", choice: " MyRegion ").region)
		XCTAssertEqual("my_region", try compose(.minIO, server: "minio.example.org", choice: "my_region").region)
	}

	private func compose(_ type: S3Type, server: String = "", accountID: String = "", choice: String = "") throws -> (endpoint: String, region: String) {
		let composed = try type.compose(server: server, accountID: accountID, choice: choice)
		return (composed.endpoint.absoluteString, composed.region)
	}
}

private func assertComposed(_ expected: (String, String), _ actual: @autoclosure () throws -> (endpoint: String, region: String), file: StaticString = #filePath, line: UInt = #line) {
	do {
		let actual = try actual()
		XCTAssertEqual(expected.0, actual.endpoint, file: file, line: line)
		XCTAssertEqual(expected.1, actual.region, file: file, line: line)
	} catch {
		XCTFail("Unexpected error: \(error)", file: file, line: line)
	}
}
