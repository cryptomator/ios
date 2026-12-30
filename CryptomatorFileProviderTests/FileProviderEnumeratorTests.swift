//
//  FileProviderEnumeratorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 24.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderEnumeratorTestCase: XCTestCase {
	var enumerationObserverMock: NSFileProviderEnumerationObserverMock!
	var changeObserverMock: NSFileProviderChangeObserverMock!
	var notificatorMock: FileProviderNotificatorTypeMock!
	var adapterProvidingMock: FileProviderAdapterProvidingMock!
	var adapterMock: FileProviderAdapterTypeMock!
	var localURLProviderMock: LocalURLProviderMock!
	var taskRegistratorMock: SessionTaskRegistratorMock!
	let dbPath = FileManager.default.temporaryDirectory
	let domain = NSFileProviderDomain(vaultUID: "VaultUID-12345", displayName: "Test Vault")
	let items: [FileProviderItem] = [
		.init(metadata: ItemMetadata(id: 2, name: "Test.txt", type: .file, size: 100, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test),
		.init(metadata: ItemMetadata(id: 3, name: "TestFolder", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false), domainIdentifier: .test)
	]
	let deleteItemIdentifiers = [1, 2, 3].map { NSFileProviderItemIdentifier("\($0)") }

	override func setUpWithError() throws {
		enumerationObserverMock = NSFileProviderEnumerationObserverMock()
		changeObserverMock = NSFileProviderChangeObserverMock()
		notificatorMock = FileProviderNotificatorTypeMock()
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		notificatorMock.currentContainerSyncAnchor = notificator.currentContainerSyncAnchor
		notificatorMock.anchorContinuingAtClosure = { notificator.anchor($0, continuingAt: $1) }
		notificatorMock.isCurrentClosure = { notificator.isCurrent($0) }
		notificatorMock.keepPageTokenClosure = { notificator.keepPageToken($0) }
		notificatorMock.pageTokenForClosure = { notificator.pageToken(for: $0) }
		adapterProvidingMock = FileProviderAdapterProvidingMock()
		adapterMock = FileProviderAdapterTypeMock()
		adapterProvidingMock.unlockMonitor = UnlockMonitor()
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, body in
			body()
			return true
		}
		localURLProviderMock = LocalURLProviderMock()
		taskRegistratorMock = SessionTaskRegistratorMock()
	}

	func createSyncAnchor(from date: Date) throws -> NSFileProviderSyncAnchor {
		return try NSFileProviderSyncAnchor(JSONEncoder().encode(SyncAnchor(date: date)))
	}

	func createFullyMockedEnumerator(for itemIdentifier: NSFileProviderItemIdentifier, notificator: FileProviderNotificatorType? = nil) -> FileProviderEnumerator {
		return FileProviderEnumerator(enumeratedItemIdentifier: itemIdentifier, notificator: notificator ?? notificatorMock, domain: domain, dbPath: dbPath, localURLProvider: localURLProviderMock, adapterProvider: adapterProvidingMock, taskRegistrator: taskRegistratorMock)
	}

	func assertChangeObserverUpdated(deletedItems: [NSFileProviderItemIdentifier], updatedItems: [FileProviderItem], currentSyncAnchor: NSFileProviderSyncAnchor) {
		let permissionProviderMock = PermissionProviderMock()
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading

			XCTAssertEqual([deletedItems], changeObserverMock.didDeleteItemsWithIdentifiersReceivedInvocations)
			let receivedUpdatedItems = changeObserverMock.didUpdateReceivedInvocations as? [[FileProviderItem]]
			XCTAssertEqual([updatedItems], receivedUpdatedItems)
			XCTAssertEqual([currentSyncAnchor], changeObserverMock.finishEnumeratingChangesUpToMoreComingReceivedInvocations.map(\.anchor))
			XCTAssertFalse(changeObserverMock.finishEnumeratingWithErrorCalled)
		}
	}
}

class FileProviderEnumeratorTests: FileProviderEnumeratorTestCase {
	// MARK: Enumerate Items

	func testEnumerateItemsFromScratch() async {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let page = NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
		let itemList = FileProviderItemList(items: items, nextPageToken: nil)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = itemList
		enumerationObserverMock.finishEnumeratingUpToClosure = { _ in
			expectation.fulfill()
		}
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [expectation], timeout: 120.0)
		assertWaitForSemaphoreCalled()
		assertEnumerateItemObserverSucceeded()
		assertEnumerateItemsCalled(for: .rootContainer, pageToken: nil)
		XCTAssertEqual([.rootContainer], notificatorMock.trackListingOfReceivedInvocations)
	}

	func testEnumerateItemsHandsTheAdapterItsOwnPageTokenBack() async throws {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let pageToken = String(repeating: "t", count: 2000)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: items, nextPageToken: pageToken)

		let firstAnswer = try await finishedPage(of: enumerator, startingAt: initialPage)
		let nextPage = try XCTUnwrap(firstAnswer)
		XCTAssertLessThan(nextPage.rawValue.count, 500)
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: items, nextPageToken: nil)
		let lastPage = try await finishedPage(of: enumerator, startingAt: nextPage)

		XCTAssertNil(lastPage)
		XCTAssertEqual([nil, pageToken], adapterMock.enumerateItemsForWithPageTokenReceivedInvocations.map(\.pageToken))
		XCTAssertEqual(2, enumerationObserverMock.didEnumerateCallsCount)
		XCTAssert(notificatorMock.listingMayBeIncompleteOfReceivedInvocations.isEmpty, "An ordinary listing of several pages is complete")
	}

	func testListingEndsOnceAnotherPageCouldCrossTheCap() async throws {
		let testCases: [(pageSizes: [Int], endsEarly: Bool)] = [
			(Array(repeating: 500, count: 19), false),
			(Array(repeating: 500, count: 20), true),
			(Array(repeating: 500, count: 18) + [501], true),
			(Array(repeating: 499, count: 19) + [700], true)
		]
		for testCase in testCases {
			try setUpWithError()
			adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
			let enumerator = createFullyMockedEnumerator(for: .rootContainer)
			var page: NSFileProviderPage? = initialPage
			for (index, pageSize) in testCase.pageSizes.enumerated() {
				let currentPage = try XCTUnwrap(page, "\(testCase.pageSizes.prefix(index)) ended the listing")
				adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: Array(repeating: items[0], count: pageSize), nextPageToken: "\(index)")
				page = try await finishedPage(of: enumerator, startingAt: currentPage)
			}
			XCTAssertEqual(testCase.endsEarly, page == nil, "\(testCase.pageSizes)")
			XCTAssertEqual(testCase.endsEarly ? [.rootContainer] : [], notificatorMock.listingMayBeIncompleteOfReceivedInvocations)
		}
	}

	func testUnreadableOrExpiredPageDataExpiresInsteadOfStartingOver() async {
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		let start = notificator.currentContainerSyncAnchor
		let enumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: notificator)
		let pageOfDroppedToken = ListingPageData(start: start, deliveredItemCount: 500, nextPage: 512).page
		let foreignStart = FileProviderNotificator(manager: EnumerationSignalingMock()).currentContainerSyncAnchor
		let pageOfForeignListing = ListingPageData(start: foreignStart, deliveredItemCount: 500, nextPage: notificator.keepPageToken("Foo")).page

		for page in [NSFileProviderPage(Data("Foo".utf8)), pageOfDroppedToken, pageOfForeignListing] {
			let error = await listingError(of: enumerator, startingAt: page)
			assertSyncAnchorExpired(error)
		}
		assertEnumerateItemsNotCalled()
	}

	func testPageOfALockedVaultReportsTheLockRatherThanAnExpiredPage() async {
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorThrowableError = UnlockMonitorError.defaultLock

		_ = await listingError(of: createFullyMockedEnumerator(for: .rootContainer), startingAt: NSFileProviderPage(Data("Foo".utf8)))

		assertErrorWrapped(.defaultLock)
	}

	func testListingWhoseFirstPageUnlocksTheVaultGoesOnFromItsOwnStart() async throws {
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		let enumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: notificator)
		let anchorOfTheLockedVault = NSFileProviderSyncAnchor(notificator.currentContainerSyncAnchor)
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: items, nextPageToken: nil)
		let adapterMock = try XCTUnwrap(adapterMock)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorClosure = { _, _, _, _, _ in
			notificator.expireContainerChanges()
			return adapterMock
		}

		let nextPage = try await finishedPage(of: enumerator, startingAt: initialPage)
		notificator.signalUpdate(for: items[0])
		_ = try await changesAnswer(of: enumerator, from: anchorOfTheLockedVault)

		XCTAssertNil(nextPage)
		XCTAssertEqual([2], enumerationObserverMock.didEnumerateReceivedInvocations.map(\.count))
		XCTAssertEqual([[2]], changeObserverMock.didUpdateReceivedInvocations.map { $0.compactMap { ($0 as? FileProviderItem)?.metadata.id } })
	}

	func testItemsAreHandedOverOnlyWhileTheVaultIsKeptUnlocked() async throws {
		let isKeptUnlocked = OSAllocatedUnfairLock(initialState: false)
		// The real manager runs the body on its serial queue, so a call back into it would crash.
		let adapterMock = try XCTUnwrap(adapterMock)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorClosure = { _, _, _, _, _ in
			XCTAssertFalse(isKeptUnlocked.withLock { $0 }, "Called back into the manager")
			return adapterMock
		}
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, body in
			XCTAssertFalse(isKeptUnlocked.withLock { $0 }, "Called back into the manager")
			isKeptUnlocked.withLock { $0 = true }
			body()
			isKeptUnlocked.withLock { $0 = false }
			return true
		}
		enumerationObserverMock.didEnumerateClosure = { _ in XCTAssert(isKeptUnlocked.withLock { $0 }, "Handed over a listing page after the check") }
		changeObserverMock.didUpdateClosure = { _ in XCTAssert(isKeptUnlocked.withLock { $0 }, "Handed over changes after the check") }
		changeObserverMock.didDeleteItemsWithIdentifiersClosure = { _ in XCTAssert(isKeptUnlocked.withLock { $0 }, "Handed over deletions after the check") }
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		let enumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: notificator)
		let firstAnchor = NSFileProviderSyncAnchor(notificator.currentContainerSyncAnchor)

		try await listUntilTheRest(with: enumerator, nextPageToken: "Rest")
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: items, nextPageToken: nil)
		let rest = try await changesAnswer(of: enumerator, from: firstAnchor)
		_ = try await changesAnswer(of: enumerator, from: rest.anchor)
		let workingSetEnumerator = createFullyMockedEnumerator(for: .workingSet, notificator: notificator)
		_ = try await finishedPage(of: workingSetEnumerator, startingAt: initialPage)
		adapterMock.lastUnlockedDate = .distantPast
		notificator.removeItemsFromWorkingSet(with: deleteItemIdentifiers)
		_ = try await changesAnswer(of: workingSetEnumerator, from: createSyncAnchor(from: Date()))

		XCTAssertEqual(2, enumerationObserverMock.didEnumerateCallsCount)
		XCTAssertEqual(3, changeObserverMock.didUpdateCallsCount)
		XCTAssertEqual([Set(deleteItemIdentifiers)], changeObserverMock.didDeleteItemsWithIdentifiersReceivedInvocations.map(Set.init))
	}

	func testListingPageIsNotHandedOverWhenTheVaultWasLockedDuringItsFetch() async {
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: items, nextPageToken: nil)
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, _ in false }

		_ = await listingError(of: createFullyMockedEnumerator(for: .rootContainer), startingAt: initialPage)

		assertErrorWrapped(.defaultLock)
	}

	func testListingPageExpiresWhenTheVaultWasLockedAndUnlockedDuringItsFetch() async {
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		let itemList = FileProviderItemList(items: items, nextPageToken: nil)
		adapterMock.enumerateItemsForWithPageTokenClosure = { _, _ in
			notificator.expireContainerChanges()
			return itemList
		}

		let error = await listingError(of: createFullyMockedEnumerator(for: .rootContainer, notificator: notificator), startingAt: initialPage)

		assertSyncAnchorExpired(error)
		XCTAssertFalse(enumerationObserverMock.didEnumerateCalled)
	}

	func testWorkingSetIsEmptyWhenTheVaultWasLockedDuringItsEnumeration() async throws {
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: items, nextPageToken: nil)
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, _ in false }

		let nextPage = try await finishedPage(of: createFullyMockedEnumerator(for: .workingSet), startingAt: initialPage)

		XCTAssertNil(nextPage)
		XCTAssertEqual([0], enumerationObserverMock.didEnumerateReceivedInvocations.map(\.count))
	}

	func testEnumerateItemsFailed() async {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let page = NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenClosure = { _, _ in throw CloudProviderError.noInternetConnection }
		enumerationObserverMock.finishEnumeratingWithErrorClosure = { _ in
			expectation.fulfill()
		}
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [expectation], timeout: 120.0)
		assertWaitForSemaphoreCalled()
		assertEnumerateItemsObserverFailed(with: .noInternetConnection)
		assertEnumerateItemsCalled(for: .rootContainer, pageToken: nil)
	}

	func testEnumerateItemsFailedAdapterNotFound() async {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let page = NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorThrowableError = UnlockMonitorError.defaultLock
		enumerationObserverMock.finishEnumeratingWithErrorClosure = { _ in
			expectation.fulfill()
		}
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [expectation], timeout: 120.0)
		assertWaitForSemaphoreCalled()
		assertErrorWrapped(.defaultLock)
		XCTAssertFalse(notificatorMock.trackListingOfCalled)
	}

	func testEnumerateItemsRefusedByCloudIsWrappedForUnauthorizedScreen() async throws {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let page = NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenClosure = { _, _ in throw NSFileProviderError(.notAuthenticated) }
		enumerationObserverMock.finishEnumeratingWithErrorClosure = { _ in
			expectation.fulfill()
		}
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [expectation], timeout: 120.0)
		let receivedError = try XCTUnwrap(enumerationObserverMock.finishEnumeratingWithErrorReceivedInvocations.first) as NSError
		XCTAssertEqual(domain.identifier, receivedError.userInfo[DomainIdentifierErrorKey] as? NSFileProviderDomainIdentifier)
		XCTAssertEqual(domain.displayName, receivedError.userInfo[VaultNameErrorKey] as? String)
		XCTAssertEqual(domain.pathRelativeToDocumentStorage, receivedError.userInfo[PathRelativeToDocumentStorageErrorKey] as? String)
		XCTAssertEqual(NSFileProviderError(.notAuthenticated) as NSError, receivedError.userInfo[NSUnderlyingErrorKey] as? NSError)
		XCTAssertFalse(enumerationObserverMock.finishEnumeratingUpToCalled)
	}

	func testListingWrapsTheTextOfAFileServerError() async throws {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenClosure = { _, _ in throw CocoaError.fileServerFailure(text: "Denied") }
		let expectation = XCTestExpectation()
		enumerationObserverMock.finishEnumeratingWithErrorClosure = { _ in expectation.fulfill() }
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
		await fulfillment(of: [expectation], timeout: 120.0)

		let receivedError = try XCTUnwrap(enumerationObserverMock.finishEnumeratingWithErrorReceivedInvocations.first) as NSError
		XCTAssertEqual(NSFileProviderError.notAuthenticated.rawValue, receivedError.code)
		XCTAssertEqual("Denied", receivedError.userInfo[FileProviderLocalizedDescriptionErrorKey] as? String)
		XCTAssertEqual("Denied", (receivedError.userInfo[NSUnderlyingErrorKey] as? NSError)?.localizedDescription)
	}

	// MARK: Enumerate Changes

	func testEnumerateChanges() {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let syncAnchor = NSFileProviderSyncAnchor(Data("Old".utf8))
		let currentAnchor = Data("Current".utf8)
		notificatorMock.containerChangesForSinceListingAnchorLimitReturnValue = .changes(items, anchor: currentAnchor)
		enumerator.enumerateChanges(for: changeObserverMock, from: syncAnchor)

		XCTAssertEqual(.rootContainer, notificatorMock.containerChangesForSinceListingAnchorLimitReceivedArguments?.containerIdentifier)
		XCTAssertEqual(syncAnchor.rawValue, notificatorMock.containerChangesForSinceListingAnchorLimitReceivedArguments?.anchorData)
		let permissionProviderMock = PermissionProviderMock()
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
			XCTAssertEqual([items], changeObserverMock.didUpdateReceivedInvocations as? [[FileProviderItem]])
		}
		XCTAssertEqual([NSFileProviderSyncAnchor(currentAnchor)], changeObserverMock.finishEnumeratingChangesUpToMoreComingReceivedInvocations.map(\.anchor))
		XCTAssertEqual([false], changeObserverMock.finishEnumeratingChangesUpToMoreComingReceivedInvocations.map(\.moreComing))
		XCTAssertFalse(changeObserverMock.didDeleteItemsWithIdentifiersCalled)
		XCTAssertFalse(changeObserverMock.finishEnumeratingWithErrorCalled)
	}

	func testEnumerateChangesFromExpiredAnchorFails() throws {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		notificatorMock.containerChangesForSinceListingAnchorLimitReturnValue = .expired
		enumerator.enumerateChanges(for: changeObserverMock, from: NSFileProviderSyncAnchor(Data("Old".utf8)))

		try assertChangesExpired()
	}

	func testEnumerateChangesOfLockedVaultExpiresWithoutReadingTheLog() throws {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, _ in false }
		enumerator.enumerateChanges(for: changeObserverMock, from: NSFileProviderSyncAnchor(Data("Old".utf8)))

		XCTAssertEqual([domain.identifier], adapterProvidingMock.performWhileUnlockedDomainIdentifierReceivedInvocations)
		XCTAssertFalse(notificatorMock.containerChangesForSinceListingAnchorLimitCalled)
		try assertChangesExpired()
	}

	func testEnumerateChangesLimitsToHundredTimesTheSuggestedBatchSize() {
		XCTAssertEqual(500, changeLimit(suggestedBatchSize: 5))
	}

	func testEnumerateChangesHasNoLimitWithoutAUsableSuggestedBatchSize() {
		XCTAssertNil(changeLimit(suggestedBatchSize: nil))
		XCTAssertNil(changeLimit(suggestedBatchSize: 0))
		XCTAssertNil(changeLimit(suggestedBatchSize: Int.max))
	}

	// MARK: Rest of a Listing

	func testRestFollowsPageByPageAndThenTheOrdinaryChanges() async throws {
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		let enumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: notificator)
		let firstAnchor = NSFileProviderSyncAnchor(notificator.currentContainerSyncAnchor)
		try await listUntilTheRest(with: enumerator, nextPageToken: "Second to last")
		notificator.signalUpdate(for: items[0])

		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: [items[0]], nextPageToken: "Last")
		let firstRest = try await changesAnswer(of: enumerator, from: firstAnchor)
		let repeatedRest = try await changesAnswer(of: enumerator, from: firstAnchor)
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: [items[1]], nextPageToken: nil)
		let lastRest = try await changesAnswer(of: enumerator, from: repeatedRest.anchor)
		let ordinaryChanges = try await changesAnswer(of: enumerator, from: lastRest.anchor)

		XCTAssertEqual([true, true, true, false], [firstRest, repeatedRest, lastRest, ordinaryChanges].map(\.moreComing))
		XCTAssertEqual([nil, "Second to last", "Second to last", "Last"], adapterMock.enumerateItemsForWithPageTokenReceivedInvocations.map(\.pageToken))
		XCTAssertEqual([[2], [2], [3], [2]], changeObserverMock.didUpdateReceivedInvocations.map { $0.compactMap { ($0 as? FileProviderItem)?.metadata.id } })
	}

	func testListingResumedByANewEnumeratorKeepsAChangeSinceItsFirstPage() async throws {
		let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: [], nextPageToken: "Last")
		let firstAnswer = try await finishedPage(of: createFullyMockedEnumerator(for: .rootContainer, notificator: notificator), startingAt: initialPage)
		let lastPage = try XCTUnwrap(firstAnswer)
		notificator.signalUpdate(for: items[0])
		let resumingEnumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: notificator)
		let laterAnchor = NSFileProviderSyncAnchor(notificator.currentContainerSyncAnchor)
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: [], nextPageToken: nil)
		_ = try await finishedPage(of: resumingEnumerator, startingAt: lastPage)

		_ = try await changesAnswer(of: resumingEnumerator, from: laterAnchor)
		XCTAssertEqual([[2]], changeObserverMock.didUpdateReceivedInvocations.map { $0.compactMap { ($0 as? FileProviderItem)?.metadata.id } })

		let error = await changesError(of: createFullyMockedEnumerator(for: .rootContainer, notificator: notificator), from: laterAnchor)
		assertSyncAnchorExpired(error)
	}

	func testRestExpiresWhenTheVaultWasLockedDuringItsFetch() async throws {
		// Large enough to push out every other kept page token.
		let itemList = FileProviderItemList(items: items, nextPageToken: String(repeating: "t", count: 1_000_000))
		for isUnlockedAgain in [false, true] {
			for fetchError in [nil, NSFileProviderError(.serverUnreachable)] {
				try setUpWithError()
				let notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
				let enumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: notificator)
				let firstAnchor = NSFileProviderSyncAnchor(notificator.currentContainerSyncAnchor)
				try await listUntilTheRest(with: enumerator, nextPageToken: "Rest")
				let adapterProvidingMock = try XCTUnwrap(adapterProvidingMock)
				var currentPageTokenNumber: Int?
				adapterMock.enumerateItemsForWithPageTokenClosure = { _, _ in
					notificator.expireContainerChanges()
					currentPageTokenNumber = notificator.keepPageToken("Current")
					adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, body in
						if isUnlockedAgain {
							body()
						}
						return isUnlockedAgain
					}
					if let fetchError = fetchError {
						throw fetchError
					}
					return itemList
				}

				let error = await changesError(of: enumerator, from: firstAnchor)

				assertSyncAnchorExpired(error)
				XCTAssertFalse(changeObserverMock.didUpdateCalled)
				XCTAssertEqual("Current", try notificator.pageToken(for: XCTUnwrap(currentPageTokenNumber)))
			}
		}
	}

	func testRestExpiresWhenTheVaultRefusesTheAdapter() async throws {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: FileProviderNotificator(manager: EnumerationSignalingMock()))
		let firstAnchor = try XCTUnwrap(currentSyncAnchor(of: enumerator))
		try await listUntilTheRest(with: enumerator, nextPageToken: "Rest")
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorThrowableError = UnlockMonitorError.defaultLock

		await assertSyncAnchorExpired(changesError(of: enumerator, from: firstAnchor))
	}

	func testFailedFetchOfTheRestReportsItsError() async throws {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer, notificator: FileProviderNotificator(manager: EnumerationSignalingMock()))
		let firstAnchor = try XCTUnwrap(currentSyncAnchor(of: enumerator))
		try await listUntilTheRest(with: enumerator, nextPageToken: "Rest")

		for code in [NSFileProviderError.serverUnreachable, .syncAnchorExpired] {
			adapterMock.enumerateItemsForWithPageTokenThrowableError = NSFileProviderError(code)
			let error = await changesError(of: enumerator, from: firstAnchor)
			XCTAssertEqual(code, (error as? NSFileProviderError)?.code)
		}
		adapterMock.enumerateItemsForWithPageTokenThrowableError = NSFileProviderError(.notAuthenticated)
		let refusal = await changesError(of: enumerator, from: firstAnchor) as NSError?
		XCTAssertEqual(domain.displayName, refusal?.userInfo[VaultNameErrorKey] as? String, "Only a wrapped error shows the sign-in screen")
		adapterMock.enumerateItemsForWithPageTokenThrowableError = CocoaError.fileServerFailure(text: "Denied")
		let serverError = await changesError(of: enumerator, from: firstAnchor) as NSError?
		XCTAssertEqual("Denied", serverError?.userInfo[FileProviderLocalizedDescriptionErrorKey] as? String)
	}

	func testCurrentSyncAnchorIsTheWorkingSetAnchorOnlyForTheWorkingSet() {
		let workingSetAnchor = Data("WorkingSet".utf8)
		let containerAnchor = Data("Container".utf8)
		notificatorMock.currentSyncAnchor = workingSetAnchor
		notificatorMock.currentContainerSyncAnchor = containerAnchor

		XCTAssertEqual(workingSetAnchor, currentSyncAnchor(of: .workingSet)?.rawValue)
		XCTAssertEqual(containerAnchor, currentSyncAnchor(of: .rootContainer)?.rawValue)
		XCTAssertEqual(containerAnchor, currentSyncAnchor(of: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))?.rawValue)
	}

	private let initialPage = NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)

	private func finishedPage(of enumerator: FileProviderEnumerator, startingAt page: NSFileProviderPage) async throws -> NSFileProviderPage? {
		let finished = XCTestExpectation(description: "Page finished")
		enumerationObserverMock.finishEnumeratingUpToClosure = { _ in finished.fulfill() }
		enumerationObserverMock.finishEnumeratingWithErrorClosure = { error in
			XCTFail("The page failed with \(error)")
			finished.fulfill()
		}
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [finished], timeout: 120.0)
		return try XCTUnwrap(enumerationObserverMock.finishEnumeratingUpToReceivedInvocations.last)
	}

	private func listingError(of enumerator: FileProviderEnumerator, startingAt page: NSFileProviderPage) async -> Error? {
		let failed = XCTestExpectation(description: "Page failed")
		enumerationObserverMock.finishEnumeratingUpToClosure = { _ in
			XCTFail("The page didn't fail")
			failed.fulfill()
		}
		enumerationObserverMock.finishEnumeratingWithErrorClosure = { _ in failed.fulfill() }
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [failed], timeout: 120.0)
		return enumerationObserverMock.finishEnumeratingWithErrorReceivedError
	}

	/// Lists a single page that is long enough to end the listing, so that the page of `nextPageToken` follows as a change.
	private func listUntilTheRest(with enumerator: FileProviderEnumerator, nextPageToken: String) async throws {
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = FileProviderItemList(items: Array(repeating: items[0], count: 9501), nextPageToken: nextPageToken)
		let nextPage = try await finishedPage(of: enumerator, startingAt: initialPage)
		XCTAssertNil(nextPage)
	}

	private func changesAnswer(of enumerator: FileProviderEnumerator, from anchor: NSFileProviderSyncAnchor) async throws -> (anchor: NSFileProviderSyncAnchor, moreComing: Bool) {
		let finished = XCTestExpectation(description: "Changes finished")
		changeObserverMock.finishEnumeratingChangesUpToMoreComingClosure = { _, _ in finished.fulfill() }
		changeObserverMock.finishEnumeratingWithErrorClosure = { error in
			XCTFail("The changes failed with \(error)")
			finished.fulfill()
		}
		enumerator.enumerateChanges(for: changeObserverMock, from: anchor)
		await fulfillment(of: [finished], timeout: 120.0)
		return try XCTUnwrap(changeObserverMock.finishEnumeratingChangesUpToMoreComingReceivedInvocations.last)
	}

	private func changesError(of enumerator: FileProviderEnumerator, from anchor: NSFileProviderSyncAnchor) async -> Error? {
		let failed = XCTestExpectation(description: "Changes failed")
		changeObserverMock.finishEnumeratingChangesUpToMoreComingClosure = { _, _ in
			XCTFail("The changes didn't fail")
			failed.fulfill()
		}
		changeObserverMock.finishEnumeratingWithErrorClosure = { _ in failed.fulfill() }
		enumerator.enumerateChanges(for: changeObserverMock, from: anchor)
		await fulfillment(of: [failed], timeout: 120.0)
		return changeObserverMock.finishEnumeratingWithErrorReceivedError
	}

	private func assertSyncAnchorExpired(_ error: Error?, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(.syncAnchorExpired, (error as? NSFileProviderError)?.code, file: file, line: line)
	}

	private func assertChangesExpired(file: StaticString = #filePath, line: UInt = #line) throws {
		let error = try XCTUnwrap(changeObserverMock.finishEnumeratingWithErrorReceivedError as NSError?, file: file, line: line)
		XCTAssertEqual(NSFileProviderErrorDomain, error.domain, file: file, line: line)
		XCTAssertEqual(NSFileProviderError.syncAnchorExpired.rawValue, error.code, file: file, line: line)
		XCTAssertFalse(changeObserverMock.didUpdateCalled, file: file, line: line)
		XCTAssertFalse(changeObserverMock.finishEnumeratingChangesUpToMoreComingCalled, file: file, line: line)
	}

	private func changeLimit(suggestedBatchSize: Int?) -> Int? {
		let observer: NSFileProviderChangeObserverMock
		if let suggestedBatchSize = suggestedBatchSize {
			let batchSizingObserver = NSFileProviderBatchSizingChangeObserverMock()
			batchSizingObserver.suggestedBatchSize = suggestedBatchSize
			observer = batchSizingObserver
		} else {
			observer = NSFileProviderChangeObserverMock()
		}
		notificatorMock.containerChangesForSinceListingAnchorLimitReturnValue = .expired
		createFullyMockedEnumerator(for: .rootContainer).enumerateChanges(for: observer, from: NSFileProviderSyncAnchor(Data()))
		return notificatorMock.containerChangesForSinceListingAnchorLimitReceivedArguments?.limit
	}

	private func currentSyncAnchor(of identifier: NSFileProviderItemIdentifier) -> NSFileProviderSyncAnchor? {
		return currentSyncAnchor(of: createFullyMockedEnumerator(for: identifier))
	}

	private func currentSyncAnchor(of enumerator: FileProviderEnumerator) -> NSFileProviderSyncAnchor? {
		var receivedAnchor: NSFileProviderSyncAnchor?
		enumerator.currentSyncAnchor { receivedAnchor = $0 }
		return receivedAnchor
	}

	private func assertWaitForSemaphoreCalled() {
		XCTAssertEqual(1, adapterProvidingMock.unlockMonitorGetterCallsCount)
	}

	private func assertEnumerateItemsCalled(for identifier: NSFileProviderItemIdentifier, pageToken: String?) {
		XCTAssertEqual(1, adapterMock.enumerateItemsForWithPageTokenCallsCount)
		XCTAssertEqual(identifier, adapterMock.enumerateItemsForWithPageTokenReceivedArguments?.identifier)
		XCTAssertEqual(pageToken, adapterMock.enumerateItemsForWithPageTokenReceivedArguments?.pageToken)
	}

	private func assertEnumerateItemsNotCalled() {
		XCTAssertFalse(adapterMock.enumerateItemsForWithPageTokenCalled)
	}

	private func assertEnumerateItemObserverSucceeded() {
		let permissionProviderMock = PermissionProviderMock()
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading

			XCTAssertEqual([nil], enumerationObserverMock.finishEnumeratingUpToReceivedInvocations)
			let receivedInvocations = enumerationObserverMock.didEnumerateReceivedInvocations as? [[FileProviderItem]]
			XCTAssertEqual([items], receivedInvocations)
			XCTAssertFalse(enumerationObserverMock.finishEnumeratingWithErrorCalled)
		}
	}

	private func assertEnumerateItemsObserverFailed(with error: CloudProviderError) {
		let receivedErrors = enumerationObserverMock.finishEnumeratingWithErrorReceivedInvocations as? [CloudProviderError]
		XCTAssertEqual([error], receivedErrors)
		XCTAssertFalse(enumerationObserverMock.finishEnumeratingUpToCalled)
		XCTAssertFalse(enumerationObserverMock.didEnumerateCalled)
	}

	private func assertErrorWrapped(_ error: UnlockMonitorError) {
		let receivedErrors = enumerationObserverMock.finishEnumeratingWithErrorReceivedInvocations as? [NSFileProviderError]
		let expectedWrappedError = ErrorWrapper.wrapError(error, domain: domain)
		XCTAssertEqual([expectedWrappedError], receivedErrors)
		XCTAssertFalse(enumerationObserverMock.finishEnumeratingUpToCalled)
		XCTAssertFalse(enumerationObserverMock.didEnumerateCalled)
	}
}
