//
//  PremiumManager.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 09.02.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Foundation

protocol PremiumManagerType {
	func refreshStatus() async
	func restoreFromAppStore() async throws -> RestoreTransactionsResult
	/**
	 Returns the expiration date of the trial for a given purchase date by adding 30 days.

	 - Note: To obtain the correct expiration date of a trial, the original purchase date should be passed. Otherwise, a restored transaction could extend the trial period.
	 - Returns: The trial expiration date, or nil if a date could not be calculated with the given input
	 */
	func trialExpirationDate(for purchaseDate: Date) -> Date?
}

enum PremiumManagerError: Error {
	case unverifiedEntitlements
}

extension Notification.Name {
	static let premiumStatusDidRefresh = Notification.Name("PremiumStatusDidRefresh")
}

class PremiumManager: PremiumManagerType {
	#if ALWAYS_PREMIUM
	static let shared = AlwaysPremiumManager()
	#else
	static let shared = PremiumManager(cryptomatorSettings: CryptomatorUserDefaults.shared)
	#endif

	private(set) var hasRefreshedSinceLaunch = false

	private static let paidGrantRemovalDelay: TimeInterval = 24 * 60 * 60

	private var cryptomatorSettings: CryptomatorSettings
	private let entitlementSource: EntitlementSource
	private let now: () -> Date
	private var scanChain: Task<EntitlementScan, Never>?
	private var transactionUpdatesTask: Task<Void, Never>?

	init(cryptomatorSettings: CryptomatorSettings, entitlementSource: EntitlementSource = StoreKitEntitlementSource(), now: @escaping () -> Date = Date.init) {
		self.cryptomatorSettings = cryptomatorSettings
		self.entitlementSource = entitlementSource
		self.now = now
	}

	func refreshStatus() async {
		_ = await enqueueScan(.refresh)
	}

	func restoreFromAppStore() async throws -> RestoreTransactionsResult {
		try await entitlementSource.sync()
		let scan = await enqueueScan(.restore)
		guard scan.isComplete else {
			try Task.checkCancellation()
			throw PremiumManagerError.unverifiedEntitlements
		}
		return restoreResult(for: scan)
	}

	func startObservingTransactionUpdates() {
		guard transactionUpdatesTask == nil else {
			return
		}
		let transactionUpdates = entitlementSource.transactionUpdates()
		transactionUpdatesTask = Task { [weak self] in
			for await _ in transactionUpdates {
				await self?.refreshStatus()
			}
		}
	}

	func trialExpirationDate(for purchaseDate: Date) -> Date? {
		return Calendar.current.date(byAdding: .day, value: 30, to: purchaseDate)
	}

	// MARK: - Scanning

	private enum ScanMode {
		case refresh
		case restore
	}

	private struct GrantState {
		let isGranted: Bool
		let missingSince: Date?
	}

	private func enqueueScan(_ mode: ScanMode) async -> EntitlementScan {
		let previousScan = scanChain
		let scan = Task {
			_ = await previousScan?.value
			return await performScan(mode)
		}
		scanChain = scan
		return await withTaskCancellationHandler {
			await scan.value
		} onCancel: {
			scan.cancel()
		}
	}

	private func performScan(_ mode: ScanMode) async -> EntitlementScan {
		let start = now()
		DDLogInfo("PremiumManager: \(mode) scan started")
		var scan = await entitlementSource.currentEntitlements()
		if Task.isCancelled {
			scan = EntitlementScan(entitlements: scan.entitlements, isComplete: false)
		}
		DDLogInfo("PremiumManager: \(mode) scan found \(scan.entitlements.count) entitlement(s), complete: \(scan.isComplete)")
		if mode == .restore, !scan.isComplete {
			return scan
		}
		apply(scan, startedAt: start, removesMissingGrantsAtOnce: mode == .restore)
		hasRefreshedSinceLaunch = true
		NotificationCenter.default.post(name: .premiumStatusDidRefresh, object: self)
		return scan
	}

	private func apply(_ scan: EntitlementScan, startedAt start: Date, removesMissingGrantsAtOnce: Bool) {
		let productIdentifiers = Set(scan.entitlements.map(\.productIdentifier))
		let lifetime = updatedGrant(GrantState(isGranted: cryptomatorSettings.fullVersionUnlocked, missingSince: cryptomatorSettings.lifetimeMissingSince),
		                            isShown: !productIdentifiers.isDisjoint(with: ProductIdentifier.lifetimeProducts),
		                            in: scan,
		                            startedAt: start,
		                            removesMissingGrantAtOnce: removesMissingGrantsAtOnce)
		cryptomatorSettings.fullVersionUnlocked = lifetime.isGranted
		cryptomatorSettings.lifetimeMissingSince = lifetime.missingSince
		let subscription = updatedGrant(GrantState(isGranted: cryptomatorSettings.hasRunningSubscription, missingSince: cryptomatorSettings.subscriptionMissingSince),
		                                isShown: productIdentifiers.contains(.yearlySubscription),
		                                in: scan,
		                                startedAt: start,
		                                removesMissingGrantAtOnce: removesMissingGrantsAtOnce)
		cryptomatorSettings.hasRunningSubscription = subscription.isGranted
		cryptomatorSettings.subscriptionMissingSince = subscription.missingSince
		if let trial = scan.entitlements.first(where: { $0.productIdentifier == .thirtyDayTrial }) {
			cryptomatorSettings.trialExpirationDate = trialExpirationDate(for: trial.originalPurchaseDate)
		} else if scan.isComplete {
			cryptomatorSettings.trialExpirationDate = nil
		}
	}

	private func updatedGrant(_ grant: GrantState, isShown: Bool, in scan: EntitlementScan, startedAt start: Date, removesMissingGrantAtOnce: Bool) -> GrantState {
		if isShown {
			return GrantState(isGranted: true, missingSince: nil)
		}
		guard scan.isComplete else {
			return grant
		}
		guard grant.isGranted, !removesMissingGrantAtOnce else {
			return GrantState(isGranted: false, missingSince: nil)
		}
		// A date ahead of the scan (clock set back, edited backup) or one that is not a number would stretch the hold past 24 hours or forever, so the hold restarts at the scan.
		// Strict `<` on purpose: before the iOS 27.2 SDK, `Date` has no `<=` of its own and the `Comparable` default lets a NaN date through.
		let storedMissingSince = grant.missingSince ?? start
		let missingSince = storedMissingSince < start ? storedMissingSince : start
		if start.timeIntervalSince(missingSince) >= PremiumManager.paidGrantRemovalDelay {
			return GrantState(isGranted: false, missingSince: nil)
		}
		return GrantState(isGranted: true, missingSince: missingSince)
	}

	private func restoreResult(for scan: EntitlementScan) -> RestoreTransactionsResult {
		let productIdentifiers = Set(scan.entitlements.map(\.productIdentifier))
		if !productIdentifiers.isDisjoint(with: ProductIdentifier.lifetimeProducts.union([.yearlySubscription])) {
			return .restoredFullVersion
		}
		if let trial = scan.entitlements.first(where: { $0.productIdentifier == .thirtyDayTrial }), let expirationDate = trialExpirationDate(for: trial.originalPurchaseDate), expirationDate > now() {
			return .restoredFreeTrial(expiresOn: expirationDate)
		}
		return .noRestorablePurchases
	}
}

class AlwaysPremiumManager: PremiumManagerType {
	let hasRefreshedSinceLaunch = true

	func refreshStatus() async {
		// no-op
	}

	func restoreFromAppStore() async throws -> RestoreTransactionsResult {
		return .restoredFullVersion
	}

	func startObservingTransactionUpdates() {
		// no-op
	}

	func trialExpirationDate(for purchaseDate: Date) -> Date? {
		return nil
	}
}
