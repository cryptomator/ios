//
//  PremiumManagerMock.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 21.02.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Foundation
@testable import Cryptomator

@MainActor
final class PremiumManagerTypeMock: PremiumManagerType {
	// MARK: - restoreResult

	var restoreResult = RestoreTransactionsResult.noRestorablePurchases

	// MARK: - refreshStatus

	var refreshStatusCallsCount = 0
	var refreshStatusCalled: Bool {
		refreshStatusCallsCount > 0
	}

	/// One scan per call, in call order; the last one repeats.
	var refreshStatusScans: [EntitlementScan] = [EntitlementScan(states: [:])]
	var refreshStatusClosure: (() async -> Void)?

	@discardableResult
	func refreshStatus() async -> EntitlementScan {
		let callIndex = refreshStatusCallsCount
		refreshStatusCallsCount += 1
		await refreshStatusClosure?()
		return refreshStatusScans[min(callIndex, refreshStatusScans.count - 1)]
	}

	// MARK: - syncWithAppStore

	var syncWithAppStoreThrowableError: Error?
	var syncWithAppStoreCallsCount = 0
	var syncWithAppStoreCalled: Bool {
		syncWithAppStoreCallsCount > 0
	}

	var syncWithAppStoreClosure: (() async -> Void)?

	func syncWithAppStore() async throws {
		if let error = syncWithAppStoreThrowableError {
			throw error
		}
		syncWithAppStoreCallsCount += 1
		await syncWithAppStoreClosure?()
	}

	// MARK: - grant

	var grantPurchasedAtCallsCount = 0
	var grantPurchasedAtCalled: Bool {
		grantPurchasedAtCallsCount > 0
	}

	var grantPurchasedAtReceivedArguments: (productIdentifier: ProductIdentifier, purchaseDate: Date)?
	var grantPurchasedAtReceivedInvocations: [(productIdentifier: ProductIdentifier, purchaseDate: Date)] = []
	var grantPurchasedAtClosure: ((ProductIdentifier, Date) -> Void)?

	func grant(_ productIdentifier: ProductIdentifier, purchasedAt purchaseDate: Date) {
		grantPurchasedAtCallsCount += 1
		grantPurchasedAtReceivedArguments = (productIdentifier: productIdentifier, purchaseDate: purchaseDate)
		grantPurchasedAtReceivedInvocations.append((productIdentifier: productIdentifier, purchaseDate: purchaseDate))
		grantPurchasedAtClosure?(productIdentifier, purchaseDate)
	}

	// MARK: - purchaseResult

	var purchaseResultForCallsCount = 0
	var purchaseResultForCalled: Bool {
		purchaseResultForCallsCount > 0
	}

	var purchaseResultForReceivedProductIdentifier: ProductIdentifier?
	var purchaseResultForReceivedInvocations: [ProductIdentifier] = []
	var purchaseResultForReturnValue = PurchaseTransaction.unknown

	func purchaseResult(for productIdentifier: ProductIdentifier) -> PurchaseTransaction {
		purchaseResultForCallsCount += 1
		purchaseResultForReceivedProductIdentifier = productIdentifier
		purchaseResultForReceivedInvocations.append(productIdentifier)
		return purchaseResultForReturnValue
	}
}
