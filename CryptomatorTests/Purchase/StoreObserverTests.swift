//
//  StoreObserverTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 29.11.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import StoreKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class StoreObserverTests: XCTestCase {
	var queue: PaymentQueuingMock!
	var storeObserver: StoreObserver!
	var premiumManagerMock: PremiumManagerTypeMock!
	let dummyQueue = SKPaymentQueue()

	override func setUp() async throws {
		try await super.setUp()
		premiumManagerMock = PremiumManagerTypeMock()
		queue = PaymentQueuingMock()
		storeObserver = StoreObserver(queue: queue, premiumManager: premiumManagerMock)
	}

	// MARK: Buy Product

	func testBuyFreeTrial() async throws {
		let product = makeSKProduct(identifier: .thirtyDayTrial, price: 0)
		let expectedDate = Date(timeIntervalSinceNow: 30 * 24 * 60 * 60)
		premiumManagerMock.purchaseResultForReturnValue = .freeTrial(expiresOn: expectedDate)

		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .purchased, payment: payment, transactionDate: Date())
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		let purchaseTransaction = try await storeObserver.buy(product)

		XCTAssertEqual(.freeTrial(expiresOn: expectedDate), purchaseTransaction)
		XCTAssertEqual(1, queue.addPaymentCallsCount)
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount)
	}

	func testBuyFullVersion() async throws {
		try await assertFullVersionUnlockedWhenBuying(product: .fullVersion)
		try await assertFullVersionUnlockedWhenBuying(product: .paidUpgrade)
		try await assertFullVersionUnlockedWhenBuying(product: .freeUpgrade)
	}

	// MARK: Deferred Transactions (Ask to buy)

	/// Only test the approved case as there is no transaction state changes if the transaction gets declined
	/// see https://developer.apple.com/forums/thread/685183
	func testAskToBuy() async throws {
		let product = makeSKProduct(identifier: .thirtyDayTrial, price: 0)
		let expectedDate = Date(timeIntervalSinceNow: 30 * 24 * 60 * 60)
		premiumManagerMock.purchaseResultForReturnValue = .freeTrial(expiresOn: expectedDate)

		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .deferred, payment: payment)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		do {
			_ = try await storeObserver.buy(product)
			XCTFail("Buy did not fail")
		} catch {
			XCTAssertEqual(.deferredTransaction, error as? StoreObserverError)
		}

		XCTAssertEqual(0, queue.finishTransactionCallsCount)

		// Simulate the later approval via fallback delegate
		let fallbackCalledExpectation = XCTestExpectation()
		let fallbackDelegateMock = StoreObserverDelegateMock()
		fallbackDelegateMock.purchaseDidSucceedTransactionClosure = { transaction in
			XCTAssertEqual(.freeTrial(expiresOn: expectedDate), transaction)
			fallbackCalledExpectation.fulfill()
		}
		storeObserver.fallbackDelegate = fallbackDelegateMock

		let payment = SKPayment(product: product)
		let approvedTxn = PaymentTransactionMock(state: .purchased, payment: payment, transactionDate: Date())
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [approvedTxn])

		await fulfillment(of: [fallbackCalledExpectation], timeout: 120.0)
		XCTAssertEqual(1, fallbackDelegateMock.purchaseDidSucceedTransactionCallsCount)
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
	}

	// MARK: Failed Transactions

	func testBuyFailedWithError() async throws {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		let expectedError = NSError(domain: SKErrorDomain, code: SKError.paymentCancelled.rawValue)

		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .failed, payment: payment, error: expectedError)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		do {
			_ = try await storeObserver.buy(product)
			XCTFail("Buy did not fail")
		} catch {
			XCTAssertEqual(expectedError, error as NSError)
		}
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(0, premiumManagerMock.refreshStatusCallsCount)
	}

	func testBuyFailedWithoutError() async throws {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)

		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .failed, payment: payment)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		do {
			_ = try await storeObserver.buy(product)
			XCTFail("Buy did not fail")
		} catch {
			XCTAssertEqual(.missingTransactionError, error as? StoreObserverError)
		}
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(0, premiumManagerMock.refreshStatusCallsCount)
	}

	// MARK: Buy Product Variants

	func testBuyYearlySubscription() async throws {
		let product = makeSKProduct(identifier: .yearlySubscription, price: 11.99)
		premiumManagerMock.purchaseResultForReturnValue = .yearlySubscription

		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .purchased, payment: payment)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		let purchaseTransaction = try await storeObserver.buy(product)

		XCTAssertEqual(.yearlySubscription, purchaseTransaction)
		XCTAssertEqual(1, queue.addPaymentCallsCount)
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount)
	}

	func testBuyUnknownProduct() async throws {
		let product = SKProduct()
		product.setValue("com.unknown.product", forKey: "productIdentifier")
		product.setValue(NSDecimalNumber(value: 9.99), forKey: "price")
		product.setValue(Locale(identifier: "en_US"), forKey: "priceLocale")

		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .purchased, payment: payment)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		let purchaseTransaction = try await storeObserver.buy(product)

		XCTAssertEqual(.unknown, purchaseTransaction)
		XCTAssertEqual(1, queue.addPaymentCallsCount)
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount)
	}

	func testBuyFreeTrialWithNilTransactionDate() async throws {
		let product = makeSKProduct(identifier: .thirtyDayTrial, price: 0)

		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .purchased, payment: payment)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		let purchaseTransaction = try await storeObserver.buy(product)

		XCTAssertEqual(.unknown, purchaseTransaction)
		XCTAssertFalse(premiumManagerMock.grantPurchasedAtCalled)
		XCTAssertEqual(1, queue.addPaymentCallsCount)
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount)
	}

	func testBuyWithoutUnlockReportsNoSuccess() async throws {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		premiumManagerMock.purchaseResultForReturnValue = .unknown
		queue.addPaymentClosure = { [unowned self] payment in
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [PaymentTransactionMock(state: .purchased, payment: payment)])
		}

		let purchaseTransaction = try await storeObserver.buy(product)

		XCTAssertEqual(.unknown, purchaseTransaction)
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
	}

	func testBuyFreeTrialWithOriginalTransaction() async throws {
		let product = makeSKProduct(identifier: .thirtyDayTrial, price: 0)
		let originalDate = Date(timeIntervalSinceNow: -7 * 24 * 60 * 60)
		let expectedDate = Date(timeIntervalSinceNow: 23 * 24 * 60 * 60)
		premiumManagerMock.purchaseResultForReturnValue = .freeTrial(expiresOn: expectedDate)

		queue.addPaymentClosure = { [unowned self] payment in
			let originalTxn = PaymentTransactionMock(state: .purchased, payment: payment, transactionDate: originalDate)
			let txn = PaymentTransactionMock(state: .purchased, payment: payment, transactionDate: Date(), original: originalTxn)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		let purchaseTransaction = try await storeObserver.buy(product)

		XCTAssertEqual(.freeTrial(expiresOn: expectedDate), purchaseTransaction)
		XCTAssertEqual([.thirtyDayTrial], premiumManagerMock.grantPurchasedAtReceivedInvocations.map(\.productIdentifier))
		XCTAssertEqual(originalDate, premiumManagerMock.grantPurchasedAtReceivedArguments?.purchaseDate)
		XCTAssertEqual(1, queue.addPaymentCallsCount)
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount)
	}

	func testBuyGrantsBeforeRefreshAndFinishesAfterIt() async throws {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		var events = [String]()
		premiumManagerMock.grantPurchasedAtClosure = { _, _ in
			events.append("granted")
		}
		premiumManagerMock.refreshStatusClosure = {
			events.append("refreshStarted")
			await Task.yield()
			events.append("refreshFinished")
		}
		queue.finishTransactionClosure = { _ in
			events.append("finished")
		}
		queue.addPaymentClosure = { [unowned self] payment in
			let txn = PaymentTransactionMock(state: .purchased, payment: payment)
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		}

		_ = try await storeObserver.buy(product)
		events.append("fulfilled")

		XCTAssertEqual(["granted", "refreshStarted", "refreshFinished", "finished", "fulfilled"], events)
	}

	// MARK: Restore Transactions

	func testRestoreEndsAfterSyncWhenScanShowsFullVersion() async throws {
		deliverOnRestore([])
		premiumManagerMock.restoreResult = .restoredFullVersion
		for syncError in [nil, StoreKitError.unknown] {
			for productIdentifier in ProductIdentifier.lifetimeProducts.union([.yearlySubscription]) {
				premiumManagerMock.syncWithAppStoreThrowableError = syncError
				premiumManagerMock.refreshStatusScans = [scan([productIdentifier: .entitled(purchaseDate: Date(), originalPurchaseDate: Date())])]
				let result = try await storeObserver.restore()
				XCTAssertEqual(.restoredFullVersion, result, "\(productIdentifier)")
			}
		}
		XCTAssertEqual(4, premiumManagerMock.syncWithAppStoreCallsCount)
		XCTAssertEqual(8, premiumManagerMock.refreshStatusCallsCount)
		XCTAssertFalse(queue.restoreCompletedTransactionsCalled)
	}

	func testCancelledSyncEndsRestore() async {
		premiumManagerMock.syncWithAppStoreThrowableError = StoreKitError.userCancelled
		await assertRestoreThrows { error in
			guard case StoreKitError.userCancelled = error else {
				return false
			}
			return true
		}
		XCTAssertFalse(premiumManagerMock.refreshStatusCalled)
		XCTAssertFalse(queue.restoreCompletedTransactionsCalled)
	}

	func testRestoreWithoutAnyPurchaseReturnsNothing() async throws {
		deliverOnRestore([])
		let result = try await storeObserver.restore()
		XCTAssertEqual(.noRestorablePurchases, result)
		XCTAssertEqual(1, premiumManagerMock.syncWithAppStoreCallsCount)
		XCTAssertEqual(2, premiumManagerMock.refreshStatusCallsCount)
		XCTAssertEqual(1, queue.restoreCompletedTransactionsCallsCount)
	}

	func testRestoreReturnsStoredAccessDespiteErrors() async throws {
		let expectedResult = RestoreTransactionsResult.restoredFreeTrial(expiresOn: Date(timeIntervalSinceNow: 60))
		premiumManagerMock.syncWithAppStoreThrowableError = StoreKitError.unknown
		premiumManagerMock.refreshStatusScans = [scan([.fullVersion: .unverified("invalidSignature")])]
		premiumManagerMock.restoreResult = expectedResult
		deliverOnRestore([], error: SKError(.paymentCancelled))
		let result = try await storeObserver.restore()
		XCTAssertEqual(expectedResult, result)
	}

	func testRestoreThrowsErrorOfSyncBeforeAnyOther() async {
		premiumManagerMock.syncWithAppStoreThrowableError = StoreKitError.unknown
		premiumManagerMock.refreshStatusScans = [scan([.fullVersion: .unverified("invalidSignature")])]
		deliverOnRestore([], error: SKError(.paymentCancelled))
		await assertRestoreThrows { error in
			guard case StoreKitError.unknown = error else {
				return false
			}
			return true
		}
	}

	func testRestoreThrowsForUnverifiedProductInEitherScan() async {
		let unverified = scan([.fullVersion: .unverified("invalidSignature")])
		for scans in [[unverified, scan([:])], [scan([:]), unverified]] {
			premiumManagerMock.refreshStatusCallsCount = 0
			premiumManagerMock.refreshStatusScans = scans
			deliverOnRestore([], error: SKError(.paymentCancelled))
			await assertRestoreThrows { $0 as? PremiumManagerError == .unverifiedEntitlements }
		}
	}

	func testRestoreThrowsErrorOfPaymentQueueWithoutEarlierError() async {
		deliverOnRestore([], error: SKError(.paymentCancelled))
		await assertRestoreThrows { ($0 as? SKError)?.code == .paymentCancelled }
	}

	func testRestoreUnlocksFromDeliveredPurchasesWithoutAlertOrOwnRefresh() async throws {
		let fallbackDelegateMock = StoreObserverDelegateMock()
		storeObserver.fallbackDelegate = fallbackDelegateMock
		premiumManagerMock.purchaseResultForReturnValue = .fullVersion
		premiumManagerMock.grantPurchasedAtClosure = { [unowned self] _, _ in
			premiumManagerMock.restoreResult = .restoredFullVersion
		}
		let purchased = makeTransaction(.purchased, of: .fullVersion)
		let restored = makeTransaction(.restored, of: .paidUpgrade)
		deliverOnRestore([purchased, restored])

		let result = try await storeObserver.restore()

		XCTAssertEqual(.restoredFullVersion, result)
		XCTAssertEqual([.fullVersion, .paidUpgrade], premiumManagerMock.grantPurchasedAtReceivedInvocations.map(\.productIdentifier))
		XCTAssertEqual([purchased, restored], queue.finishTransactionReceivedInvocations)
		XCTAssertEqual(2, premiumManagerMock.refreshStatusCallsCount)
		XCTAssertFalse(fallbackDelegateMock.purchaseDidSucceedTransactionCalled)
	}

	func testRestoreAsksPaymentQueueAlthoughScanShowsTrial() async throws {
		premiumManagerMock.refreshStatusScans = [scan([.thirtyDayTrial: .entitled(purchaseDate: Date(), originalPurchaseDate: Date())])]
		deliverOnRestore([])
		_ = try await storeObserver.restore()
		XCTAssertEqual(1, queue.restoreCompletedTransactionsCallsCount)
	}

	func testLifetimeIsGrantedWithDateOfItsTransaction() async throws {
		let dates = (1 ... 4).map { Date(timeIntervalSince1970: TimeInterval($0)) }
		let originalTransaction = makeTransaction(.purchased, of: .fullVersion, transactionDate: Date(timeIntervalSince1970: 0))
		deliverOnRestore([
			makeTransaction(.purchased, of: .fullVersion, transactionDate: dates[0]),
			makeTransaction(.restored, of: .fullVersion, transactionDate: dates[1], original: originalTransaction)
		])
		_ = try await storeObserver.restore()
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [
			makeTransaction(.purchased, of: .fullVersion, transactionDate: dates[2]),
			makeTransaction(.restored, of: .fullVersion, transactionDate: dates[3], original: originalTransaction)
		])
		await drainMainQueue()
		XCTAssertEqual(dates, premiumManagerMock.grantPurchasedAtReceivedInvocations.map(\.purchaseDate))
	}

	func testRestoreGrantsDeliveredSubscriptionUnlessScanShowsItsEnd() async {
		for state in [ProductState.expired, .revoked(Date()), .unverified("invalidSignature"), .notListed] {
			premiumManagerMock.refreshStatusScans = [scan([.yearlySubscription: state])]
			premiumManagerMock.grantPurchasedAtCallsCount = 0
			queue.finishTransactionCallsCount = 0
			deliverOnRestore([makeTransaction(.restored, of: .yearlySubscription), makeTransaction(.purchased, of: .yearlySubscription)])
			_ = try? await storeObserver.restore()
			let hasEnded = state != .notListed && !state.isUnverified
			XCTAssertEqual(hasEnded ? 0 : 2, premiumManagerMock.grantPurchasedAtCallsCount, "\(state)")
			XCTAssertEqual(2, queue.finishTransactionCallsCount, "\(state)")
		}
	}

	func testRestoreGrantsDeliveredTrialOnlyWithOriginalDate() async throws {
		let originalDate = Date(timeIntervalSinceNow: -7 * 24 * 60 * 60)
		let originalTransaction = makeTransaction(.purchased, of: .thirtyDayTrial, transactionDate: originalDate)
		deliverOnRestore([
			makeTransaction(.purchased, of: .thirtyDayTrial, transactionDate: Date()),
			makeTransaction(.restored, of: .thirtyDayTrial, transactionDate: Date()),
			makeTransaction(.restored, of: .thirtyDayTrial, transactionDate: Date(), original: originalTransaction)
		])
		_ = try await storeObserver.restore()
		XCTAssertEqual([originalDate], premiumManagerMock.grantPurchasedAtReceivedInvocations.map(\.purchaseDate))
		XCTAssertEqual(3, queue.finishTransactionCallsCount)
	}

	func testPurchaseArrivingDuringSyncUnlocksWithoutAlert() async throws {
		let fallbackDelegateMock = StoreObserverDelegateMock()
		storeObserver.fallbackDelegate = fallbackDelegateMock
		premiumManagerMock.purchaseResultForReturnValue = .fullVersion
		let finishedExpectation = XCTestExpectation()
		queue.finishTransactionClosure = { _ in
			finishedExpectation.fulfill()
		}
		premiumManagerMock.syncWithAppStoreClosure = { [unowned self] in
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [makeTransaction(.purchased, of: .fullVersion)])
			await drainMainQueue()
		}
		deliverOnRestore([])

		_ = try await storeObserver.restore()
		await fulfillment(of: [finishedExpectation], timeout: 120.0)
		XCTAssertEqual(1, premiumManagerMock.grantPurchasedAtCallsCount)
		XCTAssertFalse(fallbackDelegateMock.purchaseDidSucceedTransactionCalled)

		let alertExpectation = XCTestExpectation()
		fallbackDelegateMock.purchaseDidSucceedTransactionClosure = { _ in
			alertExpectation.fulfill()
		}
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [makeTransaction(.purchased, of: .fullVersion)])
		await fulfillment(of: [alertExpectation], timeout: 120.0)
	}

	func testPurchaseArrivingDuringLastScanShowsNoAlertAfterRestore() async throws {
		let fallbackDelegateMock = StoreObserverDelegateMock()
		storeObserver.fallbackDelegate = fallbackDelegateMock
		premiumManagerMock.purchaseResultForReturnValue = .fullVersion
		let gates = [OneShotSignal<Void>(), OneShotSignal<Void>()]
		let refreshesStarted = [XCTestExpectation(), XCTestExpectation()]
		premiumManagerMock.refreshStatusClosure = { [unowned self] in
			let index = premiumManagerMock.refreshStatusCallsCount - 2
			if gates.indices.contains(index) {
				refreshesStarted[index].fulfill()
				try? await gates[index].value
			}
		}
		let finishedExpectation = XCTestExpectation()
		queue.finishTransactionClosure = { _ in
			finishedExpectation.fulfill()
		}
		deliverOnRestore([])
		let storeObserver: StoreObserver = self.storeObserver
		let restore = Task {
			try await storeObserver.restore()
		}
		await fulfillment(of: [refreshesStarted[0]], timeout: 120.0)
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [makeTransaction(.purchased, of: .fullVersion)])
		await fulfillment(of: [refreshesStarted[1]], timeout: 120.0)
		gates[0].fulfill(())
		_ = try await restore.value
		gates[1].fulfill(())
		await fulfillment(of: [finishedExpectation], timeout: 120.0)
		XCTAssertFalse(fallbackDelegateMock.purchaseDidSucceedTransactionCalled)
	}

	func testBuyDuringPaymentQueueRestoreStillReportsItsPurchase() async throws {
		let storeObserver: StoreObserver = self.storeObserver
		premiumManagerMock.purchaseResultForReturnValue = .yearlySubscription
		premiumManagerMock.refreshStatusScans = [scan([.yearlySubscription: .expired])]
		let restoreStarted = XCTestExpectation()
		queue.restoreCompletedTransactionsClosure = {
			restoreStarted.fulfill()
		}
		queue.addPaymentClosure = { [unowned self] payment in
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [PaymentTransactionMock(state: .purchased, payment: payment)])
		}
		let restore = Task {
			try await storeObserver.restore()
		}
		await fulfillment(of: [restoreStarted], timeout: 120.0)

		let purchaseTransaction = try await storeObserver.buy(makeSKProduct(identifier: .yearlySubscription, price: 11.99))

		XCTAssertEqual(.yearlySubscription, purchaseTransaction)
		XCTAssertEqual(1, premiumManagerMock.grantPurchasedAtCallsCount)
		storeObserver.paymentQueueRestoreCompletedTransactionsFinished(dummyQueue)
		_ = try await restore.value
	}

	func testOverlappingRestoresShareOneResult() async throws {
		let storeObserver: StoreObserver = self.storeObserver
		let restoreStarted = XCTestExpectation()
		queue.restoreCompletedTransactionsClosure = {
			restoreStarted.fulfill()
		}
		let firstRestore = Task {
			try await storeObserver.restore()
		}
		await fulfillment(of: [restoreStarted], timeout: 120.0)
		let secondRestore = Task {
			try await storeObserver.restore()
		}
		await drainMainQueue()
		premiumManagerMock.restoreResult = .restoredFullVersion
		storeObserver.paymentQueueRestoreCompletedTransactionsFinished(dummyQueue)

		let results = try await[firstRestore.value, secondRestore.value]

		XCTAssertEqual([.restoredFullVersion, .restoredFullVersion], results)
		XCTAssertEqual(1, premiumManagerMock.syncWithAppStoreCallsCount)
		XCTAssertEqual(1, queue.restoreCompletedTransactionsCallsCount)
	}

	func testRestoreRunsAgainAfterFailedOne() async throws {
		deliverOnRestore([], error: SKError(.unknown))
		await assertRestoreThrows { ($0 as? SKError)?.code == .unknown }
		deliverOnRestore([])
		let result = try await storeObserver.restore()
		XCTAssertEqual(.noRestorablePurchases, result)
		XCTAssertEqual(2, premiumManagerMock.syncWithAppStoreCallsCount)
		XCTAssertEqual(2, queue.restoreCompletedTransactionsCallsCount)
	}

	func testRestoreWithAlwaysPremiumManagerSkipsPaymentQueue() async throws {
		storeObserver = StoreObserver(queue: queue, premiumManager: AlwaysPremiumManager())
		deliverOnRestore([])
		let result = try await storeObserver.restore()
		XCTAssertEqual(.restoredFullVersion, result)
		XCTAssertFalse(queue.restoreCompletedTransactionsCalled)
	}

	// MARK: Stored Access

	func testBuyStoresUnlockBeforeFinishingAlthoughScanListsNothing() async throws {
		for productIdentifier in ProductIdentifier.allCases {
			let (settings, _) = useRealPremiumManager(with: scan([:]))
			let isUnlocked = {
				settings.fullVersionUnlocked || settings.hasRunningSubscription || settings.trialExpirationDate != nil
			}
			var wasUnlockedWhenFinished = false
			queue.finishTransactionClosure = { _ in
				wasUnlockedWhenFinished = isUnlocked()
			}
			queue.addPaymentClosure = { [unowned self] payment in
				storeObserver.paymentQueue(dummyQueue, updatedTransactions: [PaymentTransactionMock(state: .purchased, payment: payment, transactionDate: Date())])
			}

			let purchaseTransaction = try await storeObserver.buy(makeSKProduct(identifier: productIdentifier, price: 11.99))

			XCTAssertNotEqual(.unknown, purchaseTransaction, "\(productIdentifier)")
			XCTAssertTrue(wasUnlockedWhenFinished, "\(productIdentifier)")
			XCTAssertTrue(isUnlocked(), "\(productIdentifier)")
		}
	}

	func testRestoreUnlocksFromPaymentQueueAndWaitsForLastScan() async throws {
		let (settings, source) = useRealPremiumManager(with: scan([.fullVersion: .unverified("invalidDeviceVerification")]))
		let gate = OneShotSignal<Void>()
		source.currentEntitlementsGates = [1: gate]
		let lastScanStarted = XCTestExpectation()
		source.currentEntitlementsClosure = { callIndex in
			if callIndex == 1 {
				lastScanStarted.fulfill()
			}
		}
		let storeObserver: StoreObserver = self.storeObserver
		deliverOnRestore([makeTransaction(.purchased, of: .fullVersion, transactionDate: Date())])
		var hasEnded = false
		let restore = Task {
			defer {
				hasEnded = true
			}
			return try await storeObserver.restore()
		}
		await fulfillment(of: [lastScanStarted], timeout: 120.0)
		await drainMainQueue()
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertFalse(hasEnded)

		gate.fulfill(())
		let result = try await restore.value
		XCTAssertEqual(.restoredFullVersion, result)
	}

	func testSilenceKeepsStoredAccessThroughRestore() async throws {
		let (settings, _) = useRealPremiumManager(with: scan([:]))
		let trialExpirationDate = Date.distantFuture
		settings.trialExpirationDate = trialExpirationDate
		deliverOnRestore([])
		var result = try await storeObserver.restore()
		XCTAssertEqual(.restoredFreeTrial(expiresOn: trialExpirationDate), result)

		settings.fullVersionUnlocked = true
		result = try await storeObserver.restore()
		XCTAssertEqual(.restoredFullVersion, result)
		XCTAssertTrue(settings.fullVersionUnlocked)
		XCTAssertEqual(trialExpirationDate, settings.trialExpirationDate)
	}

	func testPurchaseRefundedMeanwhileReportsNoSuccess() async throws {
		let purchaseDate = Date(timeIntervalSinceNow: -60)
		let (settings, _) = useRealPremiumManager(with: scan([.fullVersion: .revoked(purchaseDate + 1)]))
		queue.addPaymentClosure = { [unowned self] payment in
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [PaymentTransactionMock(state: .purchased, payment: payment, transactionDate: purchaseDate)])
		}
		let purchaseTransaction = try await storeObserver.buy(makeSKProduct(identifier: .fullVersion, price: 11.99))
		XCTAssertEqual(.unknown, purchaseTransaction)
		XCTAssertFalse(settings.fullVersionUnlocked)
	}

	func testPurchaseDeliveredAfterItsRefundStaysLockedWithoutAlert() async {
		let purchaseDate = Date(timeIntervalSinceNow: -60)
		let (settings, source) = useRealPremiumManager(with: scan([.fullVersion: .revoked(purchaseDate + 1)]))
		let fallbackDelegateMock = StoreObserverDelegateMock()
		storeObserver.fallbackDelegate = fallbackDelegateMock
		for _ in 0 ..< 2 {
			let finishedExpectation = XCTestExpectation()
			queue.finishTransactionClosure = { _ in
				finishedExpectation.fulfill()
			}
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [makeTransaction(.purchased, of: .fullVersion, transactionDate: purchaseDate)])
			await fulfillment(of: [finishedExpectation], timeout: 120.0)
			XCTAssertFalse(settings.fullVersionUnlocked)
			XCTAssertFalse(fallbackDelegateMock.purchaseDidSucceedTransactionCalled)
			source.currentEntitlementsScans = [scan([:])]
		}
	}

	// MARK: Support Log

	func testPurchaseIsLoggedAsErrorOnlyWhenScanDoesNotShowIt() async throws {
		queue.addPaymentClosure = { [unowned self] payment in
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: [PaymentTransactionMock(state: .purchased, payment: payment)])
		}
		for (state, expectedCount) in [(ProductState.unverified("invalidSignature"), 1), (.entitled(purchaseDate: Date(), originalPurchaseDate: Date()), 0)] {
			premiumManagerMock.refreshStatusScans = [scan([.fullVersion: state])]
			let messages = try await errorMessages {
				_ = try await storeObserver.buy(makeSKProduct(identifier: .fullVersion, price: 11.99))
			}
			XCTAssertEqual(expectedCount, messages.count, "\(state)")
			XCTAssertTrue(messages.allSatisfy { $0.contains(premiumManagerMock.refreshStatusScans[0].summary) }, "\(state)")
		}
	}

	func testRestoreThroughPaymentQueueIsLoggedAsOneError() async throws {
		premiumManagerMock.syncWithAppStoreThrowableError = StoreKitError.unknown
		premiumManagerMock.restoreResult = .restoredFullVersion
		let scans = [scan([.fullVersion: .unverified("invalidSignature")]), scan([.fullVersion: .notListed])]
		premiumManagerMock.refreshStatusScans = scans
		deliverOnRestore([], error: SKError(.unknown))
		let messages = try await errorMessages {
			_ = try await storeObserver.restore()
		}
		let message = try XCTUnwrap(messages.first)
		XCTAssertEqual(1, messages.count)
		for part in [scans[0].summary, scans[1].summary, "StoreKitError", SKErrorDomain] {
			XCTAssertTrue(message.contains(part), part)
		}
	}

	// MARK: Restored Transactions

	func testRestoredTransactionsViaUpdatedTransactions() async {
		let product1 = makeSKProduct(identifier: .fullVersion, price: 11.99)
		let product2 = makeSKProduct(identifier: .yearlySubscription, price: 11.99)
		let txn1 = PaymentTransactionMock(state: .restored, payment: SKPayment(product: product1))
		let txn2 = PaymentTransactionMock(state: .restored, payment: SKPayment(product: product2))
		let finishedExpectation = XCTestExpectation()
		finishedExpectation.expectedFulfillmentCount = 2
		queue.finishTransactionClosure = { _ in
			finishedExpectation.fulfill()
		}

		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn1, txn2])
		await fulfillment(of: [finishedExpectation], timeout: 120.0)

		XCTAssertEqual(2, queue.finishTransactionCallsCount)
		XCTAssertTrue(queue.finishTransactionReceivedInvocations.contains(where: { $0 === txn1 }))
		XCTAssertTrue(queue.finishTransactionReceivedInvocations.contains(where: { $0 === txn2 }))
		XCTAssertEqual([.fullVersion, .yearlySubscription], premiumManagerMock.grantPurchasedAtReceivedInvocations.map(\.productIdentifier))
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount)
	}

	// MARK: Entitlement Revocation

	func testDidRevokeEntitlements() async {
		let refreshedExpectation = XCTestExpectation()
		premiumManagerMock.refreshStatusClosure = {
			refreshedExpectation.fulfill()
		}
		storeObserver.paymentQueue(dummyQueue, didRevokeEntitlementsForProductIdentifiers: [ProductIdentifier.fullVersion.rawValue])
		await fulfillment(of: [refreshedExpectation], timeout: 120.0)
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount)
	}

	// MARK: Unsolicited Transaction Callbacks

	func testFailedTransactionWithoutRunningPayment() async {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		let txn = PaymentTransactionMock(state: .failed, payment: SKPayment(product: product))
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		await drainMainQueue()
		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertEqual(0, premiumManagerMock.refreshStatusCallsCount)
	}

	func testDeferredTransactionWithoutRunningPayment() async {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		let txn = PaymentTransactionMock(state: .deferred, payment: SKPayment(product: product))
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		await drainMainQueue()
		XCTAssertEqual(0, queue.finishTransactionCallsCount)
		XCTAssertEqual(0, premiumManagerMock.refreshStatusCallsCount)
	}

	func testUnsolicitedYearlySubscriptionIsFinishedWithoutFallback() async {
		let fallbackDelegateMock = StoreObserverDelegateMock()
		storeObserver.fallbackDelegate = fallbackDelegateMock
		premiumManagerMock.purchaseResultForReturnValue = .yearlySubscription
		let finishedExpectation = XCTestExpectation()
		queue.finishTransactionClosure = { _ in
			finishedExpectation.fulfill()
		}
		let product = makeSKProduct(identifier: .yearlySubscription, price: 11.99)
		let txn = PaymentTransactionMock(state: .purchased, payment: SKPayment(product: product))

		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		await fulfillment(of: [finishedExpectation], timeout: 120.0)

		XCTAssertEqual(1, queue.finishTransactionCallsCount)
		XCTAssertFalse(fallbackDelegateMock.purchaseDidSucceedTransactionCalled)
	}

	func testUnsolicitedFullVersionCallsFallbackOnce() async {
		let fallbackDelegateMock = StoreObserverDelegateMock()
		storeObserver.fallbackDelegate = fallbackDelegateMock
		premiumManagerMock.purchaseResultForReturnValue = .fullVersion
		let finishedExpectation = XCTestExpectation()
		queue.finishTransactionClosure = { _ in
			finishedExpectation.fulfill()
		}
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		let txn = PaymentTransactionMock(state: .purchased, payment: SKPayment(product: product))

		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		await fulfillment(of: [finishedExpectation], timeout: 120.0)

		XCTAssertEqual(1, fallbackDelegateMock.purchaseDidSucceedTransactionCallsCount)
		XCTAssertEqual(.fullVersion, fallbackDelegateMock.purchaseDidSucceedTransactionReceivedTransaction)
	}

	func testUnsolicitedPurchaseDuringRefreshDoesNotFulfillLaterBuy() async throws {
		let storeObserver: StoreObserver = self.storeObserver
		let product = makeSKProduct(identifier: .yearlySubscription, price: 11.99)
		let refreshGate = OneShotSignal<Void>()
		var refreshCount = 0
		premiumManagerMock.refreshStatusClosure = {
			refreshCount += 1
			if refreshCount == 1 {
				try? await refreshGate.value
			}
		}
		let unsolicitedFinished = XCTestExpectation()
		unsolicitedFinished.assertForOverFulfill = false
		queue.finishTransactionClosure = { _ in
			unsolicitedFinished.fulfill()
		}
		let paymentAdded = XCTestExpectation()
		queue.addPaymentClosure = { _ in
			paymentAdded.fulfill()
		}

		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [PaymentTransactionMock(state: .purchased, payment: SKPayment(product: product))])
		await drainMainQueue()
		let buy = Task {
			try await storeObserver.buy(product)
		}
		await fulfillment(of: [paymentAdded], timeout: 120.0)
		refreshGate.fulfill(())
		await fulfillment(of: [unsolicitedFinished], timeout: 120.0)

		let declinedPayment = try XCTUnwrap(queue.addPaymentReceivedPayment)
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [PaymentTransactionMock(state: .failed, payment: declinedPayment)])
		await XCTAssertThrowsAsyncError(try await buy.value)
	}

	func testRemovedTransactions() {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		let txn = PaymentTransactionMock(state: .purchased, payment: SKPayment(product: product))
		storeObserver.paymentQueue(dummyQueue, removedTransactions: [txn])
		XCTAssertEqual(0, queue.finishTransactionCallsCount)
		XCTAssertEqual(0, premiumManagerMock.refreshStatusCallsCount)
	}

	func testPurchasingTransactionIsNoOp() async {
		let product = makeSKProduct(identifier: .fullVersion, price: 11.99)
		let txn = PaymentTransactionMock(state: .purchasing, payment: SKPayment(product: product))
		storeObserver.paymentQueue(dummyQueue, updatedTransactions: [txn])
		await drainMainQueue()
		XCTAssertEqual(0, queue.finishTransactionCallsCount)
		XCTAssertEqual(0, premiumManagerMock.refreshStatusCallsCount)
	}

	// MARK: - Internal

	private func drainMainQueue() async {
		await withCheckedContinuation { continuation in
			DispatchQueue.main.async {
				continuation.resume()
			}
		}
	}

	private func scan(_ states: [ProductIdentifier: ProductState]) -> EntitlementScan {
		return EntitlementScan(states: states)
	}

	private func deliverOnRestore(_ transactions: [SKPaymentTransaction], error: Error? = nil) {
		queue.restoreCompletedTransactionsClosure = { [unowned self] in
			storeObserver.paymentQueue(dummyQueue, updatedTransactions: transactions)
			if let error {
				storeObserver.paymentQueue(dummyQueue, restoreCompletedTransactionsFailedWithError: error)
			} else {
				storeObserver.paymentQueueRestoreCompletedTransactionsFinished(dummyQueue)
			}
		}
	}

	private func useRealPremiumManager(with scan: EntitlementScan) -> (settings: CryptomatorSettingsMock, source: EntitlementSourceMock) {
		let settings = CryptomatorSettingsMock()
		let source = EntitlementSourceMock()
		source.currentEntitlementsScans = [scan]
		storeObserver = StoreObserver(queue: queue, premiumManager: PremiumManager(cryptomatorSettings: settings, entitlementSource: source))
		return (settings, source)
	}

	/// Only the error lines that name the full version, because the test host can log other errors meanwhile.
	private func errorMessages(during operation: () async throws -> Void) async throws -> [String] {
		let logger = CapturingLogger()
		DDLog.add(logger)
		defer {
			DDLog.remove(logger)
		}
		try await operation()
		DDLog.flushLog()
		return logger.messages(with: .error).filter { $0.contains(ProductIdentifier.fullVersion.rawValue) }
	}

	private func assertRestoreThrows(file: StaticString = #filePath, line: UInt = #line, _ isExpected: (Error) -> Bool) async {
		do {
			let result = try await storeObserver.restore()
			XCTFail("Restore returned \(result)", file: file, line: line)
		} catch {
			XCTAssertTrue(isExpected(error), "Unexpected error: \(error)", file: file, line: line)
		}
	}

	private func makeTransaction(_ state: SKPaymentTransactionState, of identifier: ProductIdentifier, transactionDate: Date? = nil, original: SKPaymentTransaction? = nil) -> PaymentTransactionMock {
		return PaymentTransactionMock(state: state, payment: SKPayment(product: makeSKProduct(identifier: identifier, price: 11.99)), transactionDate: transactionDate, original: original)
	}

	private func makeSKProduct(identifier: ProductIdentifier, price: NSDecimalNumber, locale: Locale = Locale(identifier: "en_US")) -> SKProduct {
		let product = SKProduct()
		product.setValue(identifier.rawValue, forKey: "productIdentifier")
		product.setValue(price, forKey: "price")
		product.setValue(locale, forKey: "priceLocale")
		return product
	}

	private func assertFullVersionUnlockedWhenBuying(product identifier: ProductIdentifier, file: StaticString = #filePath, line: UInt = #line) async throws {
		let product = makeSKProduct(identifier: identifier, price: 11.99)
		let premiumManagerMock = PremiumManagerTypeMock()
		premiumManagerMock.purchaseResultForReturnValue = .fullVersion
		let queue = PaymentQueuingMock()
		let storeObserver = StoreObserver(queue: queue, premiumManager: premiumManagerMock)

		queue.addPaymentClosure = { payment in
			let txn = PaymentTransactionMock(state: .purchased, payment: payment)
			storeObserver.paymentQueue(self.dummyQueue, updatedTransactions: [txn])
		}

		let purchaseTransaction = try await storeObserver.buy(product)

		XCTAssertEqual(.fullVersion, purchaseTransaction, file: file, line: line)
		XCTAssertEqual([identifier], premiumManagerMock.grantPurchasedAtReceivedInvocations.map(\.productIdentifier), file: file, line: line)
		XCTAssertEqual(1, queue.addPaymentCallsCount, file: file, line: line)
		XCTAssertEqual(1, queue.finishTransactionCallsCount, file: file, line: line)
		XCTAssertEqual(1, premiumManagerMock.refreshStatusCallsCount, file: file, line: line)
	}
}

private class StoreObserverDelegateMock: StoreObserverDelegate {
	// MARK: - purchaseDidSucceed

	var purchaseDidSucceedTransactionCallsCount = 0
	var purchaseDidSucceedTransactionCalled: Bool {
		purchaseDidSucceedTransactionCallsCount > 0
	}

	var purchaseDidSucceedTransactionReceivedTransaction: PurchaseTransaction?
	var purchaseDidSucceedTransactionReceivedInvocations: [PurchaseTransaction] = []
	var purchaseDidSucceedTransactionClosure: ((PurchaseTransaction) -> Void)?

	func purchaseDidSucceed(transaction: PurchaseTransaction) {
		purchaseDidSucceedTransactionCallsCount += 1
		purchaseDidSucceedTransactionReceivedTransaction = transaction
		purchaseDidSucceedTransactionReceivedInvocations.append(transaction)
		purchaseDidSucceedTransactionClosure?(transaction)
	}
}
