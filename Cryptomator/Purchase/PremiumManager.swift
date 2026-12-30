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
	/// Computed from the stored access, not from the last scan.
	var restoreResult: RestoreTransactionsResult { get }
	@discardableResult
	func refreshStatus() async -> EntitlementScan
	func syncWithAppStore() async throws
	/**
	 Stores the access that a purchase gives.

	 If the app holds no lifetime license, a lifetime purchase counts only if it is newer than the last known one, because that one and older ones can have been refunded. A subscription counts even if it has ended meanwhile. A trial counts only if no trial date is stored.

	 - Parameter purchaseDate: For the trial, the date of the original purchase. Otherwise, a restored transaction could extend the trial period.
	 */
	func grant(_ productIdentifier: ProductIdentifier, purchasedAt purchaseDate: Date)
	/// Computed from the stored access. `.unknown` if the app doesn't hold the kind of access that the product unlocks.
	func purchaseResult(for productIdentifier: ProductIdentifier) -> PurchaseTransaction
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

	var restoreResult: RestoreTransactionsResult {
		if cryptomatorSettings.fullVersionUnlocked || cryptomatorSettings.hasRunningSubscription {
			return .restoredFullVersion
		}
		if let expirationDate = runningTrialExpirationDate {
			return .restoredFreeTrial(expiresOn: expirationDate)
		}
		return .noRestorablePurchases
	}

	private static let subscriptionRemovalDelay: TimeInterval = 24 * 60 * 60

	private var cryptomatorSettings: CryptomatorSettings
	private let entitlementSource: EntitlementSource
	private let now: () -> Date
	private var scanChain: Task<EntitlementScan, Never>?
	private var transactionUpdatesTask: Task<Void, Never>?
	private var runningTrialExpirationDate: Date? {
		guard let expirationDate = cryptomatorSettings.trialExpirationDate, expirationDate > now() else {
			return nil
		}
		return expirationDate
	}

	init(cryptomatorSettings: CryptomatorSettings, entitlementSource: EntitlementSource = StoreKitEntitlementSource(), now: @escaping () -> Date = Date.init) {
		self.cryptomatorSettings = cryptomatorSettings
		self.entitlementSource = entitlementSource
		self.now = now
	}

	@discardableResult
	func refreshStatus() async -> EntitlementScan {
		let previousScan = scanChain
		let scan = Task {
			_ = await previousScan?.value
			return await performScan()
		}
		scanChain = scan
		return await scan.value
	}

	func syncWithAppStore() async throws {
		try await entitlementSource.sync()
	}

	func grant(_ productIdentifier: ProductIdentifier, purchasedAt purchaseDate: Date) {
		switch productIdentifier {
		case .fullVersion, .paidUpgrade, .freeUpgrade:
			dateLifetimeLicenseIfNeeded(with: now())
			// Only a refund that is newer than the last known purchase removes the license, so it can belong to any purchase up to that one.
			if !cryptomatorSettings.fullVersionUnlocked, let lastPurchaseDate = cryptomatorSettings.lastLifetimePurchaseDate, purchaseDate <= lastPurchaseDate {
				DDLogInfo("PremiumManager: \(productIdentifier.rawValue) isn't granted, because the app is locked and the purchase isn't newer than the last known one")
				return
			}
			unlockLifetime(purchasedAt: purchaseDate)
		case .yearlySubscription:
			grantSubscription()
		case .thirtyDayTrial:
			if cryptomatorSettings.trialExpirationDate == nil {
				cryptomatorSettings.trialExpirationDate = trialExpirationDate(for: purchaseDate)
			}
			// The vault list would offer the full version for an ended trial, although a purchase of it can still follow before the next scan. That scan posts the notification.
			return
		}
		// Settings computes its sections from the stored paid access, so its table has to reload as soon as that access changes.
		NotificationCenter.default.post(name: .premiumStatusDidRefresh, object: self)
	}

	func purchaseResult(for productIdentifier: ProductIdentifier) -> PurchaseTransaction {
		switch productIdentifier {
		case .fullVersion, .paidUpgrade, .freeUpgrade:
			return cryptomatorSettings.fullVersionUnlocked ? .fullVersion : .unknown
		case .yearlySubscription:
			return cryptomatorSettings.hasRunningSubscription ? .yearlySubscription : .unknown
		case .thirtyDayTrial:
			return runningTrialExpirationDate.map { .freeTrial(expiresOn: $0) } ?? .unknown
		}
	}

	func startObservingTransactionUpdates() {
		guard transactionUpdatesTask == nil else {
			return
		}
		let transactionUpdates = entitlementSource.transactionUpdates()
		transactionUpdatesTask = Task { [weak self] in
			for await purchase in transactionUpdates {
				if let purchase {
					self?.grant(purchase.productIdentifier, purchasedAt: purchase.purchaseDate)
				}
				await self?.refreshStatus()
			}
		}
	}

	// MARK: - Scanning

	private func performScan() async -> EntitlementScan {
		let start = now()
		DDLogInfo("PremiumManager: scan started")
		let scan = await entitlementSource.currentEntitlements()
		DDLogInfo("PremiumManager: scan found \(scan.summary)")
		apply(scan, startedAt: start)
		hasRefreshedSinceLaunch = true
		NotificationCenter.default.post(name: .premiumStatusDidRefresh, object: self)
		return scan
	}

	private func apply(_ scan: EntitlementScan, startedAt start: Date) {
		applyLifetime(ProductIdentifier.lifetimeProducts.map { scan.state(of: $0) }, startedAt: start)
		applySubscription(scan.state(of: .yearlySubscription), startedAt: start)
		applyTrial(scan.state(of: .thirtyDayTrial))
	}

	private func applyLifetime(_ states: [ProductState], startedAt start: Date) {
		let revocationDates = states.compactMap(\.revocationDate)
		// An undated license has to survive every refund that is already listed. The start of the scan alone doesn't ensure that, because the device's clock can be behind.
		dateLifetimeLicenseIfNeeded(with: revocationDates.reduce(start, max))
		if let purchaseDate = states.compactMap(\.purchaseDate).max() {
			unlockLifetime(purchasedAt: purchaseDate)
			return
		}
		guard cryptomatorSettings.fullVersionUnlocked,
		      let lastPurchaseDate = cryptomatorSettings.lastLifetimePurchaseDate,
		      !states.contains(where: \.isUnverified),
		      revocationDates.contains(where: { $0 > lastPurchaseDate }) else {
			return
		}
		cryptomatorSettings.fullVersionUnlocked = false
	}

	private func applySubscription(_ state: ProductState, startedAt start: Date) {
		switch state {
		case .entitled:
			grantSubscription()
		case .expired, .revoked:
			guard cryptomatorSettings.hasRunningSubscription else {
				return
			}
			// A date ahead of the scan (clock set back, edited backup) or one that is not a number would stretch the hold past 24 hours or forever, so the hold restarts at the scan.
			// Strict `<` on purpose: before the iOS 27.2 SDK, `Date` has no `<=` of its own and the `Comparable` default lets a NaN date through.
			let storedEndedSince = cryptomatorSettings.subscriptionEndedSince ?? start
			let endedSince = storedEndedSince < start ? storedEndedSince : start
			if start.timeIntervalSince(endedSince) >= PremiumManager.subscriptionRemovalDelay {
				cryptomatorSettings.hasRunningSubscription = false
				cryptomatorSettings.subscriptionEndedSince = nil
			} else {
				cryptomatorSettings.subscriptionEndedSince = endedSince
			}
		case .unverified, .notListed:
			break
		}
	}

	/// Never moves a stored date to a later one. In Xcode's test environment, a restored trial gets the time of the restore as its original purchase date after a relaunch, so every restore would renew the trial.
	private func applyTrial(_ state: ProductState) {
		guard case let .entitled(_, originalPurchaseDate) = state, let expirationDate = trialExpirationDate(for: originalPurchaseDate) else {
			return
		}
		if let storedExpirationDate = cryptomatorSettings.trialExpirationDate, storedExpirationDate < expirationDate {
			return
		}
		cryptomatorSettings.trialExpirationDate = expirationDate
	}

	// MARK: - Granting

	/// An older version stored the license without the date of its purchase. It has to be dated before any purchase or refund is processed. Otherwise, the license could take over an outdated purchase date and then fall to an old refund, although it was bought again.
	private func dateLifetimeLicenseIfNeeded(with date: Date) {
		if cryptomatorSettings.fullVersionUnlocked, cryptomatorSettings.lastLifetimePurchaseDate == nil {
			cryptomatorSettings.lastLifetimePurchaseDate = date
		}
	}

	private func unlockLifetime(purchasedAt purchaseDate: Date) {
		cryptomatorSettings.fullVersionUnlocked = true
		cryptomatorSettings.lastLifetimePurchaseDate = max(cryptomatorSettings.lastLifetimePurchaseDate ?? purchaseDate, purchaseDate)
	}

	private func grantSubscription() {
		cryptomatorSettings.hasRunningSubscription = true
		cryptomatorSettings.subscriptionEndedSince = nil
	}

	private func trialExpirationDate(for purchaseDate: Date) -> Date? {
		return Calendar.current.date(byAdding: .day, value: 30, to: purchaseDate)
	}
}

class AlwaysPremiumManager: PremiumManagerType {
	let hasRefreshedSinceLaunch = true
	let restoreResult = RestoreTransactionsResult.restoredFullVersion

	@discardableResult
	func refreshStatus() async -> EntitlementScan {
		return EntitlementScan(states: [.fullVersion: .entitled(purchaseDate: .distantPast, originalPurchaseDate: .distantPast)])
	}

	func syncWithAppStore() async throws {
		// no-op
	}

	func grant(_: ProductIdentifier, purchasedAt _: Date) {
		// no-op
	}

	func purchaseResult(for _: ProductIdentifier) -> PurchaseTransaction {
		return .fullVersion
	}

	func startObservingTransactionUpdates() {
		// no-op
	}
}
