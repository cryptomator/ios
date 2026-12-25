//
//  FileProviderNotificatorMock.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 21.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorFileProvider
import FileProvider
import Foundation

// swiftlint:disable all
/// @unchecked Sendable: test double, never touched concurrently
final class FileProviderNotificatorTypeMock: FileProviderNotificatorType, @unchecked Sendable {
	// MARK: - currentSyncAnchor

	var currentSyncAnchor: Data {
		get { underlyingCurrentSyncAnchor }
		set(value) { underlyingCurrentSyncAnchor = value }
	}

	private var underlyingCurrentSyncAnchor: Data!

	// MARK: - currentContainerSyncAnchor

	var currentContainerSyncAnchor: Data {
		get { underlyingCurrentContainerSyncAnchor }
		set(value) { underlyingCurrentContainerSyncAnchor = value }
	}

	private var underlyingCurrentContainerSyncAnchor: Data!

	var isListedWorkingSetEmpty = false

	// MARK: - invalidatedWorkingSet

	var invalidatedWorkingSetCallsCount = 0
	var invalidatedWorkingSetCalled: Bool {
		invalidatedWorkingSetCallsCount > 0
	}

	var invalidatedWorkingSetClosure: (() -> Void)?

	func invalidatedWorkingSet() {
		invalidatedWorkingSetCallsCount += 1
		invalidatedWorkingSetClosure?()
	}

	// MARK: - getItemIdentifiersToDeleteFromWorkingSet

	var getItemIdentifiersToDeleteFromWorkingSetCallsCount = 0
	var getItemIdentifiersToDeleteFromWorkingSetCalled: Bool {
		getItemIdentifiersToDeleteFromWorkingSetCallsCount > 0
	}

	var getItemIdentifiersToDeleteFromWorkingSetReturnValue: [NSFileProviderItemIdentifier]!
	var getItemIdentifiersToDeleteFromWorkingSetClosure: (() -> [NSFileProviderItemIdentifier])?

	func getItemIdentifiersToDeleteFromWorkingSet() -> [NSFileProviderItemIdentifier] {
		getItemIdentifiersToDeleteFromWorkingSetCallsCount += 1
		return getItemIdentifiersToDeleteFromWorkingSetClosure.map({ $0() }) ?? getItemIdentifiersToDeleteFromWorkingSetReturnValue
	}

	// MARK: - popUpdateWorkingSetItems

	var popUpdateWorkingSetItemsCallsCount = 0
	var popUpdateWorkingSetItemsCalled: Bool {
		popUpdateWorkingSetItemsCallsCount > 0
	}

	var popUpdateWorkingSetItemsReturnValue: [NSFileProviderItem]!
	var popUpdateWorkingSetItemsClosure: (() -> [NSFileProviderItem])?

	func popUpdateWorkingSetItems() -> [NSFileProviderItem] {
		popUpdateWorkingSetItemsCallsCount += 1
		return popUpdateWorkingSetItemsClosure.map({ $0() }) ?? popUpdateWorkingSetItemsReturnValue
	}

	// MARK: - containerChanges

	var containerChangesForSinceListingAnchorLimitCallsCount = 0
	var containerChangesForSinceListingAnchorLimitCalled: Bool {
		containerChangesForSinceListingAnchorLimitCallsCount > 0
	}

	var containerChangesForSinceListingAnchorLimitReceivedArguments: (containerIdentifier: NSFileProviderItemIdentifier, anchorData: Data, listingAnchor: Data?, limit: Int?)?
	var containerChangesForSinceListingAnchorLimitReceivedInvocations: [(containerIdentifier: NSFileProviderItemIdentifier, anchorData: Data, listingAnchor: Data?, limit: Int?)] = []
	var containerChangesForSinceListingAnchorLimitReturnValue: ContainerChanges!
	var containerChangesForSinceListingAnchorLimitClosure: ((NSFileProviderItemIdentifier, Data, Data?, Int?) -> ContainerChanges)?

	func containerChanges(for containerIdentifier: NSFileProviderItemIdentifier, since anchorData: Data, listingAnchor: Data?, limit: Int?) -> ContainerChanges {
		containerChangesForSinceListingAnchorLimitCallsCount += 1
		containerChangesForSinceListingAnchorLimitReceivedArguments = (containerIdentifier: containerIdentifier, anchorData: anchorData, listingAnchor: listingAnchor, limit: limit)
		containerChangesForSinceListingAnchorLimitReceivedInvocations.append((containerIdentifier: containerIdentifier, anchorData: anchorData, listingAnchor: listingAnchor, limit: limit))
		return containerChangesForSinceListingAnchorLimitClosure.map({ $0(containerIdentifier, anchorData, listingAnchor, limit) }) ?? containerChangesForSinceListingAnchorLimitReturnValue
	}

	// MARK: - anchor

	var anchorContinuingAtReturnValue: Data?
	var anchorContinuingAtClosure: ((Data, Int?) -> Data?)?

	func anchor(_ base: Data, continuingAt nextPage: Int?) -> Data? {
		return anchorContinuingAtClosure.map({ $0(base, nextPage) }) ?? anchorContinuingAtReturnValue
	}

	// MARK: - isCurrent

	var isCurrentReturnValue: Bool!
	var isCurrentClosure: ((Data) -> Bool)?

	func isCurrent(_ anchor: Data) -> Bool {
		return isCurrentClosure.map({ $0(anchor) }) ?? isCurrentReturnValue
	}

	// MARK: - keepPageToken

	var keepPageTokenReceivedInvocations: [String] = []
	var keepPageTokenReturnValue: Int!
	var keepPageTokenClosure: ((String) -> Int)?

	func keepPageToken(_ pageToken: String) -> Int {
		keepPageTokenReceivedInvocations.append(pageToken)
		return keepPageTokenClosure.map({ $0(pageToken) }) ?? keepPageTokenReturnValue
	}

	// MARK: - pageToken

	var pageTokenForReturnValue: String?
	var pageTokenForClosure: ((Int) -> String?)?

	func pageToken(for number: Int) -> String? {
		return pageTokenForClosure.map({ $0(number) }) ?? pageTokenForReturnValue
	}

	// MARK: - listingMayBeIncomplete

	var listingMayBeIncompleteOfReceivedInvocations: [NSFileProviderItemIdentifier] = []
	var listingMayBeIncompleteOfClosure: ((NSFileProviderItemIdentifier) -> Void)?

	func listingMayBeIncomplete(of containerIdentifier: NSFileProviderItemIdentifier) {
		listingMayBeIncompleteOfReceivedInvocations.append(containerIdentifier)
		listingMayBeIncompleteOfClosure?(containerIdentifier)
	}

	// MARK: - expireContainerChanges

	var expireContainerChangesCallsCount = 0
	var expireContainerChangesCalled: Bool {
		expireContainerChangesCallsCount > 0
	}

	var expireContainerChangesClosure: (() -> Void)?

	func expireContainerChanges() {
		expireContainerChangesCallsCount += 1
		expireContainerChangesClosure?()
	}

	// MARK: - trackListing

	var trackListingOfCallsCount = 0
	var trackListingOfCalled: Bool {
		trackListingOfCallsCount > 0
	}

	var trackListingOfReceivedContainerIdentifier: NSFileProviderItemIdentifier?
	var trackListingOfReceivedInvocations: [NSFileProviderItemIdentifier] = []
	var trackListingOfClosure: ((NSFileProviderItemIdentifier) -> Void)?

	func trackListing(of containerIdentifier: NSFileProviderItemIdentifier) {
		trackListingOfCallsCount += 1
		trackListingOfReceivedContainerIdentifier = containerIdentifier
		trackListingOfReceivedInvocations.append(containerIdentifier)
		trackListingOfClosure?(containerIdentifier)
	}

	// MARK: - relistTrackedContainers

	var relistTrackedContainersCallsCount = 0
	var relistTrackedContainersCalled: Bool {
		relistTrackedContainersCallsCount > 0
	}

	var relistTrackedContainersClosure: (() -> Void)?

	func relistTrackedContainers() {
		relistTrackedContainersCallsCount += 1
		relistTrackedContainersClosure?()
	}

	// MARK: - signalUpdate

	var signalUpdateForCallsCount = 0
	var signalUpdateForCalled: Bool {
		signalUpdateForCallsCount > 0
	}

	var signalUpdateForReceivedItem: NSFileProviderItem?
	var signalUpdateForReceivedInvocations: [NSFileProviderItem] = []
	var signalUpdateForClosure: ((NSFileProviderItem) -> Void)?

	func signalUpdate(for item: NSFileProviderItem) {
		signalUpdateForCallsCount += 1
		signalUpdateForReceivedItem = item
		signalUpdateForReceivedInvocations.append(item)
		signalUpdateForClosure?(item)
	}

	// MARK: - signalUpdate alsoNotifying

	var signalUpdateForAlsoNotifyingCallsCount = 0
	var signalUpdateForAlsoNotifyingCalled: Bool {
		signalUpdateForAlsoNotifyingCallsCount > 0
	}

	var signalUpdateForAlsoNotifyingReceivedArguments: (item: NSFileProviderItem, extraContainers: [NSFileProviderItemIdentifier])?
	var signalUpdateForAlsoNotifyingReceivedInvocations: [(item: NSFileProviderItem, extraContainers: [NSFileProviderItemIdentifier])] = []
	var signalUpdateForAlsoNotifyingClosure: ((NSFileProviderItem, [NSFileProviderItemIdentifier]) -> Void)?

	func signalUpdate(for item: NSFileProviderItem, alsoNotifying extraContainers: [NSFileProviderItemIdentifier]) {
		signalUpdateForAlsoNotifyingCallsCount += 1
		signalUpdateForAlsoNotifyingReceivedArguments = (item: item, extraContainers: extraContainers)
		signalUpdateForAlsoNotifyingReceivedInvocations.append((item: item, extraContainers: extraContainers))
		signalUpdateForAlsoNotifyingClosure?(item, extraContainers)
	}

	// MARK: - requestRelist

	var requestRelistOfCallsCount = 0
	var requestRelistOfCalled: Bool {
		requestRelistOfCallsCount > 0
	}

	var requestRelistOfReceivedContainerIdentifiers: [NSFileProviderItemIdentifier]?
	var requestRelistOfReceivedInvocations: [[NSFileProviderItemIdentifier]] = []
	var requestRelistOfClosure: (([NSFileProviderItemIdentifier]) -> Void)?

	func requestRelist(of containerIdentifiers: [NSFileProviderItemIdentifier]) {
		requestRelistOfCallsCount += 1
		requestRelistOfReceivedContainerIdentifiers = containerIdentifiers
		requestRelistOfReceivedInvocations.append(containerIdentifiers)
		requestRelistOfClosure?(containerIdentifiers)
	}

	// MARK: - forgetItems

	var forgetItemsWithIdentifiersCallsCount = 0
	var forgetItemsWithIdentifiersCalled: Bool {
		forgetItemsWithIdentifiersCallsCount > 0
	}

	var forgetItemsWithIdentifiersReceivedIdentifiers: [NSFileProviderItemIdentifier]?
	var forgetItemsWithIdentifiersReceivedInvocations: [[NSFileProviderItemIdentifier]] = []
	var forgetItemsWithIdentifiersClosure: (([NSFileProviderItemIdentifier]) -> Void)?

	func forgetItems(withIdentifiers identifiers: [NSFileProviderItemIdentifier]) {
		forgetItemsWithIdentifiersCallsCount += 1
		forgetItemsWithIdentifiersReceivedIdentifiers = identifiers
		forgetItemsWithIdentifiersReceivedInvocations.append(identifiers)
		forgetItemsWithIdentifiersClosure?(identifiers)
	}

	// MARK: - removeItemFromWorkingSet

	var removeItemFromWorkingSetWithCallsCount = 0
	var removeItemFromWorkingSetWithCalled: Bool {
		removeItemFromWorkingSetWithCallsCount > 0
	}

	var removeItemFromWorkingSetWithReceivedIdentifier: NSFileProviderItemIdentifier?
	var removeItemFromWorkingSetWithReceivedInvocations: [NSFileProviderItemIdentifier] = []
	var removeItemFromWorkingSetWithClosure: ((NSFileProviderItemIdentifier) -> Void)?

	func removeItemFromWorkingSet(with identifier: NSFileProviderItemIdentifier) {
		removeItemFromWorkingSetWithCallsCount += 1
		removeItemFromWorkingSetWithReceivedIdentifier = identifier
		removeItemFromWorkingSetWithReceivedInvocations.append(identifier)
		removeItemFromWorkingSetWithClosure?(identifier)
	}

	// MARK: - removeItemsFromWorkingSet

	var removeItemsFromWorkingSetWithCallsCount = 0
	var removeItemsFromWorkingSetWithCalled: Bool {
		removeItemsFromWorkingSetWithCallsCount > 0
	}

	var removeItemsFromWorkingSetWithReceivedIdentifiers: [NSFileProviderItemIdentifier]?
	var removeItemsFromWorkingSetWithReceivedInvocations: [[NSFileProviderItemIdentifier]] = []
	var removeItemsFromWorkingSetWithClosure: (([NSFileProviderItemIdentifier]) -> Void)?

	func removeItemsFromWorkingSet(with identifiers: [NSFileProviderItemIdentifier]) {
		removeItemsFromWorkingSetWithCallsCount += 1
		removeItemsFromWorkingSetWithReceivedIdentifiers = identifiers
		removeItemsFromWorkingSetWithReceivedInvocations.append(identifiers)
		removeItemsFromWorkingSetWithClosure?(identifiers)
	}

	// MARK: - refreshWorkingSet

	var refreshWorkingSetCallsCount = 0
	var refreshWorkingSetCalled: Bool {
		refreshWorkingSetCallsCount > 0
	}

	var refreshWorkingSetClosure: (() -> Void)?

	func refreshWorkingSet() {
		refreshWorkingSetCallsCount += 1
		refreshWorkingSetClosure?()
	}

	// MARK: - updateWorkingSetItems

	var updateWorkingSetItemsCallsCount = 0
	var updateWorkingSetItemsCalled: Bool {
		updateWorkingSetItemsCallsCount > 0
	}

	var updateWorkingSetItemsReceivedItems: [NSFileProviderItem]?
	var updateWorkingSetItemsReceivedInvocations: [[NSFileProviderItem]] = []
	var updateWorkingSetItemsClosure: (([NSFileProviderItem]) -> Void)?

	func updateWorkingSetItems(_ items: [NSFileProviderItem]) {
		updateWorkingSetItemsCallsCount += 1
		updateWorkingSetItemsReceivedItems = items
		updateWorkingSetItemsReceivedInvocations.append(items)
		updateWorkingSetItemsClosure?(items)
	}
}

// swiftlint:enable all
