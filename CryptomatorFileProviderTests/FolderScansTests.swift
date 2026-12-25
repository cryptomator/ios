//
//  FolderScansTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import FileProvider
import XCTest
@testable import CryptomatorFileProvider

class FolderScansTests: XCTestCase {
	private let folderScans = FolderScans()

	func testScanTakesOwnershipFromTheOwnerItKnows() {
		XCTAssertNil(folderScans.owner(ofFolderWithID: 2, in: .test))

		XCTAssert(folderScans.takeOwnership(ofFolderWithID: 2, in: .test, for: "A", from: nil))
		XCTAssertEqual("A", folderScans.owner(ofFolderWithID: 2, in: .test))
		XCTAssert(folderScans.takeOwnership(ofFolderWithID: 2, in: .test, for: "B", from: "A"))
		XCTAssertEqual("B", folderScans.owner(ofFolderWithID: 2, in: .test))
	}

	func testScanLeavesTheOwnershipToAnotherOneThatTookItMeanwhile() {
		XCTAssert(folderScans.takeOwnership(ofFolderWithID: 2, in: .test, for: "A", from: nil))

		XCTAssertFalse(folderScans.takeOwnership(ofFolderWithID: 2, in: .test, for: "B", from: nil))
		XCTAssertEqual("A", folderScans.owner(ofFolderWithID: 2, in: .test))
	}

	func testFoldersAndVaultsAreIndependent() {
		XCTAssert(folderScans.takeOwnership(ofFolderWithID: 2, in: .test, for: "A", from: nil))

		XCTAssertNil(folderScans.owner(ofFolderWithID: 3, in: .test))
		XCTAssertNil(folderScans.owner(ofFolderWithID: 2, in: NSFileProviderDomainIdentifier("Other")))
	}
}
