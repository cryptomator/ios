//
//  EntitlementSource.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
import StoreKit

nonisolated enum ProductState: Equatable, Sendable {
	case entitled(purchaseDate: Date, originalPurchaseDate: Date)
	case revoked(Date)
	case expired
	/// Proves neither a purchase nor its end. Holds the name of the reason, usually a verification error.
	case unverified(String)
	/// Doesn't prove that the product isn't owned: iOS can list nothing without an error, for example while nobody is signed in to the App Store.
	case notListed

	/**
	 `Transaction.currentEntitlements` lists a subscription only while it is active or in its grace period, and in grace `expirationDate` can lie in the past. Apple documents that it leaves out refunded products too, so the latest transaction has to show a refund or an end.

	 `ownershipType` is deliberately not an input, since a purchase shared through Family Sharing unlocks the app too.
	 */
	static func judge(currentEntitlements: [ListedTransaction], latestTransaction: () async -> ListedTransaction?, now: () -> Date) async -> ProductState {
		let validEntitlements = currentEntitlements.filter { $0.verificationError == nil && $0.revocationDate == nil }
		if let entitlement = validEntitlements.max(by: { $0.purchaseDate < $1.purchaseDate }) {
			return .entitled(purchaseDate: entitlement.purchaseDate, originalPurchaseDate: entitlement.originalPurchaseDate)
		}
		if let verificationError = currentEntitlements.lazy.compactMap(\.verificationError).first {
			return .unverified(verificationError)
		}
		guard let latestTransaction = await latestTransaction() else {
			return .notListed
		}
		if let verificationError = latestTransaction.verificationError {
			return .unverified(verificationError)
		}
		if let revocationDate = latestTransaction.revocationDate {
			return .revoked(revocationDate)
		}
		if let expirationDate = latestTransaction.expirationDate, expirationDate <= now(), let endedOrUnknown = await judgeEnd(latestTransaction.subscriptionStatus()) {
			return endedOrUnknown
		}
		return .entitled(purchaseDate: latestTransaction.purchaseDate, originalPurchaseDate: latestTransaction.originalPurchaseDate)
	}

	private static func judgeEnd(_ subscriptionStatus: ListedSubscriptionStatus?) -> ProductState? {
		guard let subscriptionStatus else {
			return .unverified("missingSubscriptionStatus")
		}
		if let verificationError = subscriptionStatus.verificationError {
			return .unverified(verificationError)
		}
		switch subscriptionStatus.renewalState {
		case .subscribed, .inGracePeriod:
			return nil
		case .expired, .revoked, .inBillingRetryPeriod:
			return .expired
		default:
			return .unverified("unknownRenewalState")
		}
	}

	var isEntitled: Bool {
		return purchaseDate != nil
	}

	var isUnverified: Bool {
		if case .unverified = self {
			return true
		}
		return false
	}

	var purchaseDate: Date? {
		if case let .entitled(purchaseDate, _) = self {
			return purchaseDate
		}
		return nil
	}

	var revocationDate: Date? {
		if case let .revoked(revocationDate) = self {
			return revocationDate
		}
		return nil
	}

	fileprivate var name: String {
		switch self {
		case .entitled:
			return "entitled"
		case .revoked:
			return "revoked"
		case .expired:
			return "expired"
		case let .unverified(reason):
			return "unverified (\(reason))"
		case .notListed:
			return "notListed"
		}
	}
}

nonisolated struct ListedTransaction: Sendable {
	let verificationError: String?
	let purchaseDate: Date
	let originalPurchaseDate: Date
	let revocationDate: Date?
	let expirationDate: Date?
	let subscriptionStatus: @Sendable () async -> ListedSubscriptionStatus?
}

nonisolated struct ListedSubscriptionStatus: Equatable, Sendable {
	let verificationError: String?
	let renewalState: Product.SubscriptionInfo.RenewalState
}

nonisolated struct EntitlementScan: Equatable, Sendable {
	let states: [ProductIdentifier: ProductState]

	var showsFullVersion: Bool {
		return ProductIdentifier.lifetimeProducts.union([.yearlySubscription]).contains { state(of: $0).isEntitled }
	}

	var hasUnverifiedProduct: Bool {
		return states.values.contains(where: \.isUnverified)
	}

	/// Safe to log: holds product IDs and names of states and errors only.
	var summary: String {
		return ProductIdentifier.allCases.map { "\($0.rawValue): \(state(of: $0).name)" }.joined(separator: ", ")
	}

	func state(of productIdentifier: ProductIdentifier) -> ProductState {
		return states[productIdentifier] ?? .notListed
	}
}

nonisolated struct VerifiedPurchase: Equatable, Sendable {
	let productIdentifier: ProductIdentifier
	/// For the trial, the date of the original purchase.
	let purchaseDate: Date
}

protocol EntitlementSource {
	func currentEntitlements() async -> EntitlementScan
	func sync() async throws
	/// Yields `nil` for an update that doesn't show a valid purchase, such as a refund.
	func transactionUpdates() -> AsyncStream<VerifiedPurchase?>
}

struct StoreKitEntitlementSource: EntitlementSource {
	func currentEntitlements() async -> EntitlementScan {
		var currentEntitlements = [String: [ListedTransaction]]()
		for await result in Transaction.currentEntitlements {
			currentEntitlements[result.unsafePayloadValue.productID, default: []].append(ListedTransaction(result))
		}
		var states = [ProductIdentifier: ProductState]()
		for productIdentifier in ProductIdentifier.allCases {
			states[productIdentifier] = await ProductState.judge(currentEntitlements: currentEntitlements[productIdentifier.rawValue] ?? [], latestTransaction: {
				await Transaction.latest(for: productIdentifier.rawValue).map { ListedTransaction($0) }
			}, now: Date.init)
		}
		return EntitlementScan(states: states)
	}

	func sync() async throws {
		try await AppStore.sync()
	}

	func transactionUpdates() -> AsyncStream<VerifiedPurchase?> {
		return AsyncStream { continuation in
			let task = Task {
				for await result in Transaction.updates {
					await continuation.yield(StoreKitEntitlementSource.purchase(in: result))
				}
				continuation.finish()
			}
			continuation.onTermination = { _ in
				task.cancel()
			}
		}
	}

	private static func purchase(in update: VerificationResult<Transaction>) async -> VerifiedPurchase? {
		guard let productIdentifier = ProductIdentifier(rawValue: update.unsafePayloadValue.productID),
		      case let .entitled(purchaseDate, originalPurchaseDate) = await ProductState.judge(currentEntitlements: [], latestTransaction: { ListedTransaction(update) }, now: Date.init) else {
			return nil
		}
		return VerifiedPurchase(productIdentifier: productIdentifier, purchaseDate: productIdentifier == .thirtyDayTrial ? originalPurchaseDate : purchaseDate)
	}
}

private nonisolated extension ListedTransaction {
	init(_ result: VerificationResult<Transaction>) {
		let transaction = result.unsafePayloadValue
		self.init(verificationError: result.verificationErrorName, purchaseDate: transaction.purchaseDate, originalPurchaseDate: transaction.originalPurchaseDate, revocationDate: transaction.revocationDate, expirationDate: transaction.expirationDate, subscriptionStatus: {
			await transaction.subscriptionStatus.map { ListedSubscriptionStatus($0) }
		})
	}
}

private nonisolated extension ListedSubscriptionStatus {
	init(_ status: Product.SubscriptionInfo.Status) {
		self.init(verificationError: status.transaction.verificationErrorName ?? status.renewalInfo.verificationErrorName, renewalState: status.state)
	}
}

private nonisolated extension VerificationResult {
	var verificationErrorName: String? {
		guard case let .unverified(_, error) = self else {
			return nil
		}
		return String(describing: error)
	}
}
