//
//  PremiumManagerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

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
			source.currentEntitlementsScans = [scan([productIdentifier])]
			manager = PremiumManager(cryptomatorSettings: settings, entitlementSource: source, now: { [unowned self] in self.currentDate })
			await manager.refreshStatus()
			XCTAssertTrue(settings.fullVersionUnlocked, "\(productIdentifier)")
			XCTAssertFalse(settings.hasRunningSubscription, "\(productIdentifier)")
			XCTAssertNil(settings.trialExpirationDate, "\(productIdentifier)")
		}
	}

	func testYearlySubscriptionSetsRunningSubscription() async {
		source.currentEntitlementsScans = [scan([.yearlySubscription])]
		await manager.refreshStatus()
		XCTAssertTrue(settings.hasRunningSubscription)
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	func testIncompleteScanWithVerifiedLifetimeGrantsLifetime() async {
		source.currentEntitlementsScans = [scan([.fullVersion], isComplete: false)]
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	// MARK: Trial

	func testTrialExpirationDateIsOriginalPurchaseDatePlusThirtyDays() async throws {
		let originalPurchaseDate = currentDate.addingTimeInterval(-5 * 24 * hour)
		source.currentEntitlementsScans = [scan([.thirtyDayTrial], trialPurchaseDate: originalPurchaseDate)]
		await manager.refreshStatus()
		let expectedDate = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 30, to: originalPurchaseDate))
		XCTAssertEqual(expectedDate, settings.trialExpirationDate)
	}

	func testCompleteScanWithoutTrialRemovesTrial() async {
		settings.trialExpirationDate = currentDate.addingTimeInterval(24 * hour)
		await manager.refreshStatus()
		XCTAssertNil(settings.trialExpirationDate)
	}

	func testIncompleteScanWithVerifiedTrialSetsTrial() async throws {
		source.currentEntitlementsScans = [scan([.thirtyDayTrial], isComplete: false)]
		await manager.refreshStatus()
		let expectedDate = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 30, to: currentDate))
		XCTAssertEqual(expectedDate, settings.trialExpirationDate)
	}

	func testIncompleteScanLeavesTrial() async {
		let trialExpirationDate = currentDate.addingTimeInterval(24 * hour)
		settings.trialExpirationDate = trialExpirationDate
		source.currentEntitlementsScans = [scan([], isComplete: false)]
		await manager.refreshStatus()
		XCTAssertEqual(trialExpirationDate, settings.trialExpirationDate)
	}

	// MARK: Removal Hold

	func testMissingLifetimeIsRemovedAfterTwentyFourHours() async {
		await assertMissingGrantIsRemovedAfterTwentyFourHours(\.fullVersionUnlocked, missingSince: \.lifetimeMissingSince)
	}

	func testMissingSubscriptionIsRemovedAfterTwentyFourHours() async {
		await assertMissingGrantIsRemovedAfterTwentyFourHours(\.hasRunningSubscription, missingSince: \.subscriptionMissingSince)
	}

	func testShownGrantCancelsPendingRemoval() async {
		settings.fullVersionUnlocked = true
		source.currentEntitlementsScans = [scan([]), scan([.fullVersion]), scan([])]
		let firstMiss = currentDate
		await manager.refreshStatus()
		XCTAssertEqual(firstMiss, settings.lifetimeMissingSince)

		currentDate = firstMiss.addingTimeInterval(1 * hour)
		await manager.refreshStatus()
		XCTAssertNil(settings.lifetimeMissingSince)

		currentDate = firstMiss.addingTimeInterval(24 * hour)
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertEqual(currentDate, settings.lifetimeMissingSince)
	}

	func testIncompleteScanLeavesPendingRemoval() async {
		settings.fullVersionUnlocked = true
		source.currentEntitlementsScans = [scan([]), scan([], isComplete: false), scan([])]
		let firstMiss = currentDate
		await manager.refreshStatus()

		currentDate = firstMiss.addingTimeInterval(25 * hour)
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertEqual(firstMiss, settings.lifetimeMissingSince)

		await manager.refreshStatus()
		XCTAssertFalse(settings.fullVersionUnlocked)
		XCTAssertNil(settings.lifetimeMissingSince)
	}

	func testFutureMissingDateRestartsPendingRemoval() async {
		settings.fullVersionUnlocked = true
		settings.lifetimeMissingSince = currentDate.addingTimeInterval(365 * 24 * hour)
		let firstMiss = currentDate
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertEqual(firstMiss, settings.lifetimeMissingSince)

		currentDate = firstMiss.addingTimeInterval(24 * hour)
		await manager.refreshStatus()
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	func testNotANumberMissingDateRestartsPendingRemoval() async {
		settings.fullVersionUnlocked = true
		settings.lifetimeMissingSince = Date(timeIntervalSinceReferenceDate: .nan)
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertEqual(currentDate, settings.lifetimeMissingSince)
	}

	func testIncompleteScanDoesNotStartPendingRemoval() async {
		settings.fullVersionUnlocked = true
		source.currentEntitlementsScans = [scan([], isComplete: false)]
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertNil(settings.lifetimeMissingSince)
	}

	func testMissingLifetimeWithActiveTrialIsRemovedAfterTwentyFourHours() async {
		settings.fullVersionUnlocked = true
		source.currentEntitlementsScans = [scan([.thirtyDayTrial], trialPurchaseDate: currentDate)]
		let firstMiss = currentDate
		await manager.refreshStatus()
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertEqual(firstMiss, settings.lifetimeMissingSince)

		currentDate = firstMiss.addingTimeInterval(24 * hour)
		await manager.refreshStatus()
		XCTAssertFalse(settings.fullVersionUnlocked)
		XCTAssertNotNil(settings.trialExpirationDate)
	}

	// MARK: Restore

	func testRestoreSyncsAndRemovesMissingGrantAtOnce() async throws {
		settings.fullVersionUnlocked = true
		settings.hasRunningSubscription = true
		let result = try await manager.restoreFromAppStore()
		XCTAssertEqual(.noRestorablePurchases, result)
		XCTAssertEqual(1, source.syncCallsCount)
		XCTAssertFalse(settings.fullVersionUnlocked)
		XCTAssertFalse(settings.hasRunningSubscription)
		XCTAssertNil(settings.lifetimeMissingSince)
		XCTAssertNil(settings.subscriptionMissingSince)
	}

	func testRestoreReturnsFullVersionForLifetime() async throws {
		source.currentEntitlementsScans = [scan([.paidUpgrade])]
		let result = try await manager.restoreFromAppStore()
		XCTAssertEqual(.restoredFullVersion, result)
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	func testRestoreReturnsFullVersionForSubscription() async throws {
		source.currentEntitlementsScans = [scan([.yearlySubscription])]
		let result = try await manager.restoreFromAppStore()
		XCTAssertEqual(.restoredFullVersion, result)
		XCTAssertTrue(settings.hasRunningSubscription)
	}

	func testRestoreReturnsFullVersionForLifetimeWithRunningTrial() async throws {
		source.currentEntitlementsScans = [scan([.fullVersion, .thirtyDayTrial], trialPurchaseDate: currentDate)]
		let result = try await manager.restoreFromAppStore()
		XCTAssertEqual(.restoredFullVersion, result)
	}

	func testRestoreReturnsRunningTrial() async throws {
		let originalPurchaseDate = currentDate.addingTimeInterval(-24 * hour)
		source.currentEntitlementsScans = [scan([.thirtyDayTrial], trialPurchaseDate: originalPurchaseDate)]
		let result = try await manager.restoreFromAppStore()
		let expectedDate = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 30, to: originalPurchaseDate))
		XCTAssertEqual(.restoredFreeTrial(expiresOn: expectedDate), result)
	}

	func testRestoreReturnsNothingForExpiredTrial() async throws {
		source.currentEntitlementsScans = [scan([.thirtyDayTrial], trialPurchaseDate: currentDate.addingTimeInterval(-31 * 24 * hour))]
		let result = try await manager.restoreFromAppStore()
		XCTAssertEqual(.noRestorablePurchases, result)
	}

	func testRestoreThrowsOnSyncFailureWithoutWriting() async {
		settings.fullVersionUnlocked = true
		source.syncThrowableError = MockError.notMocked
		await XCTAssertThrowsAsyncError(try await manager.restoreFromAppStore())
		XCTAssertEqual(0, source.currentEntitlementsCallsCount)
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertFalse(manager.hasRefreshedSinceLaunch)
	}

	func testRestoreThrowsOnIncompleteScanWithoutWriting() async {
		settings.fullVersionUnlocked = true
		source.currentEntitlementsScans = [scan([.thirtyDayTrial], isComplete: false, trialPurchaseDate: currentDate)]
		await XCTAssertThrowsAsyncError(try await manager.restoreFromAppStore()) { error in
			XCTAssertEqual(.unverifiedEntitlements, error as? PremiumManagerError)
		}
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertNil(settings.lifetimeMissingSince)
		XCTAssertNil(settings.trialExpirationDate)
		XCTAssertFalse(manager.hasRefreshedSinceLaunch)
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

	func testCancelledQueuedRestoreRemovesNothingAndLaterRefreshRuns() async {
		settings.fullVersionUnlocked = true
		let gate = OneShotSignal<Void>()
		let laterGate = OneShotSignal<Void>()
		source.currentEntitlementsGates = [0: gate, 2: laterGate]
		source.currentEntitlementsScans = [scan([.fullVersion]), scan([]), scan([.fullVersion])]
		let firstScanStarted = XCTestExpectation()
		let laterScanStarted = XCTestExpectation()
		source.currentEntitlementsClosure = { callIndex in
			if callIndex == 0 {
				firstScanStarted.fulfill()
			} else if callIndex == 2 {
				laterScanStarted.fulfill()
			}
		}
		let refresh = Task {
			await manager.refreshStatus()
		}
		await fulfillment(of: [firstScanStarted], timeout: 120.0)
		let restore = Task {
			try await manager.restoreFromAppStore()
		}
		let cancel = Task {
			restore.cancel()
		}
		await cancel.value
		let laterRefresh = Task {
			await manager.refreshStatus()
		}
		gate.fulfill(())
		await refresh.value
		await XCTAssertThrowsAsyncError(try await restore.value)
		await fulfillment(of: [laterScanStarted], timeout: 120.0)
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertNil(settings.lifetimeMissingSince)
		laterGate.fulfill(())
		await laterRefresh.value
		XCTAssertEqual(3, source.currentEntitlementsCallsCount)
		XCTAssertTrue(settings.fullVersionUnlocked)
	}

	// MARK: Refresh Notification and Listener

	func testAppliedScanPostsNotificationWithInstanceAndSetsRefreshed() async {
		let notification = XCTNSNotificationExpectation(name: .premiumStatusDidRefresh, object: manager)
		await manager.refreshStatus()
		await fulfillment(of: [notification], timeout: 120.0)
		XCTAssertTrue(manager.hasRefreshedSinceLaunch)
	}

	func testTransactionUpdateTriggersRefresh() async {
		let notification = XCTNSNotificationExpectation(name: .premiumStatusDidRefresh, object: manager)
		manager.startObservingTransactionUpdates()
		source.transactionUpdatesContinuation.yield()
		await fulfillment(of: [notification], timeout: 120.0)
		XCTAssertEqual(1, source.currentEntitlementsCallsCount)
	}

	// MARK: - Internal

	private func scan(_ productIdentifiers: [ProductIdentifier], isComplete: Bool = true, trialPurchaseDate: Date? = nil) -> EntitlementScan {
		let entitlements = productIdentifiers.map {
			Entitlement(productIdentifier: $0, originalPurchaseDate: $0 == .thirtyDayTrial ? (trialPurchaseDate ?? currentDate) : currentDate)
		}
		return EntitlementScan(entitlements: entitlements, isComplete: isComplete)
	}

	private func assertMissingGrantIsRemovedAfterTwentyFourHours(_ grant: ReferenceWritableKeyPath<CryptomatorSettingsMock, Bool>, missingSince: KeyPath<CryptomatorSettingsMock, Date?>, file: StaticString = #filePath, line: UInt = #line) async {
		let settings: CryptomatorSettingsMock = self.settings
		settings[keyPath: grant] = true
		let firstMiss = currentDate
		await manager.refreshStatus()
		XCTAssertTrue(settings[keyPath: grant], file: file, line: line)
		XCTAssertEqual(firstMiss, settings[keyPath: missingSince], file: file, line: line)

		currentDate = firstMiss.addingTimeInterval(23 * hour)
		await manager.refreshStatus()
		XCTAssertTrue(settings[keyPath: grant], file: file, line: line)
		XCTAssertEqual(firstMiss, settings[keyPath: missingSince], file: file, line: line)

		currentDate = firstMiss.addingTimeInterval(24 * hour)
		await manager.refreshStatus()
		XCTAssertFalse(settings[keyPath: grant], file: file, line: line)
		XCTAssertNil(settings[keyPath: missingSince], file: file, line: line)
	}
}
