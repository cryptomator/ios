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

	func createSyncAnchor(from date: Date, locked: Bool = false) throws -> NSFileProviderSyncAnchor {
		return try NSFileProviderSyncAnchor(JSONEncoder().encode(SyncAnchor(invalidated: locked, date: date)))
	}

	func createFullyMockedEnumerator(for itemIdentifier: NSFileProviderItemIdentifier) -> FileProviderEnumerator {
		return FileProviderEnumerator(enumeratedItemIdentifier: itemIdentifier, notificator: notificatorMock, domain: domain, dbPath: dbPath, localURLProvider: localURLProviderMock, adapterProvider: adapterProvidingMock, taskRegistrator: taskRegistratorMock)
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
		assertEnumerateItemObserverSucceeded(itemList: itemList)
		assertEnumerateItemsCalled(for: .rootContainer, pageToken: nil)
		XCTAssertEqual([.rootContainer], notificatorMock.trackListingOfReceivedInvocations)
	}

	func testEnumerateItemsFromScratchWithNextPageToken() async {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let page = NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
		let nextPageToken = "Foo"
		let nextFileProviderPage = NSFileProviderPage(Data(nextPageToken.utf8))
		let itemList = FileProviderItemList(items: items, nextPageToken: nextFileProviderPage)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = itemList
		enumerationObserverMock.finishEnumeratingUpToClosure = { _ in
			expectation.fulfill()
		}
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [expectation], timeout: 120.0)
		assertWaitForSemaphoreCalled()
		assertEnumerateItemObserverSucceeded(itemList: itemList)
		assertEnumerateItemsCalled(for: .rootContainer, pageToken: nil)
	}

	func testEnumerateItemsWithPageToken() async {
		let expectation = XCTestExpectation()
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let pageToken = "Foo"
		let page = NSFileProviderPage(Data(pageToken.utf8))
		let itemList = FileProviderItemList(items: items, nextPageToken: nil)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapterMock
		adapterMock.enumerateItemsForWithPageTokenReturnValue = itemList
		enumerationObserverMock.finishEnumeratingUpToClosure = { _ in
			expectation.fulfill()
		}
		enumerator.enumerateItems(for: enumerationObserverMock, startingAt: page)
		await fulfillment(of: [expectation], timeout: 120.0)
		assertWaitForSemaphoreCalled()
		assertEnumerateItemObserverSucceeded(itemList: itemList)
		assertEnumerateItemsCalled(for: .rootContainer, pageToken: pageToken)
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

	// MARK: Enumerate Changes

	func testEnumerateChanges() {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		let syncAnchor = NSFileProviderSyncAnchor(Data("Old".utf8))
		let currentAnchor = Data("Current".utf8)
		notificatorMock.containerChangesForSinceLimitReturnValue = .changes(items, anchor: currentAnchor)
		enumerator.enumerateChanges(for: changeObserverMock, from: syncAnchor)

		XCTAssertEqual(.rootContainer, notificatorMock.containerChangesForSinceLimitReceivedArguments?.containerIdentifier)
		XCTAssertEqual(syncAnchor.rawValue, notificatorMock.containerChangesForSinceLimitReceivedArguments?.anchorData)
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
		notificatorMock.containerChangesForSinceLimitReturnValue = .expired
		enumerator.enumerateChanges(for: changeObserverMock, from: NSFileProviderSyncAnchor(Data("Old".utf8)))

		try assertChangesExpired()
	}

	func testEnumerateChangesOfLockedVaultExpiresWithoutReadingTheLog() throws {
		let enumerator = createFullyMockedEnumerator(for: .rootContainer)
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, _ in false }
		enumerator.enumerateChanges(for: changeObserverMock, from: NSFileProviderSyncAnchor(Data("Old".utf8)))

		XCTAssertEqual([domain.identifier], adapterProvidingMock.performWhileUnlockedDomainIdentifierReceivedInvocations)
		XCTAssertFalse(notificatorMock.containerChangesForSinceLimitCalled)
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

	func testCurrentSyncAnchorIsTheWorkingSetAnchorOnlyForTheWorkingSet() {
		let workingSetAnchor = Data("WorkingSet".utf8)
		let containerAnchor = Data("Container".utf8)
		notificatorMock.currentSyncAnchor = workingSetAnchor
		notificatorMock.currentContainerSyncAnchor = containerAnchor

		XCTAssertEqual(workingSetAnchor, currentSyncAnchor(of: .workingSet)?.rawValue)
		XCTAssertEqual(containerAnchor, currentSyncAnchor(of: .rootContainer)?.rawValue)
		XCTAssertEqual(containerAnchor, currentSyncAnchor(of: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2))?.rawValue)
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
		notificatorMock.containerChangesForSinceLimitReturnValue = .expired
		createFullyMockedEnumerator(for: .rootContainer).enumerateChanges(for: observer, from: NSFileProviderSyncAnchor(Data()))
		return notificatorMock.containerChangesForSinceLimitReceivedArguments?.limit
	}

	private func currentSyncAnchor(of identifier: NSFileProviderItemIdentifier) -> NSFileProviderSyncAnchor? {
		var receivedAnchor: NSFileProviderSyncAnchor?
		createFullyMockedEnumerator(for: identifier).currentSyncAnchor { receivedAnchor = $0 }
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

	private func assertEnumerateItemObserverSucceeded(itemList: FileProviderItemList) {
		let permissionProviderMock = PermissionProviderMock()
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading

			XCTAssertEqual([itemList.nextPageToken], enumerationObserverMock.finishEnumeratingUpToReceivedInvocations)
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
