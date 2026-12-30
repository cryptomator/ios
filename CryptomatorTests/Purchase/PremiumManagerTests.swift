//
//  PremiumManagerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class PremiumManagerTests: XCTestCase {
	private var settings: CryptomatorSettingsMock!
	private var source: EntitlementSourceMock!
	private var manager: PremiumManager!
	private var currentDate = Date(timeIntervalSince1970: 1_800_000_000)
	private let hour: TimeInterval = 60 * 60
	private let day: TimeInterval = 24 * 60 * 60

	override func setUp() async throws {
		try await super.setUp()
		settings = CryptomatorSettingsMock()
		source = EntitlementSourceMock()
		manager = PremiumManager(cryptomatorSettings: settings, entitlementSource: source, now: { [unowned self] in self.currentDate })
	}

	func testInitPerformsNoScan() {
		XCTAssertEqual(0, source.currentEntitlementsCallsCount)
		XCTAssertFalse(manager.hasRefreshedSinceLaunch)
	}

	// MARK: Mapping to Settings

	func testLifetimeProductsUnlockFullVersion() async {
		for productIdentifier in [ProductIdentifier.fullVersion, .paidUpgrade, .freeUpgrade] {
			settings = CryptomatorSettingsMock()
			source.currentEntitlementsScans = [scan([productIdentifier: entitled()])]
			manager = PremiumManager(cryptomatorSettings: settings, entitlementSource: source, now: { [unowned self] in self.currentDate })
			await manager.refreshStatus()
			XCTAssertTrue(settings.fullVersionUnlocked, "\(productIdentifier)")
			XCTAssertFalse(settings.hasRunningSubscription, "\(productIdentifier)")
			XCTAssertNil(settings.trialExpirationDate, "\(productIdentifier)")
		}
	}

	func testYearlySubscriptionSetsRunningSubscription() async {
		source.currentEntitlementsScans = [scan([.yearlySubscription: entitled()])]
		await manager.refreshStatus()
		XCTAssertTrue(settings.hasRunningSubscription)
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	func testVerifiedLifetimeUnlocksBesideUnverifiedProduct() async {
		source.currentEntitlementsScans = [scan([.fullVersion: entitled(), .paidUpgrade: .unverified("invalidSignature")])]
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	// MARK: Trial

	func testTrialExpirationDateIsOriginalPurchaseDatePlusThirtyDays() async throws {
		let originalPurchaseDate = currentDate.addingTimeInterval(-5 * day)
		for storedExpirationDate in [nil, currentDate + 365 * day, Date(timeIntervalSinceReferenceDate: .nan)] {
			settings.trialExpirationDate = storedExpirationDate
			await refresh(with: [.thirtyDayTrial: .entitled(purchaseDate: currentDate, originalPurchaseDate: originalPurchaseDate)])
			XCTAssertEqual(try trialExpirationDate(for: originalPurchaseDate), settings.trialExpirationDate, "\(String(describing: storedExpirationDate))")
		}
	}

	func testRestoredTrialWithNewOriginalPurchaseDateIsNotRenewed() async {
		for storedExpirationDate in [currentDate - day, currentDate + day] {
			settings.trialExpirationDate = storedExpirationDate
			await refresh(with: [.thirtyDayTrial: entitled()])
			XCTAssertEqual(storedExpirationDate, settings.trialExpirationDate)
		}
	}

	func testTrialStaysWhateverElseIsListed() async {
		let trialExpirationDate = currentDate.addingTimeInterval(day)
		settings.trialExpirationDate = trialExpirationDate
		for state in [ProductState.notListed, .unverified("invalidSignature"), .revoked(currentDate)] {
			for _ in 0 ..< 2 {
				await refresh(with: [.thirtyDayTrial: state])
				XCTAssertEqual(trialExpirationDate, settings.trialExpirationDate, "\(state)")
				currentDate += 365 * day
			}
		}
	}

	// MARK: Lifetime Removal

	func testLifetimeStaysWhileNothingProvesARefund() async {
		settings.fullVersionUnlocked = true
		for state in [ProductState.notListed, .unverified("invalidSignature")] {
			for _ in 0 ..< 2 {
				await refresh(with: [.fullVersion: state, .thirtyDayTrial: entitled()])
				XCTAssertTrue(settings.fullVersionUnlocked, "\(state)")
				currentDate += 365 * day
			}
		}
	}

	func testRefundRemovesLifetimeAtOnce() async {
		manager.grant(.fullVersion, purchasedAt: currentDate)
		await refresh(with: [.fullVersion: .revoked(currentDate + hour)])
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	func testRefundOlderThanLastPurchaseKeepsLifetime() async {
		manager.grant(.fullVersion, purchasedAt: currentDate)
		await refresh(with: [.fullVersion: .revoked(currentDate - hour)])
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	func testRefundKeepsLifetimeWhileAnotherLifetimeProductIsEntitled() async {
		manager.grant(.paidUpgrade, purchasedAt: currentDate)
		await refresh(with: [.fullVersion: entitled(), .paidUpgrade: .revoked(currentDate + hour)])
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	func testRefundKeepsLifetimeWhileAnotherLifetimeProductIsUnverified() async {
		manager.grant(.paidUpgrade, purchasedAt: currentDate)
		await refresh(with: [.fullVersion: .unverified("invalidSignature"), .paidUpgrade: .revoked(currentDate + hour)])
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	func testUndatedLifetimeSurvivesOldRefundAndFallsToLaterOne() async {
		settings.fullVersionUnlocked = true
		let firstScan = currentDate
		await refresh(with: [.fullVersion: .revoked(firstScan - hour)])
		XCTAssertTrue(settings.fullVersionUnlocked)

		currentDate += day
		await refresh(with: [.fullVersion: .revoked(firstScan + hour)])
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	func testUndatedLifetimeSurvivesOldRefundAfterOutdatedScan() async {
		settings.fullVersionUnlocked = true
		await refresh(with: [.fullVersion: entitled(at: currentDate - 2 * hour)])
		await refresh(with: [.fullVersion: .revoked(currentDate - hour)])
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	func testUndatedLifetimeSurvivesOldRefundAfterOutdatedGrant() async {
		settings.fullVersionUnlocked = true
		manager.grant(.fullVersion, purchasedAt: currentDate - 2 * hour)
		await refresh(with: [.fullVersion: .revoked(currentDate - hour)])
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	func testUndatedLifetimeSurvivesOldRefundWhileClockIsBehind() async {
		let refundDate = currentDate + day
		for (newerRefund, olderRefund) in [(ProductIdentifier.fullVersion, ProductIdentifier.paidUpgrade), (.paidUpgrade, .fullVersion)] {
			settings.fullVersionUnlocked = true
			settings.lastLifetimePurchaseDate = nil
			await refresh(with: [newerRefund: .revoked(refundDate), olderRefund: .revoked(refundDate - hour)])
			XCTAssertTrue(settings.fullVersionUnlocked, "\(newerRefund)")
			XCTAssertEqual(refundDate, settings.lastLifetimePurchaseDate, "\(newerRefund)")
		}
	}

	func testPurchaseListedByScanOutlivesEarlierRefund() async {
		let firstPurchaseDate = currentDate
		manager.grant(.fullVersion, purchasedAt: firstPurchaseDate)
		await refresh(with: [.fullVersion: .revoked(firstPurchaseDate + hour)])
		XCTAssertFalse(settings.fullVersionUnlocked)

		await refresh(with: [.fullVersion: entitled(at: firstPurchaseDate + 2 * hour), .paidUpgrade: entitled(at: firstPurchaseDate)])
		XCTAssertEqual(firstPurchaseDate + 2 * hour, settings.lastLifetimePurchaseDate)

		await refresh(with: [.fullVersion: .revoked(firstPurchaseDate + hour)])
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	// MARK: Subscription Removal

	func testEndedSubscriptionIsRemovedAfterTwentyFourHours() async {
		for state in [ProductState.expired, .revoked(currentDate)] {
			settings.hasRunningSubscription = true
			let firstEnd = currentDate
			await refresh(with: [.yearlySubscription: state])
			XCTAssertTrue(settings.hasRunningSubscription, "\(state)")
			XCTAssertEqual(firstEnd, settings.subscriptionEndedSince, "\(state)")

			currentDate = firstEnd + 23 * hour
			await refresh(with: [.yearlySubscription: state])
			XCTAssertTrue(settings.hasRunningSubscription, "\(state)")
			XCTAssertEqual(firstEnd, settings.subscriptionEndedSince, "\(state)")

			currentDate = firstEnd + day
			await refresh(with: [.yearlySubscription: state])
			XCTAssertFalse(settings.hasRunningSubscription, "\(state)")
			XCTAssertNil(settings.subscriptionEndedSince, "\(state)")
		}
	}

	func testActiveSubscriptionCancelsPendingRemoval() async {
		settings.hasRunningSubscription = true
		let firstEnd = currentDate
		await refresh(with: [.yearlySubscription: .expired])

		currentDate = firstEnd + hour
		await refresh(with: [.yearlySubscription: entitled()])
		XCTAssertNil(settings.subscriptionEndedSince)

		currentDate = firstEnd + day
		await refresh(with: [.yearlySubscription: .expired])
		XCTAssertTrue(settings.hasRunningSubscription)
		XCTAssertEqual(currentDate, settings.subscriptionEndedSince)
	}

	func testUnknownSubscriptionNeitherStartsNorFinishesRemoval() async {
		for state in [ProductState.notListed, .unverified("invalidSignature")] {
			settings.hasRunningSubscription = true
			settings.subscriptionEndedSince = nil
			await refresh(with: [.yearlySubscription: state])
			XCTAssertNil(settings.subscriptionEndedSince, "\(state)")

			let firstEnd = currentDate
			await refresh(with: [.yearlySubscription: .expired])
			currentDate += 25 * hour
			await refresh(with: [.yearlySubscription: state])
			XCTAssertTrue(settings.hasRunningSubscription, "\(state)")
			XCTAssertEqual(firstEnd, settings.subscriptionEndedSince, "\(state)")
		}
	}

	func testFutureEndDateRestartsPendingRemoval() async {
		settings.hasRunningSubscription = true
		settings.subscriptionEndedSince = currentDate.addingTimeInterval(365 * day)
		let firstEnd = currentDate
		await refresh(with: [.yearlySubscription: .expired])
		XCTAssertTrue(settings.hasRunningSubscription)
		XCTAssertEqual(firstEnd, settings.subscriptionEndedSince)

		currentDate = firstEnd + day
		await refresh(with: [.yearlySubscription: .expired])
		XCTAssertFalse(settings.hasRunningSubscription)
	}

	func testNotANumberEndDateRestartsPendingRemoval() async {
		settings.hasRunningSubscription = true
		settings.subscriptionEndedSince = Date(timeIntervalSinceReferenceDate: .nan)
		await refresh(with: [.yearlySubscription: .expired])
		XCTAssertTrue(settings.hasRunningSubscription)
		XCTAssertEqual(currentDate, settings.subscriptionEndedSince)
	}

	// MARK: Grant

	func testGrantUnlocksEveryLifetimeProduct() {
		for productIdentifier in ProductIdentifier.lifetimeProducts {
			settings.fullVersionUnlocked = false
			settings.lastLifetimePurchaseDate = nil
			manager.grant(productIdentifier, purchasedAt: currentDate)
			XCTAssertTrue(settings.fullVersionUnlocked, "\(productIdentifier)")
			XCTAssertEqual(currentDate, settings.lastLifetimePurchaseDate, "\(productIdentifier)")
		}
	}

	func testGrantKeepsNewerLifetimePurchaseDate() {
		manager.grant(.fullVersion, purchasedAt: currentDate)
		manager.grant(.paidUpgrade, purchasedAt: currentDate - hour)
		XCTAssertEqual(currentDate, settings.lastLifetimePurchaseDate)
	}

	func testGrantSubscriptionCancelsPendingRemoval() {
		settings.subscriptionEndedSince = currentDate
		manager.grant(.yearlySubscription, purchasedAt: currentDate)
		XCTAssertTrue(settings.hasRunningSubscription)
		XCTAssertNil(settings.subscriptionEndedSince)
	}

	func testGrantTrialNeverMovesStoredDate() throws {
		manager.grant(.thirtyDayTrial, purchasedAt: currentDate)
		let expectedDate = try trialExpirationDate(for: currentDate)
		XCTAssertEqual(expectedDate, settings.trialExpirationDate)

		manager.grant(.thirtyDayTrial, purchasedAt: currentDate + day)
		XCTAssertEqual(expectedDate, settings.trialExpirationDate)
	}

	func testGrantNotifiesOnceItStoredPaidAccess() {
		for productIdentifier in ProductIdentifier.allCases {
			settings = CryptomatorSettingsMock()
			let manager = PremiumManager(cryptomatorSettings: settings, entitlementSource: source, now: { [unowned self] in self.currentDate })
			var results = [PurchaseTransaction]()
			let subscription = NotificationCenter.default.publisher(for: .premiumStatusDidRefresh, object: manager).sink { _ in
				results.append(manager.purchaseResult(for: productIdentifier))
			}
			manager.grant(productIdentifier, purchasedAt: currentDate)
			subscription.cancel()
			switch productIdentifier {
			case .fullVersion, .paidUpgrade, .freeUpgrade:
				XCTAssertEqual([.fullVersion], results, "\(productIdentifier)")
			case .yearlySubscription:
				XCTAssertEqual([.yearlySubscription], results)
			case .thirtyDayTrial:
				XCTAssertNotNil(settings.trialExpirationDate)
				XCTAssertEqual([], results)
			}
		}
	}

	func testGrantIgnoresPurchaseWhoseRefundWasApplied() async {
		let purchaseDate = currentDate
		manager.grant(.fullVersion, purchasedAt: purchaseDate)
		await refresh(with: [.fullVersion: .revoked(purchaseDate + hour)])
		manager.grant(.fullVersion, purchasedAt: purchaseDate)
		XCTAssertFalse(settings.fullVersionUnlocked)

		manager.grant(.fullVersion, purchasedAt: purchaseDate + 2 * hour)
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	func testGrantDuringScanWithOldRefundStays() async {
		let gate = OneShotSignal<Void>()
		source.currentEntitlementsGates = [0: gate]
		source.currentEntitlementsScans = [scan([.fullVersion: .revoked(currentDate - hour), .yearlySubscription: .expired])]
		let scanStarted = XCTestExpectation()
		source.currentEntitlementsClosure = { _ in
			scanStarted.fulfill()
		}
		let refresh = Task {
			await manager.refreshStatus()
		}
		await fulfillment(of: [scanStarted], timeout: 120.0)
		manager.grant(.fullVersion, purchasedAt: currentDate)
		manager.grant(.yearlySubscription, purchasedAt: currentDate)
		gate.fulfill(())
		_ = await refresh.value
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertTrue(settings.hasRunningSubscription)
	}

	// MARK: Results

	func testPurchaseResultNeedsTheAccessOfTheProduct() {
		for productIdentifier in ProductIdentifier.allCases {
			XCTAssertEqual(.unknown, manager.purchaseResult(for: productIdentifier), "\(productIdentifier)")
		}
		settings.hasRunningSubscription = true
		XCTAssertEqual(.yearlySubscription, manager.purchaseResult(for: .yearlySubscription))
		XCTAssertEqual(.unknown, manager.purchaseResult(for: .fullVersion))

		settings.fullVersionUnlocked = true
		for productIdentifier in ProductIdentifier.lifetimeProducts {
			XCTAssertEqual(.fullVersion, manager.purchaseResult(for: productIdentifier), "\(productIdentifier)")
		}
		XCTAssertEqual(.unknown, manager.purchaseResult(for: .thirtyDayTrial))

		settings.trialExpirationDate = currentDate + hour
		XCTAssertEqual(.freeTrial(expiresOn: currentDate + hour), manager.purchaseResult(for: .thirtyDayTrial))
		settings.trialExpirationDate = currentDate
		XCTAssertEqual(.unknown, manager.purchaseResult(for: .thirtyDayTrial))
	}

	func testRestoreResultFollowsStoredAccess() {
		XCTAssertEqual(.noRestorablePurchases, manager.restoreResult)

		settings.trialExpirationDate = currentDate
		XCTAssertEqual(.noRestorablePurchases, manager.restoreResult)

		settings.trialExpirationDate = currentDate + hour
		XCTAssertEqual(.restoredFreeTrial(expiresOn: currentDate + hour), manager.restoreResult)

		settings.hasRunningSubscription = true
		XCTAssertEqual(.restoredFullVersion, manager.restoreResult)

		settings.hasRunningSubscription = false
		settings.fullVersionUnlocked = true
		XCTAssertEqual(.restoredFullVersion, manager.restoreResult)
	}

	func testSyncWithAppStoreForwardsErrorWithoutScanning() async {
		source.syncThrowableError = MockError.notMocked
		await XCTAssertThrowsAsyncError(try await manager.syncWithAppStore())
		XCTAssertEqual(0, source.currentEntitlementsCallsCount)
	}

	// MARK: Serial Scans

	func testScansRunOneAfterAnotherInCallOrder() async {
		let gates = [OneShotSignal<Void>(), OneShotSignal<Void>(), OneShotSignal<Void>()]
		source.currentEntitlementsGates = [0: gates[0], 1: gates[1], 2: gates[2]]
		var scansInFlightAtStart = [Int]()
		let firstScanStarted = XCTestExpectation()
		source.currentEntitlementsClosure = { [unowned self] callIndex in
			scansInFlightAtStart.append(source.currentEntitlementsCallsCount - source.currentEntitlementsFinishedCount)
			if callIndex == 0 {
				firstScanStarted.fulfill()
			}
		}
		var returnedCallers = [Int]()
		let callerReturned = [XCTestExpectation(), XCTestExpectation(), XCTestExpectation()]
		Task {
			await manager.refreshStatus()
			returnedCallers.append(0)
			callerReturned[0].fulfill()
		}
		await fulfillment(of: [firstScanStarted], timeout: 120.0)
		for caller in 1 ... 2 {
			Task {
				await manager.refreshStatus()
				returnedCallers.append(caller)
				callerReturned[caller].fulfill()
			}
		}
		for caller in 0 ... 2 {
			gates[caller].fulfill(())
			await fulfillment(of: [callerReturned[caller]], timeout: 120.0)
			XCTAssertEqual(Array(0 ... caller), returnedCallers)
		}
		XCTAssertEqual([1, 1, 1], scansInFlightAtStart)
	}

	// MARK: Refresh Notification and Listener

	func testAppliedScanPostsNotificationWithInstanceAndSetsRefreshed() async {
		let notification = XCTNSNotificationExpectation(name: .premiumStatusDidRefresh, object: manager)
		await manager.refreshStatus()
		await fulfillment(of: [notification], timeout: 120.0)
		XCTAssertTrue(manager.hasRefreshedSinceLaunch)
	}

	func testTransactionUpdateWithoutPurchaseOnlyRefreshes() async {
		await observeUpdate(nil, followedBy: [:])
		XCTAssertEqual(1, source.currentEntitlementsCallsCount)
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	func testTransactionUpdateWithPurchaseUnlocksWhateverTheScanLists() async {
		for state in [ProductState.notListed, .unverified("invalidSignature")] {
			settings = CryptomatorSettingsMock()
			source = EntitlementSourceMock()
			manager = PremiumManager(cryptomatorSettings: settings, entitlementSource: source, now: { [unowned self] in self.currentDate })
			await observeUpdate(VerifiedPurchase(productIdentifier: .fullVersion, purchaseDate: currentDate), followedBy: [.fullVersion: state])
			XCTAssertTrue(settings.fullVersionUnlocked, "\(state)")
		}
	}

	func testTransactionUpdateWithSubscriptionCancelsPendingRemoval() async {
		settings.hasRunningSubscription = true
		settings.subscriptionEndedSince = currentDate - 25 * hour
		await observeUpdate(VerifiedPurchase(productIdentifier: .yearlySubscription, purchaseDate: currentDate - 365 * day), followedBy: [.yearlySubscription: .expired])
		XCTAssertTrue(settings.hasRunningSubscription)
		XCTAssertEqual(currentDate, settings.subscriptionEndedSince)
	}

	func testTransactionUpdateWithPurchaseWhoseRefundWasAppliedStaysLocked() async {
		let purchaseDate = currentDate
		manager.grant(.fullVersion, purchasedAt: purchaseDate)
		await refresh(with: [.fullVersion: .revoked(purchaseDate + hour)])
		await observeUpdate(VerifiedPurchase(productIdentifier: .fullVersion, purchaseDate: purchaseDate), followedBy: [:])
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	// MARK: - Internal

	private func scan(_ states: [ProductIdentifier: ProductState]) -> EntitlementScan {
		return EntitlementScan(states: states)
	}

	private func entitled(at purchaseDate: Date? = nil) -> ProductState {
		return .entitled(purchaseDate: purchaseDate ?? currentDate, originalPurchaseDate: purchaseDate ?? currentDate)
	}

	private func trialExpirationDate(for purchaseDate: Date) throws -> Date {
		return try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 30, to: purchaseDate))
	}

	private func refresh(with states: [ProductIdentifier: ProductState]) async {
		source.currentEntitlementsScans = [scan(states)]
		await manager.refreshStatus()
	}

	private func observeUpdate(_ purchase: VerifiedPurchase?, followedBy states: [ProductIdentifier: ProductState]) async {
		source.currentEntitlementsScans = [scan(states)]
		let finishedScansCount = source.currentEntitlementsFinishedCount
		let scanApplied = XCTestExpectation()
		// A granted purchase posts the notification before the scan does.
		let subscription = NotificationCenter.default.publisher(for: .premiumStatusDidRefresh, object: manager).sink { [unowned self] _ in
			if source.currentEntitlementsFinishedCount > finishedScansCount {
				scanApplied.fulfill()
			}
		}
		manager.startObservingTransactionUpdates()
		source.transactionUpdatesContinuation.yield(purchase)
		await fulfillment(of: [scanApplied], timeout: 120.0)
		subscription.cancel()
	}
}
