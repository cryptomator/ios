//
//  EntitlementSource.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import StoreKit

nonisolated struct Entitlement: Equatable, Sendable {
	let productIdentifier: ProductIdentifier
	let originalPurchaseDate: Date

	/**
	 Maps the fields of one transaction from `Transaction.currentEntitlements`.

	 A transaction that failed verification maps to `.unverified` whatever product ID it reports, since an unverified payload cannot be trusted to rule itself out. `ownershipType` is deliberately not an input, since a purchase shared through Family Sharing unlocks the app too. Neither is `expirationDate`: `currentEntitlements` lists a subscription only while it is active or in its grace period, and in grace `expirationDate` can lie in the past.
	 */
	static func map(productID: String, isVerified: Bool, revocationDate: Date?, originalPurchaseDate: Date) -> EntitlementMapping {
		guard isVerified else {
			return .unverified
		}
		guard let productIdentifier = ProductIdentifier(rawValue: productID), revocationDate == nil else {
			return .ignored
		}
		return .entitlement(Entitlement(productIdentifier: productIdentifier, originalPurchaseDate: originalPurchaseDate))
	}
}

nonisolated enum EntitlementMapping: Equatable, Sendable {
	case entitlement(Entitlement)
	case ignored
	case unverified
}

nonisolated struct EntitlementScan: Equatable, Sendable {
	let entitlements: [Entitlement]
	/// False when any transaction failed verification or the scan was cancelled, so an absent grant proves nothing.
	let isComplete: Bool
}

protocol EntitlementSource {
	func currentEntitlements() async -> EntitlementScan
	func sync() async throws
	func transactionUpdates() -> AsyncStream<Void>
}

struct StoreKitEntitlementSource: EntitlementSource {
	func currentEntitlements() async -> EntitlementScan {
		var entitlements = [Entitlement]()
		var isComplete = true
		for await result in Transaction.currentEntitlements {
			let transaction = result.unsafePayloadValue
			let isVerified: Bool
			if case .verified = result {
				isVerified = true
			} else {
				isVerified = false
			}
			switch Entitlement.map(productID: transaction.productID, isVerified: isVerified, revocationDate: transaction.revocationDate, originalPurchaseDate: transaction.originalPurchaseDate) {
			case let .entitlement(entitlement):
				entitlements.append(entitlement)
			case .ignored:
				break
			case .unverified:
				isComplete = false
			}
		}
		if Task.isCancelled {
			isComplete = false
		}
		return EntitlementScan(entitlements: entitlements, isComplete: isComplete)
	}

	func sync() async throws {
		try await AppStore.sync()
	}

	func transactionUpdates() -> AsyncStream<Void> {
		return AsyncStream { continuation in
			let task = Task {
				for await _ in Transaction.updates {
					continuation.yield()
				}
				continuation.finish()
			}
			continuation.onTermination = { _ in
				task.cancel()
			}
		}
	}
}
