//
//  VaultLockingServiceSourceTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import os
import XCTest
@testable import CryptomatorFileProvider

class VaultLockingServiceSourceTests: CloudTaskExecutorTestCase {
	let domain = NSFileProviderDomain(identifier: .test, displayName: "Test", pathRelativeToDocumentStorage: "")
	var provider: VaultProviderMock!

	override func setUp() async throws {
		try await super.setUp()
		provider = VaultProviderMock()
	}

	func testVaultWithoutBindingHasNoEntries() async {
		let status = await createServiceSource(lock: nil).cleanUpMoveLeftovers(domainIdentifier: .test)
		XCTAssertEqual(.noEntries, status)
	}

	func testLockWithoutActiveProviderCountsAsLocked() async {
		let status = await createServiceSource(lock: createMoveLeftoverLock()).cleanUpMoveLeftovers(domainIdentifier: .test)
		XCTAssertEqual(.vaultLocked, status)
	}

	func testLockedVaultSendsNoRequest() async {
		moveLeftoverLockManagerMock.seedEntry()
		let status = await createServiceSource(lock: createMoveLeftoverLockGeneration(provider: provider).lock, isUnlocked: false).cleanUpMoveLeftovers(domainIdentifier: .test)
		XCTAssertEqual(.vaultLocked, status)
		XCTAssert(provider.calls.isEmpty)
	}

	func testOtherDomainCountsAsLocked() async {
		let status = await createServiceSource(lock: createMoveLeftoverLockGeneration(provider: provider).lock).cleanUpMoveLeftovers(domainIdentifier: NSFileProviderDomainIdentifier("Other"))
		XCTAssertEqual(.vaultLocked, status)
	}

	func testOutcomesMapToStatuses() async {
		let lock = createMoveLeftoverLockGeneration(provider: provider).lock
		let serviceSource = createServiceSource(lock: lock)
		moveLeftoverLockManagerMock.seedEntry()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let entriesRemain = await serviceSource.cleanUpMoveLeftovers(domainIdentifier: .test)
		XCTAssertEqual(.entriesRemain, entriesRemain)

		provider.responses.cleanupMoveSource = { _ in
			throw CloudProviderError.noInternetConnection
		}
		let checkFailed = await serviceSource.cleanUpMoveLeftovers(domainIdentifier: .test)
		XCTAssertEqual(.checkFailed, checkFailed)

		provider.responses.cleanupMoveSource = { _ in .resolved }
		let noEntries = await serviceSource.cleanUpMoveLeftovers(domainIdentifier: .test)
		XCTAssertEqual(.noEntries, noEntries)
	}

	func testReplyIsInvokedOnce() async {
		let replied = XCTestExpectation(description: "Replied")
		let statuses = OSAllocatedUnfairLock(initialState: [Int]())
		createServiceSource(lock: nil).cleanUpMoveLeftovers(domainIdentifier: .test) { status in
			statuses.withLock { $0.append(status) }
			replied.fulfill()
		}
		await fulfillment(of: [replied], timeout: 120.0)
		try? await Task.sleep(for: .milliseconds(100))
		XCTAssertEqual([MoveLeftoverCheckStatus.noEntries.rawValue], statuses.withLock { $0 })
	}

	private func createServiceSource(lock: VaultMoveLeftoverLock?, isUnlocked: Bool = true) -> VaultLockingServiceSource {
		return VaultLockingServiceSource(domain: domain, vaultIsUnlocked: { _ in isUnlocked }, moveLeftoverLockLookup: { _ in lock })
	}
}
