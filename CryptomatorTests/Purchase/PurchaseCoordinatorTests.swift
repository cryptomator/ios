//
//  PurchaseCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class PurchaseCoordinatorTests: XCTestCase {
	private let showAlerts: [(PurchaseCoordinator) -> Void] = [
		{ $0.freeTrialStarted(expirationDate: Date()) },
		{ $0.fullVersionPurchased() },
		{ $0.handleRestoreResult(.restoredFullVersion) }
	]
	private var window: UIWindow!
	private var navigationController: UINavigationController!

	override func setUp() async throws {
		try await super.setUp()
		navigationController = UINavigationController(rootViewController: UIViewController())
		window = try showInWindow(navigationController)
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		navigationController = nil
		try await super.tearDown()
	}

	func testAnsweredAlertClosesPurchase() async throws {
		for showAlert in showAlerts {
			let coordinator = PurchaseCoordinatorStub(navigationController: navigationController)
			showAlert(coordinator)
			try await waitForPresentedViewController(of: navigationController)
			let okAction = try XCTUnwrap((navigationController.presentedViewController as? UIAlertController)?.actions.first)

			okAction.trigger()

			try await waitUntil { coordinator.closeCallsCount == 1 }
			try await dismissAlert(of: navigationController)
		}
	}

	func testSubscriptionCancelGuideClosesPurchaseWhenAnswered() async throws {
		setRunningSubscription()
		let coordinator = PurchaseCoordinatorStub(navigationController: navigationController)
		coordinator.fullVersionPurchased(transaction: .fullVersion)
		let thankYouAlert = try await dismissAlert(of: navigationController)
		try XCTUnwrap(thankYouAlert.actions.first).trigger()

		let cancelGuide = try await dismissAlert(of: navigationController)
		XCTAssertEqual(LocalizedString.getValue("purchase.lifetime.subscriptionCancelGuide.alert.title"), cancelGuide.title)
		XCTAssertEqual(0, coordinator.closeCallsCount)
		try XCTUnwrap(cancelGuide.actions.first { $0.style == .cancel }).trigger()

		try await waitUntil { coordinator.closeCallsCount == 1 }
	}

	func testRefusedSubscriptionCancelGuideKeepsPurchaseOpen() async throws {
		setRunningSubscription()
		try await assertPurchaseStaysOpen({ $0.fullVersionPurchased(transaction: .fullVersion) }, whenTapping: "common.button.ok")
	}

	func testRestoreWithoutPurchaseKeepsPurchaseOpen() async throws {
		try await assertPurchaseStaysOpen({ $0.handleRestoreResult(.noRestorablePurchases) }, whenTapping: "common.button.ok")
	}

	func testRefusedAlertKeepsPurchaseAndOtherAlertOpen() async throws {
		let otherAlert = UIAlertController(title: "Thank You", message: nil, preferredStyle: .alert)
		navigationController.present(otherAlert, animated: false)
		try await waitForPresentedViewController(of: navigationController)
		for showAlert in showAlerts {
			var coordinator: PurchaseCoordinatorStub? = PurchaseCoordinatorStub(navigationController: navigationController)
			var closeCallsCount = 0
			coordinator?.onClose = { closeCallsCount += 1 }
			weak let runningCoordinator = coordinator
			try showAlert(XCTUnwrap(coordinator))
			coordinator = nil
			XCTAssertNotNil(runningCoordinator)

			// The flow holds its coordinator until it ends.
			try await waitUntil { runningCoordinator == nil }

			XCTAssertEqual(0, closeCallsCount)
			XCTAssertIdentical(otherAlert, navigationController.presentedViewController)
		}
	}

	/// Leaves the tapped alert on screen, so UIKit refuses any alert that follows.
	private func assertPurchaseStaysOpen(_ showAlert: (PurchaseCoordinator) -> Void, whenTapping buttonKey: String, file: StaticString = #filePath, line: UInt = #line) async throws {
		var coordinator: PurchaseCoordinatorStub? = PurchaseCoordinatorStub(navigationController: navigationController)
		var closeCallsCount = 0
		coordinator?.onClose = { closeCallsCount += 1 }
		weak let runningCoordinator = coordinator
		try showAlert(XCTUnwrap(coordinator))
		coordinator = nil
		try await waitForPresentedViewController(of: navigationController)
		let alertController = try XCTUnwrap(navigationController.presentedViewController as? UIAlertController)
		XCTAssertNotNil(runningCoordinator, file: file, line: line)

		try XCTUnwrap(alertController.actions.first { $0.title == LocalizedString.getValue(buttonKey) }).trigger()

		try await waitUntil({ runningCoordinator == nil }, file: file, line: line)
		XCTAssertEqual(0, closeCallsCount, file: file, line: line)
	}

	private func setRunningSubscription() {
		let hasRunningSubscription = CryptomatorUserDefaults.shared.hasRunningSubscription
		CryptomatorUserDefaults.shared.hasRunningSubscription = true
		addTeardownBlock {
			CryptomatorUserDefaults.shared.hasRunningSubscription = hasRunningSubscription
		}
	}
}

private class PurchaseCoordinatorStub: PurchaseCoordinator {
	private(set) var closeCallsCount = 0
	var onClose: (() -> Void)?

	override func close() {
		closeCallsCount += 1
		onClose?()
	}
}
