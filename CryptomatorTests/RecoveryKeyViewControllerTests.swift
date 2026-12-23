//
//  RecoveryKeyViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Dependencies
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class RecoveryKeyViewControllerTests: XCTestCase {
	private var window: UIWindow!
	private var navigationController: UINavigationController!

	override func setUp() async throws {
		try await super.setUp()
		navigationController = UINavigationController()
		window = try showInWindow(navigationController)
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

	func testFailedSaveShowsAlertAndStillReminds() async throws {
		let passwordSaverMock = PasswordSaverMock()
		passwordSaverMock.saveThrowableError = CocoaError(.featureUnsupported)
		var isDone = false
		let viewController = createViewController(remindsToSave: true, passwordSaver: passwordSaverMock, onDone: { isDone = true })
		navigationController.setViewControllers([viewController], animated: false)
		window.layoutIfNeeded()

		viewController.save()

		try await waitUntil { presentedAlertTitle == LocalizedString.getValue("recoveryKey.saveFailed.alert.title") }
		XCTAssert(navigationController.view.isUserInteractionEnabled)
		XCTAssert(navigationController.isModalInPresentation)
		navigationController.dismiss(animated: false)
		try await waitUntil { navigationController.presentedViewController == nil }

		viewController.done()

		try await waitUntil { presentedAlertTitle == LocalizedString.getValue("recoveryKey.saveReminder.alert.title") }
		XCTAssertFalse(isDone)
	}

	func testScreenTakesNoInputUntilSaveReturns() async throws {
		let pendingSave = OneShotSignal<Void>()
		let passwordSaverMock = PasswordSaverMock()
		passwordSaverMock.saveClosure = { try await pendingSave.value }
		let viewController = createViewController(remindsToSave: false, passwordSaver: passwordSaverMock)
		navigationController.setViewControllers([viewController], animated: false)
		window.layoutIfNeeded()

		viewController.save()

		try await waitUntil { !passwordSaverMock.saveReceivedInvocations.isEmpty }
		XCTAssertFalse(navigationController.view.isUserInteractionEnabled)
		XCTAssert(navigationController.isModalInPresentation)

		pendingSave.fulfill(())
		try await waitUntil { navigationController.view.isUserInteractionEnabled }
		XCTAssertFalse(navigationController.isModalInPresentation)
	}

	func testSecondTapWhileSavingKeepsScreenLocked() async throws {
		let pendingSave = OneShotSignal<Void>()
		let passwordSaverMock = PasswordSaverMock()
		passwordSaverMock.saveClosure = { try await pendingSave.value }
		let viewController = createViewController(remindsToSave: false, passwordSaver: passwordSaverMock)
		navigationController.setViewControllers([viewController], animated: false)
		window.layoutIfNeeded()

		viewController.save()
		viewController.save()

		try await waitUntil { !passwordSaverMock.saveReceivedInvocations.isEmpty }
		XCTAssertEqual(1, passwordSaverMock.saveReceivedInvocations.count)
		XCTAssertFalse(navigationController.view.isUserInteractionEnabled)

		pendingSave.fulfill(())
		try await waitUntil { navigationController.view.isUserInteractionEnabled }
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

	private var presentedAlertTitle: String? {
		return (navigationController.presentedViewController as? UIAlertController)?.title
	}

	private func createViewController(remindsToSave: Bool, passwordSaver: PasswordSaving = PasswordSaverMock(), onDone: @escaping () -> Void = {}) -> RecoveryKeyViewController {
		let viewModel = withDependencies {
			$0.passwordSaver = passwordSaver
		} operation: {
			RecoveryKeyViewModel(vaultName: "Vault", recoveryKey: "ad at assume", passwordManagerEntry: .recoveryKey(vaultName: "Vault", vaultID: "3F2A"), doneButtonTitle: "Next", remindsToSave: remindsToSave, canResetPassword: true)
		}
		return RecoveryKeyViewController(viewModel: viewModel, onDone: onDone)
	}
}
