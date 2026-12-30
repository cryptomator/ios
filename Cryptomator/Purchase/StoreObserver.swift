//
//  StoreObserver.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 30.08.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import Foundation
import StoreKit

protocol PaymentQueuing {
	func add(_ observer: SKPaymentTransactionObserver)
	func remove(_ observer: SKPaymentTransactionObserver)
	func add(_ payment: SKPayment)
	func restoreCompletedTransactions()
	func finishTransaction(_ transaction: SKPaymentTransaction)
}

extension SKPaymentQueue: PaymentQueuing {}

protocol IAPManager {
	var isAuthorizedForPayments: Bool { get }
	func buy(_ product: SKProduct) async throws -> PurchaseTransaction
	func restore() async throws -> RestoreTransactionsResult
}

enum StoreObserverError: Error {
	case deferredTransaction
	case missingTransactionError
}

protocol StoreObserverDelegate: AnyObject {
	func purchaseDidSucceed(transaction: PurchaseTransaction)
}

enum RestoreTransactionsResult: Equatable, Sendable {
	case restoredFullVersion
	case restoredFreeTrial(expiresOn: Date)
	case noRestorablePurchases
}

enum PurchaseTransaction: Equatable, Sendable {
	case fullVersion
	case freeTrial(expiresOn: Date)
	case yearlySubscription
	case unknown
}

class StoreObserver: NSObject, IAPManager {
	static let shared = StoreObserver(premiumManager: PremiumManager.shared)

	var isAuthorizedForPayments: Bool {
		return SKPaymentQueue.canMakePayments()
	}

	weak var fallbackDelegate: StoreObserverDelegate?

	private var runningPayments = [String: OneShotSignal<PurchaseTransaction>]()
	private var runningRestore: Task<RestoreTransactionsResult, Error>?
	private var runningPaymentQueueRestore: PaymentQueueRestore?
	private let premiumManager: PremiumManagerType
	private let queue: PaymentQueuing

	init(queue: PaymentQueuing = SKPaymentQueue.default(), premiumManager: PremiumManagerType) {
		self.queue = queue
		self.premiumManager = premiumManager
	}

	func buy(_ product: SKProduct) async throws -> PurchaseTransaction {
		DDLogInfo("Buy product: \(product.productIdentifier)")
		let payment = SKMutablePayment(product: product)
		let transaction = OneShotSignal<PurchaseTransaction>()
		runningPayments[payment.productIdentifier] = transaction
		queue.add(payment)
		return try await transaction.value
	}

	func restore() async throws -> RestoreTransactionsResult {
		if let runningRestore {
			return try await runningRestore.value
		}
		let restore = Task {
			defer {
				runningRestore = nil
			}
			return try await performRestore()
		}
		runningRestore = restore
		return try await restore.value
	}

	private func performRestore() async throws -> RestoreTransactionsResult {
		var syncError: Error?
		do {
			try await premiumManager.syncWithAppStore()
		} catch StoreKitError.userCancelled {
			throw StoreKitError.userCancelled
		} catch {
			syncError = error
		}
		let scanAfterSync = await premiumManager.refreshStatus()
		if scanAfterSync.showsFullVersion {
			return premiumManager.restoreResult
		}
		var paymentQueueError: Error?
		do {
			try await restoreFromPaymentQueue(after: scanAfterSync)
		} catch {
			paymentQueueError = error
		}
		let lastScan = await premiumManager.refreshStatus()
		DDLogError("Restore used the payment queue. Scan after sync: \(scanAfterSync.summary). Last scan: \(lastScan.summary). Sync error: \(syncError). Payment queue error: \(paymentQueueError)")
		let result = premiumManager.restoreResult
		guard result == .noRestorablePurchases else {
			return result
		}
		// A cancelled sign-in shows no message, so an error of the payment queue must not hide an earlier one.
		if let syncError {
			throw syncError
		}
		if scanAfterSync.hasUnverifiedProduct || lastScan.hasUnverifiedProduct {
			throw PremiumManagerError.unverifiedEntitlements
		}
		if let paymentQueueError {
			throw paymentQueueError
		}
		return result
	}

	/// Apple deprecated `restoreCompletedTransactions()` in iOS 18 in favor of `AppStore.sync()`. But it can still deliver a purchase that StoreKit 2 leaves out or can't verify after the sync.
	private func restoreFromPaymentQueue(after scan: EntitlementScan) async throws {
		let restore = PaymentQueueRestore(scan: scan)
		runningPaymentQueueRestore = restore
		queue.restoreCompletedTransactions()
		try await restore.finished.value
	}

	fileprivate func handlePurchased(_ purchase: Purchase, scan: EntitlementScan) {
		let transaction = purchase.transaction
		DDLogInfo("Purchased \(transaction.payment.productIdentifier)")

		let transactionType: PurchaseTransaction
		if let productIdentifier = ProductIdentifier(rawValue: transaction.payment.productIdentifier) {
			transactionType = premiumManager.purchaseResult(for: productIdentifier)
			if purchase.runningPayment != nil, !scan.state(of: productIdentifier).isEntitled {
				DDLogError("Purchased \(productIdentifier.rawValue), but the scan doesn't show it as entitled. Scan: \(scan.summary)")
			}
		} else {
			transactionType = .unknown
		}
		queue.finishTransaction(transaction)
		guard let runningPayment = purchase.runningPayment else {
			guard !purchase.arrivedDuringRestore else {
				return
			}
			switch transactionType {
			case .fullVersion, .freeTrial:
				fallbackDelegate?.purchaseDidSucceed(transaction: transactionType)
			case .yearlySubscription, .unknown:
				// Every subscription renewal arrives as an unsolicited purchase, so it is finished without an alert
				break
			}
			return
		}
		runningPayment.fulfill(transactionType)
	}

	fileprivate func handleFailed(_ transaction: SKPaymentTransaction) {
		if let error = transaction.error {
			DDLogError("Purchase of \(transaction.payment.productIdentifier) failed with error: \(error)")
		} else {
			DDLogError("Purchase of \(transaction.payment.productIdentifier) failed")
		}
		queue.finishTransaction(transaction)
		guard let runningPayment = runningPayments.removeValue(forKey: transaction.payment.productIdentifier) else {
			return
		}
		runningPayment.reject(transaction.error ?? StoreObserverError.missingTransactionError)
	}

	fileprivate func handleRestored(_ transactions: [SKPaymentTransaction]) {
		DDLogInfo("Restored \(transactions.map { $0.payment.productIdentifier }.joined(separator: ", "))")
		for transaction in transactions {
			queue.finishTransaction(transaction)
		}
	}

	fileprivate func handleDeferred(_ transaction: SKPaymentTransaction) {
		DDLogInfo("Deferred purchase of \(transaction.payment.productIdentifier)")
		guard let runningPayment = runningPayments.removeValue(forKey: transaction.payment.productIdentifier) else {
			DDLogError("Missing running payment for rejecting SKPayment")
			return
		}
		// https://stackoverflow.com/q/26187148/1759462
		runningPayment.reject(StoreObserverError.deferredTransaction)
	}

	// MARK: - Store Logic

	private func grant(_ transaction: SKPaymentTransaction) {
		guard let productIdentifier = ProductIdentifier(rawValue: transaction.payment.productIdentifier) else {
			return
		}
		guard productIdentifier == .thirtyDayTrial else {
			premiumManager.grant(productIdentifier, purchasedAt: transaction.transactionDate ?? Date())
			return
		}
		guard let transactionDate = getOriginalTrialTransactionDate(transaction) else {
			DDLogError("Purchased a free trial without a transaction date - this should never happen!")
			return
		}
		premiumManager.grant(productIdentifier, purchasedAt: transactionDate)
	}

	/// The payment queue can replay the whole purchase history, so a subscription that the scan shows as ended isn't granted again. On iOS 27.3, it delivered restored purchases as new ones, dated at the time of the restore, so a trial needs its original date.
	private func canGrant(_ transaction: SKPaymentTransaction, deliveredBy restore: PaymentQueueRestore) -> Bool {
		switch ProductIdentifier(rawValue: transaction.payment.productIdentifier) {
		case .yearlySubscription:
			switch restore.scan.state(of: .yearlySubscription) {
			case .expired, .revoked:
				return false
			case .entitled, .unverified, .notListed:
				return true
			}
		case .thirtyDayTrial:
			return transaction.original?.transactionDate != nil
		case .fullVersion, .paidUpgrade, .freeUpgrade, .none:
			return true
		}
	}

	/// The date of a restored transaction would extend the trial, so the original date comes first. A transaction without an original counts as a first purchase.
	private func getOriginalTrialTransactionDate(_ transaction: SKPaymentTransaction) -> Date? {
		if let original = transaction.original {
			return original.transactionDate
		}
		return transaction.transactionDate
	}
}

// MARK: - SKPaymentTransactionObserver

extension StoreObserver: SKPaymentTransactionObserver {
	nonisolated func paymentQueue(_: SKPaymentQueue, updatedTransactions transactions: [SKPaymentTransaction]) {
		DispatchQueue.main.async {
			self.handleUpdatedTransactions(transactions)
		}
	}

	nonisolated func paymentQueue(_: SKPaymentQueue, removedTransactions transactions: [SKPaymentTransaction]) {
		for transaction in transactions {
			DDLogInfo("Removed \(transaction.payment.productIdentifier) from the payment queue")
		}
	}

	nonisolated func paymentQueue(_: SKPaymentQueue, restoreCompletedTransactionsFailedWithError error: Error) {
		DDLogInfo("Restoring completed transactions failed with error: \(error)")
		DispatchQueue.main.async {
			self.handlePaymentQueueRestoreEnded(with: error)
		}
	}

	nonisolated func paymentQueueRestoreCompletedTransactionsFinished(_: SKPaymentQueue) {
		DDLogInfo("Restoring completed transactions finished")
		DispatchQueue.main.async {
			self.handlePaymentQueueRestoreEnded(with: nil)
		}
	}

	nonisolated func paymentQueue(_: SKPaymentQueue, didRevokeEntitlementsForProductIdentifiers productIdentifiers: [String]) {
		DDLogInfo("Revoke entitlements for product identifiers: \(productIdentifiers)")
		Task { @MainActor in
			await self.premiumManager.refreshStatus()
		}
	}

	private func handleUpdatedTransactions(_ transactions: [SKPaymentTransaction]) {
		var purchases = [Purchase]()
		var restoredTransactions = [SKPaymentTransaction]()
		for transaction in transactions {
			switch transaction.transactionState {
			case .purchasing:
				break
			case .purchased:
				let runningPayment = runningPayments.removeValue(forKey: transaction.payment.productIdentifier)
				if runningPayment == nil, let runningPaymentQueueRestore {
					handleDelivered(transaction, by: runningPaymentQueueRestore)
				} else {
					grant(transaction)
					purchases.append(Purchase(transaction: transaction, runningPayment: runningPayment, arrivedDuringRestore: runningRestore != nil))
				}
			case .failed:
				handleFailed(transaction)
			case .restored:
				if let runningPaymentQueueRestore {
					handleDelivered(transaction, by: runningPaymentQueueRestore)
				} else {
					grant(transaction)
					restoredTransactions.append(transaction)
				}
			case .deferred:
				handleDeferred(transaction)
			@unknown default:
				fatalError("Unknown payment transaction case")
			}
		}
		handleAfterRefresh(purchases, restoredTransactions: restoredTransactions)
	}

	private func handleAfterRefresh(_ purchases: [Purchase], restoredTransactions: [SKPaymentTransaction]) {
		guard !purchases.isEmpty || !restoredTransactions.isEmpty else {
			return
		}
		// The result of a purchase comes from the stored access, so a refund that the scan shows has to be applied first
		Task {
			let scan = await premiumManager.refreshStatus()
			for purchase in purchases {
				handlePurchased(purchase, scan: scan)
			}
			if !restoredTransactions.isEmpty {
				handleRestored(restoredTransactions)
			}
		}
	}

	/// Needs no refresh of its own, because the restore refreshes once everything is delivered.
	private func handleDelivered(_ transaction: SKPaymentTransaction, by restore: PaymentQueueRestore) {
		guard canGrant(transaction, deliveredBy: restore) else {
			DDLogInfo("Restored \(transaction.payment.productIdentifier) isn't granted, because it has ended or lacks its original date")
			queue.finishTransaction(transaction)
			return
		}
		grant(transaction)
		handleRestored([transaction])
	}

	private func handlePaymentQueueRestoreEnded(with error: Error?) {
		guard let restore = runningPaymentQueueRestore else {
			DDLogError("Missing running restore of the payment queue to end")
			return
		}
		runningPaymentQueueRestore = nil
		if let error {
			restore.finished.reject(error)
		} else {
			restore.finished.fulfill(())
		}
	}
}

private struct Purchase {
	let transaction: SKPaymentTransaction
	let runningPayment: OneShotSignal<PurchaseTransaction>?
	let arrivedDuringRestore: Bool
}

private struct PaymentQueueRestore {
	let finished = OneShotSignal<Void>()
	/// Shows whether the subscription had ended before the payment queue delivers it.
	let scan: EntitlementScan
}
