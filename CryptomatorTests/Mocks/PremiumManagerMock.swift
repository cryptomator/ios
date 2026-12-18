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
	// MARK: - refreshStatus

	var refreshStatusCallsCount = 0
	var refreshStatusCalled: Bool {
		refreshStatusCallsCount > 0
	}

	var refreshStatusClosure: (() async -> Void)?

	func refreshStatus() async {
		refreshStatusCallsCount += 1
		await refreshStatusClosure?()
	}

	// MARK: - restoreFromAppStore

	var restoreFromAppStoreThrowableError: Error?
	var restoreFromAppStoreCallsCount = 0
	var restoreFromAppStoreCalled: Bool {
		restoreFromAppStoreCallsCount > 0
	}

	var restoreFromAppStoreReturnValue: RestoreTransactionsResult!

	func restoreFromAppStore() async throws -> RestoreTransactionsResult {
		if let error = restoreFromAppStoreThrowableError {
			throw error
		}
		restoreFromAppStoreCallsCount += 1
		return restoreFromAppStoreReturnValue
	}

	// MARK: - trialExpirationDate

	var trialExpirationDateForCallsCount = 0
	var trialExpirationDateForCalled: Bool {
		trialExpirationDateForCallsCount > 0
	}

	var trialExpirationDateForReceivedPurchaseDate: Date?
	var trialExpirationDateForReceivedInvocations: [Date] = []
	var trialExpirationDateForReturnValue: Date?
	var trialExpirationDateForClosure: ((Date) -> Date?)?

	func trialExpirationDate(for purchaseDate: Date) -> Date? {
		trialExpirationDateForCallsCount += 1
		trialExpirationDateForReceivedPurchaseDate = purchaseDate
		trialExpirationDateForReceivedInvocations.append(purchaseDate)
		return trialExpirationDateForClosure.map({ $0(purchaseDate) }) ?? trialExpirationDateForReturnValue
	}
}
