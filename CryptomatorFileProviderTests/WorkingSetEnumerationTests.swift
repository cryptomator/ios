//
//  WorkingSetEnumerationTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 14.04.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Foundation
import XCTest
@testable import CryptomatorFileProvider

class WorkingSetEnumerationTests: FileProviderEnumeratorTestCase {
	var lastKnownSyncAnchor: NSFileProviderSyncAnchor!
	var notificator: FileProviderNotificator!
	var enumerator: FileProviderEnumerator!
	let defaultStartPage = NSFileProviderPage(NSFileProviderPage.initialPageSortedByDate as Data)

	override func setUpWithError() throws {
		try super.setUpWithError()
		lastKnownSyncAnchor = try createSyncAnchor(from: .distantPast)
		notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		enumerator = FileProviderEnumerator(enumeratedItemIdentifier: .workingSet, notificator: notificator, domain: domain, dbPath: dbPath, localURLProvider: localURLProviderMock, adapterProvider: adapterProvidingMock, taskRegistrator: taskRegistratorMock)

		setupEnumerateItemsObserver()
		setupEnumerateChangesObserver()
	}

	func testEnumerateChangesWithLockedVault() {
		let expectation = XCTestExpectation(description: "Invalidated working set eventually finishes without changing the set when calling enumerateChanges(for:from)")
		setupChangeObserverMockFinishEnumeratingChanges(with: expectation)
		simulateLockedVault()
		enumerator.enumerateChanges(for: changeObserverMock, from: lastKnownSyncAnchor)
		wait(for: [expectation], timeout: 120.0)
		XCTAssert(enumerationObserverMock.didEnumerateReceivedUpdatedItems?.isEmpty ?? false)
		assertWorkingSetInvalidated()
		XCTAssertEqual(1, enumerationObserverMock.didEnumerateCallsCount)
	}

	func testEnumerateItemWithLockedVault() {
		let expectation = XCTestExpectation(description: "Locked vault returns empty working set when calling enumerateItems(for:startingAt)")
		setupChangeObserverMockFinishEnumeratingChanges(with: expectation)
		simulateLockedVault()
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: defaultStartPage)
		wait(for: [expectation], timeout: 120.0)
		XCTAssert(enumerationObserverMock.didEnumerateReceivedUpdatedItems?.isEmpty ?? false)
		assertWorkingSetDidNotChange()
		XCTAssertFalse(changeObserverMock.finishEnumeratingWithErrorCalled)
		XCTAssertEqual(1, enumerationObserverMock.didEnumerateCallsCount)
	}

	func testEnumerateWorkingSet() throws {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .workingSet)
		let lastUnlockedDate = Date()
		adapterMock.lastUnlockedDate = lastUnlockedDate
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock

		notificatorMock.getItemIdentifiersToDeleteFromWorkingSetReturnValue = deleteItemIdentifiers
		notificatorMock.popUpdateWorkingSetItemsReturnValue = items
		setupChangeObserverMockFinishEnumeratingChanges(with: expectation)
		let syncAnchor = try createSyncAnchor(from: lastUnlockedDate)

		let updatedSyncAnchor = try createSyncAnchor(from: .distantFuture)
		notificatorMock.currentSyncAnchor = updatedSyncAnchor.rawValue
		enumerator.enumerateChanges(for: changeObserverMock, from: syncAnchor)
		wait(for: [expectation], timeout: 120.0)
		assertChangeObserverUpdated(deletedItems: deleteItemIdentifiers,
		                            updatedItems: items,
		                            currentSyncAnchor: updatedSyncAnchor)
	}

	func testEnumerateWorkingSetLastUnlockedDateDistantPast() throws {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .workingSet)
		let lastUnlockedDate = Date.distantPast
		adapterMock.lastUnlockedDate = lastUnlockedDate
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock

		notificatorMock.getItemIdentifiersToDeleteFromWorkingSetReturnValue = deleteItemIdentifiers
		notificatorMock.popUpdateWorkingSetItemsReturnValue = items
		setupChangeObserverMockFinishEnumeratingChanges(with: expectation)
		let syncAnchor = try createSyncAnchor(from: Date())

		let updatedSyncAnchor = try createSyncAnchor(from: .distantFuture)
		notificatorMock.currentSyncAnchor = updatedSyncAnchor.rawValue
		enumerator.enumerateChanges(for: changeObserverMock, from: syncAnchor)
		wait(for: [expectation], timeout: 120.0)
		assertChangeObserverUpdated(deletedItems: deleteItemIdentifiers,
		                            updatedItems: items,
		                            currentSyncAnchor: updatedSyncAnchor)
	}

	func testEnumerateWorkingSetUnlockedAfterLastUpdate() throws {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .workingSet)
		adapterMock.lastUnlockedDate = Date()
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		changeObserverMock.finishEnumeratingWithErrorClosure = { error in
			XCTAssertEqual(NSFileProviderError(.syncAnchorExpired), error as? NSFileProviderError)
			expectation.fulfill()
		}
		let syncAnchor = try createSyncAnchor(from: Date.distantPast)
		let updatedSyncAnchor = try createSyncAnchor(from: .distantFuture)
		notificatorMock.currentSyncAnchor = updatedSyncAnchor.rawValue
		enumerator.enumerateChanges(for: changeObserverMock, from: syncAnchor)
		wait(for: [expectation], timeout: 120.0)
		assertWorkingSetInvalidatedForEnumerateChanges()
	}

	func testWorkingSetChangesAreNotHandedOverWhenTheVaultWasLockedDuringTheRequest() throws {
		let enumerator = createFullyMockedEnumerator(for: .workingSet)
		adapterMock.lastUnlockedDate = .distantPast
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, _ in false }
		notificatorMock.getItemIdentifiersToDeleteFromWorkingSetReturnValue = deleteItemIdentifiers
		notificatorMock.popUpdateWorkingSetItemsReturnValue = items
		notificatorMock.currentSyncAnchor = lastKnownSyncAnchor.rawValue
		changeObserverMock.finishEnumeratingWithErrorClosure = nil

		try enumerator.enumerateChanges(for: changeObserverMock, from: createSyncAnchor(from: Date()))

		assertWorkingSetDidNotChange()
		assertWorkingSetInvalidatedForEnumerateChanges()
		XCTAssert(notificatorMock.invalidatedWorkingSetCalled)
		XCTAssertFalse(changeObserverMock.finishEnumeratingChangesUpToMoreComingCalled)
	}

	func testEveryLockRemovesTheItemsThatTheSystemListed() async throws {
		try prepareWorkingSet()

		// Up to version 3.3.0, an anchor said that the working set was invalidated, although the system had listed its items under it.
		simulateLockedVault()
		requestChanges(from: NSFileProviderSyncAnchor(Data("{\"invalidated\":true,\"date\":\(Date().timeIntervalSinceReferenceDate)}".utf8)))
		assertExpirations(1)
		let anchorOfTheLockedVault = try currentSyncAnchor()
		await listWorkingSet(expectedItemCount: 0)
		requestChanges(from: anchorOfTheLockedVault)
		assertExpirations(1)
		XCTAssertEqual([anchorOfTheLockedVault], changeObserverMock.finishEnumeratingChangesUpToMoreComingReceivedInvocations.map(\.anchor))

		simulateUnlockedVault()
		requestChanges(from: anchorOfTheLockedVault)
		assertExpirations(2)
		let anchorOfTheUnlockedVault = try currentSyncAnchor()
		await listWorkingSet(expectedItemCount: items.count)
		simulateLockedVault()
		requestChanges(from: anchorOfTheUnlockedVault)
		assertExpirations(3)
	}

	func testLockRemovesTheItemsThatWereListedUnderTheAnchorOfALockedVault() async throws {
		try prepareWorkingSet()
		simulateLockedVault()
		requestChanges(from: lastKnownSyncAnchor)
		await listWorkingSet(expectedItemCount: 0)
		let anchorOfTheLockedVault = try currentSyncAnchor()

		simulateUnlockedVault()
		await listWorkingSet(expectedItemCount: items.count)
		simulateLockedVault()
		requestChanges(from: anchorOfTheLockedVault)

		assertExpirations(2)
	}

	func testLockRemovesTheItemsThatFollowedAnEmptyListingAsChanges() async throws {
		try prepareWorkingSet()
		simulateLockedVault()
		await listWorkingSet(expectedItemCount: 0)

		simulateUnlockedVault()
		let anchor = try currentSyncAnchor()
		adapterMock.lastUnlockedDate = .distantPast
		notificator.updateWorkingSetItems(items)
		requestChanges(from: anchor)
		XCTAssertEqual([Set(items.map(\.itemIdentifier))], changeObserverMock.didUpdateReceivedInvocations.map { Set($0.map(\.itemIdentifier)) })
		assertExpirations(0)
		simulateLockedVault()
		requestChanges(from: anchor)

		assertExpirations(1)
	}

	private func prepareWorkingSet() throws {
		changeObserverMock.finishEnumeratingWithErrorClosure = nil
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: items, nextPageToken: nil)
	}

	private func simulateUnlockedVault() {
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorThrowableError = nil
		adapterMock.lastUnlockedDate = Date()
	}

	private func requestChanges(from anchor: NSFileProviderSyncAnchor) {
		enumerator.enumerateChanges(for: changeObserverMock, from: anchor)
	}

	private func listWorkingSet(expectedItemCount: Int, file: StaticString = #filePath, line: UInt = #line) async {
		let finished = XCTestExpectation(description: "Working set listed")
		enumerationObserverMock.finishEnumeratingUpToClosure = { _ in finished.fulfill() }
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: defaultStartPage)
		await fulfillment(of: [finished], timeout: 120.0)
		XCTAssertEqual(expectedItemCount, enumerationObserverMock.didEnumerateReceivedUpdatedItems?.count, file: file, line: line)
	}

	private func assertExpirations(_ count: Int, file: StaticString = #filePath, line: UInt = #line) {
		let codes = changeObserverMock.finishEnumeratingWithErrorReceivedInvocations.map { ($0 as? NSFileProviderError)?.code }
		XCTAssertEqual(Array(repeating: .syncAnchorExpired, count: count), codes, file: file, line: line)
	}

	private func currentSyncAnchor() throws -> NSFileProviderSyncAnchor {
		var receivedAnchor: NSFileProviderSyncAnchor?
		enumerator.currentSyncAnchor { receivedAnchor = $0 }
		return try XCTUnwrap(receivedAnchor)
	}

	private func setupChangeObserverMockFinishEnumeratingChanges(with expectation: XCTestExpectation) {
		changeObserverMock.finishEnumeratingChangesUpToMoreComingClosure = { _, moreComing in
			if !moreComing {
				expectation.fulfill()
			}
		}
	}

	private func simulateLockedVault() {
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorThrowableError = UnlockMonitorError.defaultLock
	}

	private func assertWorkingSetDidNotChange() {
		XCTAssertFalse(changeObserverMock.didUpdateCalled)
		XCTAssertFalse(changeObserverMock.didDeleteItemsWithIdentifiersCalled)
	}

	private func assertWorkingSetInvalidated() {
		let receivedErrors = changeObserverMock.finishEnumeratingWithErrorReceivedInvocations as? [NSFileProviderError]
		XCTAssert(enumerationObserverMock.didEnumerateReceivedUpdatedItems?.isEmpty ?? false)
		XCTAssertFalse(enumerationObserverMock.finishEnumeratingWithErrorCalled)
		XCTAssertEqual([NSFileProviderError(.syncAnchorExpired)], receivedErrors)
		XCTAssertFalse(changeObserverMock.didUpdateCalled)
		XCTAssertFalse(changeObserverMock.didDeleteItemsWithIdentifiersCalled)
	}

	private func assertWorkingSetInvalidatedForEnumerateChanges() {
		let receivedErrors = changeObserverMock.finishEnumeratingWithErrorReceivedInvocations as? [NSFileProviderError]
		XCTAssertEqual([NSFileProviderError(.syncAnchorExpired)], receivedErrors)
	}

	/// Mimics the behavior of the Files app by calling `enumerateChanges(for:from:)` with the currently known sync anchor after a successful enumeration.
	private func setupEnumerateItemsObserver() {
		enumerationObserverMock.finishEnumeratingUpToClosure = { page in
			if let page = page {
				self.enumerator.enumerateItems(for: self.enumerationObserverMock, startingAt: page)
			} else {
				self.enumerator.enumerateChanges(for: self.changeObserverMock, from: self.lastKnownSyncAnchor)
			}
		}
	}

	/// Mimics the behavior of the Files app by triggering a new enumeration after a `.syncAnchorExpired` error. This means that first the current sync anchor is queried and then `enumerateItems(for:startingAt:)` is called on the enumerator.
	private func setupEnumerateChangesObserver() {
		changeObserverMock.finishEnumeratingWithErrorClosure = { error in
			XCTAssertEqual(NSFileProviderError(.syncAnchorExpired), error as? NSFileProviderError)
			let updatedSyncAnchorExpectation = XCTestExpectation()
			self.enumerator.currentSyncAnchor(completionHandler: { newSyncAnchor in
				if let newSyncAnchor = newSyncAnchor {
					self.lastKnownSyncAnchor = newSyncAnchor
				}
				updatedSyncAnchorExpectation.fulfill()
			})
			self.wait(for: [updatedSyncAnchorExpectation], timeout: 120.0)
			self.enumerator.enumerateItems(for: self.enumerationObserverMock, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByDate as Data))
		}
	}
}
