//
//  EntitlementSourceMock.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation
@testable import Cryptomator

// swiftlint:disable all

@MainActor
final class EntitlementSourceMock: EntitlementSource {
	// MARK: - currentEntitlements

	var currentEntitlementsCallsCount = 0
	var currentEntitlementsCalled: Bool {
		currentEntitlementsCallsCount > 0
	}

	var currentEntitlementsFinishedCount = 0
	/// One scan per call, in call order; the last one repeats.
	var currentEntitlementsScans: [EntitlementScan] = [EntitlementScan(states: [:])]
	/// Keyed by the zero-based call index; the call waits for its gate before it returns.
	var currentEntitlementsGates: [Int: OneShotSignal<Void>] = [:]
	/// Receives the zero-based call index when a call starts.
	var currentEntitlementsClosure: ((Int) -> Void)?

	func currentEntitlements() async -> EntitlementScan {
		let callIndex = currentEntitlementsCallsCount
		currentEntitlementsCallsCount += 1
		currentEntitlementsClosure?(callIndex)
		if let gate = currentEntitlementsGates[callIndex] {
			try? await gate.value
		}
		currentEntitlementsFinishedCount += 1
		return currentEntitlementsScans[min(callIndex, currentEntitlementsScans.count - 1)]
	}

	// MARK: - sync

	var syncThrowableError: Error?
	var syncCallsCount = 0
	var syncCalled: Bool {
		syncCallsCount > 0
	}

	func sync() async throws {
		if let error = syncThrowableError {
			throw error
		}
		syncCallsCount += 1
	}

	// MARK: - transactionUpdates

	var transactionUpdatesCallsCount = 0
	let (transactionUpdatesStream, transactionUpdatesContinuation) = AsyncStream<VerifiedPurchase?>.makeStream()

	func transactionUpdates() -> AsyncStream<VerifiedPurchase?> {
		transactionUpdatesCallsCount += 1
		return transactionUpdatesStream
	}
}

// swiftlint:enable all
