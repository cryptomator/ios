//
//  AwaitedAlertTests.swift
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
class AwaitedAlertTests: XCTestCase {
	private var window: UIWindow!
	private var viewController: UIViewController!

	override func setUp() async throws {
		try await super.setUp()
		viewController = UIViewController()
		window = try showInWindow(viewController)
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		viewController = nil
		try await super.tearDown()
	}

	func testTappedButtonEndsAlertWithItsValue() async throws {
		for (index, value) in ["first", "second"].enumerated() {
			let task = presentAlert(on: viewController)
			try await waitForPresentedViewController(of: viewController)
			let alertController = try XCTUnwrap(viewController.presentedViewController as? UIAlertController)
			XCTAssertEqual(["A", "B"], alertController.actions.map(\.title))
			XCTAssertEqual("B", alertController.preferredAction?.title)

			alertController.actions[index].trigger()

			let tappedValue = await task.value
			XCTAssertEqual(value, tappedValue)
			try await dismissAlert(of: viewController)
		}
	}

	func testRefusedAlertEnds() async throws {
		let sheet = UIViewController()
		viewController.present(sheet, animated: false)
		try await waitForPresentedViewController(of: viewController)

		for refusingViewController in try [UIViewController(), XCTUnwrap(viewController)] {
			try await assertEndsWithoutValue(presentAlert(on: refusingViewController))
		}
		XCTAssertIdentical(sheet, viewController.presentedViewController)
	}

	func testAlertEndsWhenCodeClosesIt() async throws {
		let sheet = UIViewController()
		viewController.present(sheet, animated: false)
		try await waitForPresentedViewController(of: viewController)
		for (presentingViewController, dismiss) in [(sheet, { sheet.dismiss(animated: true) }), (sheet, { self.viewController.dismiss(animated: true) })] {
			let task = presentAlert(on: presentingViewController)
			try await waitForPresentedViewController(of: presentingViewController)
			XCTAssert(presentingViewController.presentedViewController is UIAlertController)

			dismiss()

			try await assertEndsWithoutValue(task)
			try await waitUntil { presentingViewController.presentedViewController == nil }
		}
		try await waitUntil { viewController.presentedViewController == nil }
	}

	private func presentAlert(on viewController: UIViewController) -> Task<String?, Never> {
		return Task {
			await viewController.presentAlert(title: "Title", message: "Message", buttons: [AlertButton(title: "A", style: .cancel, value: "first"), AlertButton(title: "B", style: .default, value: "second", isPreferred: true)])
		}
	}

	private func assertEndsWithoutValue(_ task: Task<String?, Never>, file: StaticString = #filePath, line: UInt = #line) async throws {
		var hasEnded = false
		Task {
			let tappedValue = await task.value
			XCTAssertNil(tappedValue, file: file, line: line)
			hasEnded = true
		}
		try await waitUntil({ hasEnded }, file: file, line: line)
	}
}
