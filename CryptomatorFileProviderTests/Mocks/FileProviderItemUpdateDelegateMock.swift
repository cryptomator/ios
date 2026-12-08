//
//  FileProviderItemUpdateDelegateMock.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 19.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation
@testable import CryptomatorFileProvider

/// @unchecked Sendable: test double, never touched concurrently
final class FileProviderItemUpdateDelegateMock: FileProviderItemUpdateDelegate, @unchecked Sendable {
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
