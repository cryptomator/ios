//
//  EntitlementMappingTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import StoreKit
import XCTest
@testable import Cryptomator

class EntitlementMappingTests: XCTestCase {
	private let now = Date(timeIntervalSince1970: 1_800_000_000)
	private let purchaseDate = Date(timeIntervalSince1970: 1_700_000_000)
	private let originalPurchaseDate = Date(timeIntervalSince1970: 1_600_000_000)
	private var past: Date {
		return now.addingTimeInterval(-1)
	}

	private var entitled: ProductState {
		return .entitled(purchaseDate: purchaseDate, originalPurchaseDate: originalPurchaseDate)
	}

	// MARK: Current Entitlements

	func testVerifiedCurrentEntitlementIsEntitled() async {
		await assertState(entitled, currentEntitlements: [transaction()])
	}

	func testCurrentEntitlementPastItsExpirationDateIsEntitled() async {
		await assertState(entitled, currentEntitlements: [transaction(expirationDate: past)])
	}

	func testUnverifiedCurrentEntitlementIsUnverified() async {
		await assertState(.unverified("invalidSignature"), currentEntitlements: [transaction(verificationError: "invalidSignature")])
	}

	func testVerifiedCurrentEntitlementBesideUnverifiedOneIsEntitled() async {
		await assertState(entitled, currentEntitlements: [transaction(verificationError: "invalidSignature"), transaction()])
	}

	func testNewestOfSeveralCurrentEntitlementsCounts() async {
		let newerPurchaseDate = purchaseDate.addingTimeInterval(1)
		let state = await judge(currentEntitlements: [transaction(purchaseDate: newerPurchaseDate), transaction()])
		XCTAssertEqual(newerPurchaseDate, state.purchaseDate)
	}

	func testUnverifiedCurrentEntitlementBesideRevokedLatestTransactionIsUnverified() async {
		await assertState(.unverified("invalidSignature"), currentEntitlements: [transaction(verificationError: "invalidSignature")], latestTransaction: transaction(revocationDate: past))
	}

	func testRevokedCurrentEntitlementLeavesDecisionToLatestTransaction() async {
		await assertState(.revoked(past), currentEntitlements: [transaction(revocationDate: purchaseDate)], latestTransaction: transaction(revocationDate: past))
	}

	// MARK: Latest Transaction

	func testProductWithoutAnyTransactionIsNotListed() async {
		await assertState(.notListed)
	}

	func testVerifiedLatestTransactionHiddenFromCurrentEntitlementsIsEntitled() async {
		await assertState(entitled, latestTransaction: transaction())
		await assertState(entitled, latestTransaction: transaction(expirationDate: now.addingTimeInterval(1)))
	}

	func testUnverifiedLatestTransactionIsUnverified() async {
		await assertState(.unverified("invalidSignature"), latestTransaction: transaction(verificationError: "invalidSignature", revocationDate: past))
	}

	func testRevokedLatestTransactionIsRevoked() async {
		await assertState(.revoked(past), latestTransaction: transaction(revocationDate: past))
		await assertState(.revoked(past), latestTransaction: transaction(revocationDate: past, expirationDate: past))
	}

	// MARK: Subscription Status

	func testSubscriptionPastItsDateFollowsRenewalState() async {
		let expectedStates: [(Product.SubscriptionInfo.RenewalState, ProductState)] = [
			(.subscribed, entitled),
			(.inGracePeriod, entitled),
			(.expired, .expired),
			(.revoked, .expired),
			(.inBillingRetryPeriod, .expired),
			(Product.SubscriptionInfo.RenewalState(rawValue: 4711), .unverified("unknownRenewalState"))
		]
		for (renewalState, expectedState) in expectedStates {
			let state = await judge(latestTransaction: transaction(expirationDate: past, subscriptionStatus: ListedSubscriptionStatus(verificationError: nil, renewalState: renewalState)))
			XCTAssertEqual(expectedState, state, "\(renewalState)")
		}
	}

	func testSubscriptionPastItsDateWithoutStatusIsUnverified() async {
		await assertState(.unverified("missingSubscriptionStatus"), latestTransaction: transaction(expirationDate: past))
	}

	func testSubscriptionPastItsDateWithUnverifiedStatusIsUnverified() async {
		let subscriptionStatus = ListedSubscriptionStatus(verificationError: "invalidSignature", renewalState: .expired)
		await assertState(.unverified("invalidSignature"), latestTransaction: transaction(expirationDate: past, subscriptionStatus: subscriptionStatus))
	}

	// MARK: Scan

	func testSummaryNamesTheStateOfEveryProductWithoutDates() {
		let scan = EntitlementScan(states: [
			.fullVersion: .unverified("invalidDeviceVerification"),
			.thirtyDayTrial: entitled,
			.paidUpgrade: .revoked(past),
			.yearlySubscription: .expired
		])
		XCTAssertEqual("org.cryptomator.ios.iap.full_version: unverified (invalidDeviceVerification), org.cryptomator.ios.iap.30_day_trial: entitled, org.cryptomator.ios.iap.paid_upgrade: revoked, org.cryptomator.ios.iap.free_upgrade: notListed, org.cryptomator.ios.iap.yearly_sub: expired", scan.summary)
	}

	// MARK: - Internal

	private func judge(currentEntitlements: [ListedTransaction] = [], latestTransaction: ListedTransaction? = nil) async -> ProductState {
		return await ProductState.judge(currentEntitlements: currentEntitlements, latestTransaction: { latestTransaction }, now: { now })
	}

	private func assertState(_ expectedState: ProductState, currentEntitlements: [ListedTransaction] = [], latestTransaction: ListedTransaction? = nil, file: StaticString = #filePath, line: UInt = #line) async {
		let state = await judge(currentEntitlements: currentEntitlements, latestTransaction: latestTransaction)
		XCTAssertEqual(expectedState, state, file: file, line: line)
	}

	private func transaction(verificationError: String? = nil, purchaseDate: Date? = nil, revocationDate: Date? = nil, expirationDate: Date? = nil, subscriptionStatus: ListedSubscriptionStatus? = nil) -> ListedTransaction {
		return ListedTransaction(verificationError: verificationError, purchaseDate: purchaseDate ?? self.purchaseDate, originalPurchaseDate: originalPurchaseDate, revocationDate: revocationDate, expirationDate: expirationDate, subscriptionStatus: { subscriptionStatus })
	}
}
