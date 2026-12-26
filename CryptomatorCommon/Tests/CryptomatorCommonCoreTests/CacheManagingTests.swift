//
//  CacheManagingTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import FileProvider
import XCTest
@testable import CryptomatorCommonCore

class CacheManagingTests: XCTestCase {
	func testEvictFilesFromCacheGoesOnAfterRefusedFileAndThrowsFirstError() async {
		let itemIdentifiers = ["1", "2", "3", "4"].map { NSFileProviderItemIdentifier($0) }
		let errors = [itemIdentifiers[1]: CocoaError(.fileWriteNoPermission), itemIdentifiers[2]: CocoaError(.fileReadUnknown)]
		let cacheManaging = CacheManagingMock()
		cacheManaging.evictFileFromCacheWithReplyClosure = { itemIdentifier, reply in
			reply(errors[itemIdentifier] as NSError?)
		}

		await XCTAssertThrowsAsyncError(try await cacheManaging.evictFilesFromCache(with: itemIdentifiers)) { error in
			XCTAssertEqual(.fileWriteNoPermission, (error as? CocoaError)?.code)
		}
		XCTAssertEqual(itemIdentifiers, cacheManaging.evictFileFromCacheWithReplyReceivedInvocations.map(\.identifier))
	}
}
