//
//  RecoveryKeyViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class RecoveryKeyViewControllerTests: XCTestCase {
	private var window: UIWindow!
	private var navigationController: UINavigationController!

	override func setUp() async throws {
		try await super.setUp()
		window = try UIWindow(windowScene: XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
		navigationController = UINavigationController()
		window.rootViewController = navigationController
		window.makeKeyAndVisible()
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		navigationController = nil
		try await super.tearDown()
	}

	func testWindowIsCoveredWhileSceneIsInactive() {
		navigationController.setViewControllers([createViewController(remindsToSave: true)], animated: false)
		window.layoutIfNeeded()
		let uncoveredSubviews = window.subviews

		NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: window.windowScene)
		XCTAssertEqual(uncoveredSubviews.count + 1, window.subviews.count)
		XCTAssertEqual(window.bounds, window.subviews.last?.frame)
		XCTAssertEqual(1.0, window.subviews.last?.backgroundColor?.resolvedColor(with: window.traitCollection).cgColor.alpha)

		NotificationCenter.default.post(name: UIScene.didActivateNotification, object: window.windowScene)
		XCTAssertEqual(uncoveredSubviews, window.subviews)
	}

	func testLeavingScreenWhileSceneIsInactiveUncoversWindow() {
		navigationController.setViewControllers([createViewController(remindsToSave: true)], animated: false)
		window.layoutIfNeeded()
		let uncoveredSubviews = window.subviews
		NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: window.windowScene)

		navigationController.setViewControllers([UIViewController()], animated: false)
		window.layoutIfNeeded()

		XCTAssertEqual(uncoveredSubviews, window.subviews)
	}

	func testSheetCannotBeSwipedDownOnlyWhileRemindingToSave() {
		navigationController.setViewControllers([createViewController(remindsToSave: true)], animated: false)
		window.layoutIfNeeded()
		XCTAssert(navigationController.isModalInPresentation)

		navigationController.setViewControllers([createViewController(remindsToSave: false)], animated: false)
		window.layoutIfNeeded()
		XCTAssertFalse(navigationController.isModalInPresentation)
	}

	func testDoneWithoutSavingRemindsInsteadOfFinishing() async throws {
		var isDone = false
		let viewController = createViewController(remindsToSave: true, onDone: { isDone = true })
		navigationController.setViewControllers([viewController], animated: false)
		window.layoutIfNeeded()

		viewController.done()

		try await waitUntil { navigationController.presentedViewController is UIAlertController }
		XCTAssertFalse(isDone)
	}

	func testDoneFinishesWithoutReminder() {
		var isDone = false
		let viewController = createViewController(remindsToSave: false, onDone: { isDone = true })
		navigationController.setViewControllers([viewController], animated: false)
		window.layoutIfNeeded()

		viewController.done()

		XCTAssert(isDone)
		XCTAssertNil(navigationController.presentedViewController)
	}

	private func createViewController(remindsToSave: Bool, onDone: @escaping () -> Void = {}) -> RecoveryKeyViewController {
		let viewModel = RecoveryKeyViewModel(vaultName: "Vault", recoveryKey: "ad at assume", doneButtonTitle: "Next", remindsToSave: remindsToSave)
		return RecoveryKeyViewController(viewModel: viewModel, onDone: onDone)
	}
}
