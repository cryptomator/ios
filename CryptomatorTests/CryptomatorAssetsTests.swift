//
//  CryptomatorAssetsTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import CryptomatorCommonCore

class CryptomatorAssetsTests: XCTestCase {
	func testEveryCloudProviderTypeHasItsImages() {
		let cloudProviderTypes: [CloudProviderType] = [.box, .dropbox, .googleDrive, .localFileSystem(type: .custom), .localFileSystem(type: .iCloudDrive), .microsoftGraph(type: .oneDrive), .microsoftGraph(type: .sharePoint), .pCloud, .sftp, .smb] + S3Type.allCases.map { .s3(type: $0) } + WebDAVType.allCases.map { .webDAV(type: $0) }
		for cloudProviderType in cloudProviderTypes {
			for assetName in [cloudProviderType.storageAssetName, cloudProviderType.vaultAssetName, cloudProviderType.selectedVaultAssetName] {
				XCTAssertNotNil(UIImage(cryptomatorAsset: assetName), assetName)
			}
		}
	}

	func testIllustrationsResolve() {
		for assetName in ["bot", "bot-vault", "cryptomator-hub", "cryptomator-hub-logo"] {
			XCTAssertNotNil(UIImage(cryptomatorAsset: assetName), assetName)
		}
	}

	func testColorsResolve() {
		XCTAssertNotNil(UIColor.cryptomatorPrimary)
		XCTAssertNotNil(UIColor.cryptomatorBackground)
		XCTAssertNotNil(UIColor.cryptomatorYellow)
	}
}
