//
//  FileProviderNotificatorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 25.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import os
import XCTest
@testable import CryptomatorFileProvider

class FileProviderNotificatorTests: XCTestCase {
	var notificator: FileProviderNotificator!
	var enumerationSignalingMock: EnumerationSignalingMock!
	let deleteItemIdentifiers = [1, 2, 3].map { NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: $0) }
	let updatedMetadataIDs: [Int64] = [2, 3, 4]
	lazy var updatedItemIdentifiers = updatedMetadataIDs.map { NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: $0) }
	lazy var updatedItems: [FileProviderItem] = updatedMetadataIDs.map {
		FileProviderItem(metadata: ItemMetadata(id: $0, name: "\($0)", type: .file, size: nil, parentID: 0, lastModifiedDate: nil, statusCode: .isDownloading, isPlaceholderItem: false), domainIdentifier: .test)
	}

	override func setUpWithError() throws {
		enumerationSignalingMock = EnumerationSignalingMock()
		notificator = FileProviderNotificator(manager: enumerationSignalingMock)
	}

	// MARK: Working Set

	func testGetItemIdentifiersToDeleteFromWorkingSet() {
		notificator.removeItemsFromWorkingSet(with: deleteItemIdentifiers)
		XCTAssertEqual(deleteItemIdentifiers, getSortedItemIdentifiersToDeleteFromWorkingSet())
		// Check getter does not clear the identifiers
		XCTAssertEqual(deleteItemIdentifiers, getSortedItemIdentifiersToDeleteFromWorkingSet())
		XCTAssertFalse(enumerationSignalingMock.signalEnumeratorForCompletionHandlerCalled)
	}

	func testPopUpdateWorkingSetItems() {
		notificator.updateWorkingSetItems(updatedItems)
		assertUpdateWorkingSetHasUpdatedItems()
		// Check actually removed items
		XCTAssert(notificator.popUpdateWorkingSetItems().isEmpty)
		XCTAssertFalse(enumerationSignalingMock.signalEnumeratorForCompletionHandlerCalled)
	}

	func testUpdateWorkingSetItemRemovesFromDeleteSet() {
		notificator.removeItemsFromWorkingSet(with: deleteItemIdentifiers)
		notificator.updateWorkingSetItems(updatedItems)

		XCTAssertEqual([NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 1)], getSortedItemIdentifiersToDeleteFromWorkingSet())
		assertUpdateWorkingSetHasUpdatedItems()
		XCTAssertFalse(enumerationSignalingMock.signalEnumeratorForCompletionHandlerCalled)
	}

	func testForgettingItemsDropsTheirQueuedWorkingSetUpdates() {
		notificator.updateWorkingSetItems(updatedItems)

		notificator.forgetItems(withIdentifiers: [updatedItemIdentifiers[0]])

		XCTAssertEqual(Set(updatedItemIdentifiers.dropFirst()), Set(notificator.popUpdateWorkingSetItems().map(\.itemIdentifier)))
	}

	func testRemovingItemsDropsTheirQueuedWorkingSetUpdatesUntilUpdatedAgain() {
		notificator.updateWorkingSetItems(updatedItems)

		notificator.removeItemsFromWorkingSet(with: [updatedItemIdentifiers[0]])

		XCTAssertEqual([updatedItemIdentifiers[0]], notificator.getItemIdentifiersToDeleteFromWorkingSet())
		XCTAssertEqual(Set(updatedItemIdentifiers.dropFirst()), Set(notificator.popUpdateWorkingSetItems().map(\.itemIdentifier)))

		notificator.updateWorkingSetItems([updatedItems[0]])
		XCTAssert(notificator.getItemIdentifiersToDeleteFromWorkingSet().isEmpty)
		XCTAssertEqual([updatedItemIdentifiers[0]], notificator.popUpdateWorkingSetItems().map(\.itemIdentifier))
	}

	func testInvalidatedWorkingSet() {
		let initialSyncAnchor = notificator.currentAnchor
		notificator.updateWorkingSetItems(updatedItems)
		notificator.removeItemsFromWorkingSet(with: deleteItemIdentifiers)
		notificator.invalidatedWorkingSet()
		XCTAssert(notificator.getItemIdentifiersToDeleteFromWorkingSet().isEmpty)
		XCTAssert(notificator.popUpdateWorkingSetItems().isEmpty)
		XCTAssertFalse(enumerationSignalingMock.signalEnumeratorForCompletionHandlerCalled)
		let updatedSyncAnchor = notificator.currentAnchor
		XCTAssert(initialSyncAnchor.date < updatedSyncAnchor.date)
	}

	func testRefreshWorkingSet() throws {
		let expectation = XCTestExpectation()
		let currentSyncAnchor = try getCurrentSyncAnchorDate()
		enumerationSignalingMock.signalEnumeratorForCompletionHandlerClosure = { _, _ in
			expectation.fulfill()
		}
		notificator.refreshWorkingSet()
		wait(for: [expectation], timeout: 120.0)
		XCTAssertEqual(1, enumerationSignalingMock.signalEnumeratorForCompletionHandlerCallsCount)
		XCTAssertEqual(.workingSet, enumerationSignalingMock.signalEnumeratorForCompletionHandlerReceivedArguments?.containerItemIdentifier)
		try assertSyncAnchorHasBeenUpdated(oldSyncAnchor: currentSyncAnchor)
	}

	// MARK: Normal Container

	func testSignalUpdate() throws {
		let expectation = XCTestExpectation()
		let currentSyncAnchor = try getCurrentSyncAnchorDate()
		let containerSyncAnchor = notificator.currentContainerSyncAnchor
		enumerationSignalingMock.signalEnumeratorForCompletionHandlerClosure = { _, _ in
			expectation.fulfill()
		}
		let updatedItem = updatedItems[0]
		notificator.signalUpdate(for: updatedItem)
		wait(for: [expectation], timeout: 120.0)
		XCTAssertEqual(2, enumerationSignalingMock.signalEnumeratorForCompletionHandlerCallsCount)
		XCTAssertEqual([updatedItem.parentItemIdentifier, updatedItem.itemIdentifier], enumerationSignalingMock.signalEnumeratorForCompletionHandlerReceivedInvocations.map {
			$0.containerItemIdentifier
		})

		let actualItems = try XCTUnwrap(changes(of: updatedItem.parentItemIdentifier, since: containerSyncAnchor)).items

		let permissionProviderMock = PermissionProviderMock()
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
			XCTAssertEqual([updatedItem], actualItems)
		}
		XCTAssert(notificator.popUpdateWorkingSetItems().isEmpty)
		XCTAssert(notificator.getItemIdentifiersToDeleteFromWorkingSet().isEmpty)

		try assertSyncAnchorHasBeenUpdated(oldSyncAnchor: currentSyncAnchor)
	}

	// MARK: Change Log

	func testTwoReadersAtTheSameAnchorBothReceiveTheChange() throws {
		let anchor = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: makeItem(id: 2, type: .file, parentID: rootID))

		let firstChanges = try XCTUnwrap(changes(of: .rootContainer, since: anchor))
		let secondChanges = try XCTUnwrap(changes(of: .rootContainer, since: anchor))
		XCTAssertEqual([identifier(2)], firstChanges.items.map(\.itemIdentifier))
		XCTAssertEqual([identifier(2)], secondChanges.items.map(\.itemIdentifier))
		XCTAssertEqual(firstChanges.anchor, secondChanges.anchor)
	}

	func testReadFromTheReturnedAnchorDoesNotReplayDeliveredChanges() throws {
		let anchor = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: makeItem(id: 2, type: .file, parentID: rootID))
		let firstChanges = try XCTUnwrap(changes(of: .rootContainer, since: anchor))
		XCTAssertEqual([identifier(2)], firstChanges.items.map(\.itemIdentifier))

		XCTAssert(try XCTUnwrap(changes(of: .rootContainer, since: firstChanges.anchor)).items.isEmpty)
	}

	func testFileReaderReceivesOnlyItsOwnItem() throws {
		let anchor = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: makeItem(id: 3, type: .file, parentID: rootID))
		notificator.signalUpdate(for: makeItem(id: 2, type: .file, parentID: rootID))

		XCTAssertEqual([identifier(2)], try XCTUnwrap(changes(of: identifier(2), since: anchor)).items.map(\.itemIdentifier))
		XCTAssertEqual([identifier(2), identifier(3)], try XCTUnwrap(changes(of: .rootContainer, since: anchor)).items.map(\.itemIdentifier).sorted())
	}

	func testFolderUpdateReachesItsParentButNotItself() throws {
		let anchor = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: makeItem(id: 2, type: .folder, parentID: rootID))

		XCTAssertEqual([identifier(2)], try XCTUnwrap(changes(of: .rootContainer, since: anchor)).items.map(\.itemIdentifier))
		XCTAssert(try XCTUnwrap(changes(of: identifier(2), since: anchor)).items.isEmpty)
	}

	func testReaderReceivesTheItemsLatestSnapshot() throws {
		let anchor = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: makeItem(id: 3, type: .file, parentID: rootID))
		notificator.signalUpdate(for: makeItem(id: 3, type: .file, parentID: 2))

		let item = try XCTUnwrap(changes(of: .rootContainer, since: anchor)?.items.first)
		XCTAssertEqual(2, item.metadata.parentID)
	}

	func testUnreadableForeignAndFutureAnchorsExpire() throws {
		let legacyAnchor = try JSONEncoder().encode(SyncAnchor(date: Date()))
		let foreignAnchor = FileProviderNotificator(manager: enumerationSignalingMock).currentContainerSyncAnchor
		let currentAnchor = try JSONDecoder().decode(ContainerSyncAnchor.self, from: notificator.currentContainerSyncAnchor)
		let futureAnchor = try JSONEncoder().encode(ContainerSyncAnchor(epoch: currentAnchor.epoch, generation: currentAnchor.generation + 1, nextPage: nil, isAnswer: false))

		for anchor in [legacyAnchor, Data("garbage".utf8), foreignAnchor, futureAnchor] {
			assertExpired(notificator.containerChanges(for: .rootContainer, since: anchor, listingAnchor: nil, limit: nil))
		}
	}

	func testExpiringContainerChangesExpiresEarlierAnchorsAndDropsTheLog() throws {
		let earlierAnchor = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: makeItem(id: 2, type: .file, parentID: rootID))

		notificator.expireContainerChanges()
		assertExpired(notificator.containerChanges(for: .rootContainer, since: earlierAnchor, listingAnchor: nil, limit: nil))
		XCTAssert(try XCTUnwrap(changes(of: .rootContainer, since: notificator.currentContainerSyncAnchor)).items.isEmpty)
	}

	func testAnchorBelowTheEvictedEntriesExpires() throws {
		let initialAnchor = try JSONDecoder().decode(ContainerSyncAnchor.self, from: notificator.currentContainerSyncAnchor)
		for id in Int64(2) ... 1002 {
			notificator.signalUpdate(for: makeItem(id: id, type: .file, parentID: rootID))
		}
		let floorAnchor = try JSONEncoder().encode(ContainerSyncAnchor(epoch: initialAnchor.epoch, generation: initialAnchor.generation + 1, nextPage: nil, isAnswer: false))

		try assertExpired(notificator.containerChanges(for: .rootContainer, since: JSONEncoder().encode(initialAnchor), listingAnchor: nil, limit: nil))
		XCTAssertEqual(1000, try XCTUnwrap(changes(of: .rootContainer, since: floorAnchor)).items.count)
		XCTAssert(try XCTUnwrap(changes(of: .rootContainer, since: notificator.currentContainerSyncAnchor)).items.isEmpty)
	}

	func testMoreChangedItemsThanTheLimitExpire() throws {
		let anchor = notificator.currentContainerSyncAnchor
		for id in Int64(2) ... 4 {
			notificator.signalUpdate(for: makeItem(id: id, type: .file, parentID: rootID))
		}

		assertExpired(notificator.containerChanges(for: .rootContainer, since: anchor, listingAnchor: nil, limit: 2))
		XCTAssertEqual(3, try XCTUnwrap(changes(of: .rootContainer, since: anchor, limit: 3)).items.count)
	}

	func testRelistRequestExpiresOnlyThatContainer() {
		let anchor = notificator.currentContainerSyncAnchor
		notificator.requestRelist(of: [identifier(2)])

		assertExpired(notificator.containerChanges(for: identifier(2), since: anchor, listingAnchor: nil, limit: nil))
		XCTAssertNotNil(changes(of: identifier(3), since: anchor))
		XCTAssertNotNil(changes(of: identifier(2), since: notificator.currentContainerSyncAnchor))
	}

	func testForgottenItemsAreNoLongerDeliveredUntilSignalledAgain() throws {
		let anchor = notificator.currentContainerSyncAnchor
		let file = makeItem(id: 3, type: .file, parentID: 2)
		notificator.signalUpdate(for: file)
		notificator.signalUpdate(for: makeItem(id: 2, type: .folder, parentID: rootID))

		notificator.forgetItems(withIdentifiers: [identifier(2), identifier(3)])
		XCTAssert(try XCTUnwrap(changes(of: .rootContainer, since: anchor)).items.isEmpty)
		XCTAssert(try XCTUnwrap(changes(of: identifier(2), since: anchor)).items.isEmpty)

		notificator.signalUpdate(for: file)
		XCTAssertEqual([identifier(3)], try XCTUnwrap(changes(of: identifier(2), since: anchor)).items.map(\.itemIdentifier))
	}

	// MARK: Rest of a Listing

	func testAnchorWithANextPageReturnsItsTokenUntilTheTokenIsDropped() throws {
		let start = notificator.currentContainerSyncAnchor
		let restAnchor = try XCTUnwrap(notificator.anchor(start, continuingAt: notificator.keepPageToken("Page 20")))

		for _ in 1 ... 2 {
			let rest = try XCTUnwrap(rest(of: .rootContainer, since: restAnchor))
			XCTAssertEqual("Page 20", rest.pageToken)
			XCTAssertEqual(restAnchor, rest.anchor)
		}
		for number in 1 ... 511 {
			_ = notificator.keepPageToken("\(number)")
		}
		XCTAssertNotNil(rest(of: .rootContainer, since: restAnchor))
		_ = notificator.keepPageToken("512")
		assertExpired(notificator.containerChanges(for: .rootContainer, since: restAnchor, listingAnchor: nil, limit: nil))
	}

	func testPageTokensEndWithTheEpochAndTheirNumbersAreNotReused() {
		let number = notificator.keepPageToken("Page")
		XCTAssertEqual("Page", notificator.pageToken(for: number))

		notificator.expireContainerChanges()

		XCTAssertNil(notificator.pageToken(for: number))
		XCTAssertNotEqual(number, notificator.keepPageToken("Page"))
	}

	func testLargePageTokensDropTheOldestOnesButNeverTheNewest() {
		let numbers = ["a", "b", "c"].map { notificator.keepPageToken(String(repeating: $0, count: 400_000)) }
		XCTAssertEqual([nil, 400_000, 400_000], numbers.map { notificator.pageToken(for: $0)?.count })

		let largeNumber = notificator.keepPageToken(String(repeating: "d", count: 1_500_000))
		XCTAssertEqual([nil, nil, nil], numbers.map { notificator.pageToken(for: $0) })
		XCTAssertEqual(1_500_000, notificator.pageToken(for: largeNumber)?.count)

		notificator.expireContainerChanges()
		XCTAssertNil(notificator.pageToken(for: largeNumber))
	}

	func testAnchorOfAnotherEpochHasNoContinuation() {
		let start = notificator.currentContainerSyncAnchor
		XCTAssertNotNil(notificator.anchor(start, continuingAt: nil))
		XCTAssert(notificator.isCurrent(start))
		XCTAssertNil(notificator.anchor(Data("garbage".utf8), continuingAt: nil))
		XCTAssertFalse(notificator.isCurrent(Data("garbage".utf8)))

		notificator.expireContainerChanges()

		XCTAssertNil(notificator.anchor(start, continuingAt: nil))
		XCTAssertFalse(notificator.isCurrent(start))
	}

	func testListingAnchorReplacesOnlyAnAnchorThatIsNoAnswer() throws {
		let foreignAnchor = FileProviderNotificator(manager: enumerationSignalingMock).currentContainerSyncAnchor
		let listingAnchor = try XCTUnwrap(notificator.anchor(notificator.currentContainerSyncAnchor, continuingAt: nil))
		notificator.signalUpdate(for: makeItem(id: 2, type: .file, parentID: rootID))
		let laterAnchor = notificator.currentContainerSyncAnchor

		let changesSinceForeignAnchor = try XCTUnwrap(changes(of: .rootContainer, since: foreignAnchor, listingAnchor: listingAnchor))
		XCTAssertEqual([identifier(2)], changesSinceForeignAnchor.items.map(\.itemIdentifier))
		XCTAssertEqual([identifier(2)], try XCTUnwrap(changes(of: .rootContainer, since: laterAnchor, listingAnchor: listingAnchor)).items.map(\.itemIdentifier))
		XCTAssert(try XCTUnwrap(changes(of: .rootContainer, since: changesSinceForeignAnchor.anchor, listingAnchor: listingAnchor)).items.isEmpty)
	}

	func testReaderWithoutAListingExpiresOnlyForAFolderWhoseListingMayBeIncomplete() throws {
		let anchor = notificator.currentContainerSyncAnchor
		let answer = try XCTUnwrap(changes(of: .rootContainer, since: anchor)).anchor
		notificator.listingMayBeIncomplete(of: .rootContainer)

		assertExpired(notificator.containerChanges(for: .rootContainer, since: anchor, listingAnchor: nil, limit: nil))
		XCTAssertNotNil(changes(of: .rootContainer, since: anchor, listingAnchor: answer))
		XCTAssertNotNil(changes(of: .rootContainer, since: answer))
		XCTAssertNotNil(changes(of: identifier(2), since: anchor))

		notificator.expireContainerChanges()
		XCTAssertNotNil(changes(of: .rootContainer, since: notificator.currentContainerSyncAnchor))
	}

	func testChangesLoggedDuringTheRestFollowAfterIt() throws {
		let start = notificator.currentContainerSyncAnchor
		notificator.signalUpdate(for: makeItem(id: 2, type: .file, parentID: rootID))
		let restAnchor = try XCTUnwrap(notificator.anchor(start, continuingAt: notificator.keepPageToken("Last")))
		let anchorAfterRest = try XCTUnwrap(notificator.anchor(XCTUnwrap(rest(of: .rootContainer, since: restAnchor)).anchor, continuingAt: nil))
		notificator.signalUpdate(for: makeItem(id: 3, type: .file, parentID: rootID))

		XCTAssertEqual([identifier(2), identifier(3)], try XCTUnwrap(changes(of: .rootContainer, since: anchorAfterRest)).items.map(\.itemIdentifier).sorted())
	}

	func testRelistRequestDuringTheRestExpiresOnlyThatFolder() throws {
		let restAnchor = try XCTUnwrap(notificator.anchor(notificator.currentContainerSyncAnchor, continuingAt: notificator.keepPageToken("Page")))
		notificator.requestRelist(of: [identifier(2)])

		XCTAssertNotNil(rest(of: .rootContainer, since: restAnchor))
		assertExpired(notificator.containerChanges(for: identifier(2), since: restAnchor, listingAnchor: nil, limit: nil))
	}

	func testAnchorAndPageDataStayBelowTheSystemLimitWithALongPageToken() throws {
		for id in Int64(2) ... 1002 {
			notificator.signalUpdate(for: makeItem(id: id, type: .file, parentID: rootID))
		}
		let start = notificator.currentContainerSyncAnchor
		let number = notificator.keepPageToken(String(repeating: "t", count: 2000))

		XCTAssertLessThan(try XCTUnwrap(notificator.anchor(start, continuingAt: number)).count, 500)
		XCTAssertLessThan(ListingPageData(start: start, deliveredItemCount: 9500, nextPage: number).page.rawValue.count, 500)
	}

	func testRelistRequestWakesEachNamedContainerOnce() {
		let expectation = XCTestExpectation()
		expectation.expectedFulfillmentCount = 2
		enumerationSignalingMock.signalEnumeratorForCompletionHandlerClosure = { _, _ in
			expectation.fulfill()
		}
		notificator.requestRelist(of: [identifier(2), identifier(2), .rootContainer])
		wait(for: [expectation], timeout: 120.0)
		XCTAssertEqual([identifier(2), .rootContainer], enumerationSignalingMock.signalEnumeratorForCompletionHandlerReceivedInvocations.map(\.containerItemIdentifier))
	}

	func testRelistingTrackedContainersWakesEachOnlyOnce() {
		let expectation = XCTestExpectation()
		enumerationSignalingMock.signalEnumeratorForCompletionHandlerClosure = { containerItemIdentifier, _ in
			if containerItemIdentifier == .workingSet {
				expectation.fulfill()
			}
		}
		for container in [identifier(2), .rootContainer, identifier(2)] {
			notificator.trackListing(of: container)
		}
		notificator.relistTrackedContainers()
		notificator.relistTrackedContainers()
		notificator.refreshWorkingSet()
		wait(for: [expectation], timeout: 120.0)
		let signaledContainers = enumerationSignalingMock.signalEnumeratorForCompletionHandlerReceivedInvocations.map(\.containerItemIdentifier)
		XCTAssertEqual([identifier(2), .rootContainer, .workingSet].sorted(), signaledContainers.sorted())
	}

	func testUpdateAlsoNotifyingWakesTheExtraContainers() {
		let expectation = XCTestExpectation()
		expectation.expectedFulfillmentCount = 3
		enumerationSignalingMock.signalEnumeratorForCompletionHandlerClosure = { _, _ in
			expectation.fulfill()
		}
		notificator.signalUpdate(for: makeItem(id: 3, type: .file, parentID: 2), alsoNotifying: [.rootContainer])
		wait(for: [expectation], timeout: 120.0)
		XCTAssertEqual([identifier(2), identifier(3), .rootContainer], enumerationSignalingMock.signalEnumeratorForCompletionHandlerReceivedInvocations.map(\.containerItemIdentifier))
	}

	func testConcurrentAppendsAreDeliveredOrStillAhead() throws {
		let ids = Array(Int64(2) ... 501)
		let items = ids.map { makeItem(id: $0, type: .file, parentID: rootID) }
		let notificator = try XCTUnwrap(notificator)
		var anchor = notificator.currentContainerSyncAnchor
		let appendsFinished = OSAllocatedUnfairLock(initialState: false)
		DispatchQueue.global().async {
			for item in items {
				notificator.signalUpdate(for: item)
			}
			appendsFinished.withLock { $0 = true }
		}
		var deliveredIdentifiers = Set<NSFileProviderItemIdentifier>()
		let deadline = Date().addingTimeInterval(120.0)
		while !appendsFinished.withLock({ $0 }), Date() < deadline {
			let readChanges = try XCTUnwrap(changes(of: .rootContainer, since: anchor))
			deliveredIdentifiers.formUnion(readChanges.items.map(\.itemIdentifier))
			anchor = readChanges.anchor
		}
		XCTAssert(appendsFinished.withLock { $0 }, "The appends didn't finish in time")
		try deliveredIdentifiers.formUnion(XCTUnwrap(changes(of: .rootContainer, since: anchor)).items.map(\.itemIdentifier))
		XCTAssertEqual(Set(ids.map { identifier($0) }), deliveredIdentifiers)
	}

	private let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue

	private func identifier(_ id: Int64) -> NSFileProviderItemIdentifier {
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: id)
	}

	private func makeItem(id: Int64, type: CloudItemType, parentID: Int64) -> FileProviderItem {
		return FileProviderItem(metadata: ItemMetadata(id: id, name: "\(id)", type: type, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test)
	}

	private func rest(of containerIdentifier: NSFileProviderItemIdentifier, since anchor: Data) -> (pageToken: String, anchor: Data)? {
		guard case let .rest(pageToken, anchor) = notificator.containerChanges(for: containerIdentifier, since: anchor, listingAnchor: nil, limit: nil) else {
			return nil
		}
		return (pageToken: pageToken, anchor: anchor)
	}

	private func changes(of containerIdentifier: NSFileProviderItemIdentifier, since anchor: Data, listingAnchor: Data? = nil, limit: Int? = nil) -> (items: [FileProviderItem], anchor: Data)? {
		guard case let .changes(items, currentAnchor) = notificator.containerChanges(for: containerIdentifier, since: anchor, listingAnchor: listingAnchor, limit: limit) else {
			return nil
		}
		return (items: items.compactMap { $0 as? FileProviderItem }, anchor: currentAnchor)
	}

	private func assertExpired(_ containerChanges: ContainerChanges, file: StaticString = #filePath, line: UInt = #line) {
		guard case .expired = containerChanges else {
			XCTFail("Expected the anchor to expire", file: file, line: line)
			return
		}
	}

	private func getSortedItemIdentifiersToDeleteFromWorkingSet() -> [NSFileProviderItemIdentifier] {
		return notificator.getItemIdentifiersToDeleteFromWorkingSet().sorted()
	}

	private func assertUpdateWorkingSetHasUpdatedItems() {
		let permissionProviderMock = PermissionProviderMock()
		let actualItems = notificator.popUpdateWorkingSetItems() as? [FileProviderItem]
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
			XCTAssertEqual(updatedItems.sorted(), actualItems?.sorted())
		}
	}

	private func getCurrentSyncAnchorDate() throws -> Date {
		let syncAnchor = try JSONDecoder().decode(SyncAnchor.self, from: notificator.currentSyncAnchor)
		return syncAnchor.date
	}

	private func assertSyncAnchorHasBeenUpdated(oldSyncAnchor: Date) throws {
		let newSyncAnchor = try getCurrentSyncAnchorDate()
		XCTAssert(oldSyncAnchor < newSyncAnchor)
	}
}

extension FileProviderItem: Comparable {
	public static func < (lhs: FileProviderItem, rhs: FileProviderItem) -> Bool {
		return lhs.itemIdentifier < rhs.itemIdentifier
	}
}

extension NSFileProviderItemIdentifier: Comparable {
	public static func < (lhs: NSFileProviderItemIdentifier, rhs: NSFileProviderItemIdentifier) -> Bool {
		return lhs.rawValue < rhs.rawValue
	}
}
