//
//  PurchaseAlertTests.swift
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
class PurchaseAlertTests: XCTestCase {
	func testRestoreWithoutPurchaseOffersContactSupport() async throws {
		let viewController = UIViewController()
		let window = try showInWindow(viewController)
		let contactSupport = LocalizedString.getValue("upgrade.notEligible.alert.contactSupport")
		let ok = LocalizedString.getValue("common.button.ok")
		for (buttonTitle, expectedContactSupportCallsCount) in [(contactSupport, 1), (ok, 0)] {
			var contactSupportCallsCount = 0
			let alertTask = Task {
				await PurchaseAlert.showForRestoreResult(.noRestorablePurchases, eligibleForUpgrade: false, onContactSupport: { contactSupportCallsCount += 1 }, on: viewController)
			}
			let alertController = try await dismissAlert(of: viewController)
			XCTAssertEqual([contactSupport, ok], alertController.actions.map(\.title))
			XCTAssertEqual(ok, alertController.preferredAction?.title)

			try XCTUnwrap(alertController.actions.first { $0.title == buttonTitle }).trigger()

			let wasAnswered = await alertTask.value
			XCTAssert(wasAnswered)
			XCTAssertEqual(expectedContactSupportCallsCount, contactSupportCallsCount)
		}
		window.isHidden = true
	}

	func testPurchaseDespiteSubscriptionNeedsConfirmation() async throws {
		let viewController = UIViewController()
		let window = try showInWindow(viewController)
		for (buttonKey, expectedToContinue) in [("common.button.cancel", false), ("common.button.confirm", true)] {
			let alertTask = Task {
				await PurchaseAlert.showForSubscriptionWarning(on: viewController)
			}
			let alertController = try await dismissAlert(of: viewController)

			try XCTUnwrap(alertController.actions.first { $0.title == LocalizedString.getValue(buttonKey) }).trigger()

			let continues = await alertTask.value
			XCTAssertEqual(expectedToContinue, continues, buttonKey)
		}
		window.isHidden = true

		let continuesAfterRefusal = await PurchaseAlert.showForSubscriptionWarning(on: UIViewController())
		XCTAssertFalse(continuesAfterRefusal)
	}
}
