//
//  XCTest+Async.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 26.10.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import CryptomatorCommonCore

@MainActor
extension XCTest {
	func XCTAssertThrowsAsyncError<T>(
		_ expression: @autoclosure @MainActor () async throws -> T,
		_ message: @autoclosure () -> String = "",
		file: StaticString = #filePath,
		line: UInt = #line,
		_ errorHandler: (_ error: Error) -> Void = { _ in }
	) async {
		do {
			_ = try await expression()
			XCTFail(message(), file: file, line: line)
		} catch {
			errorHandler(error)
		}
	}

	/// The default timeout outlasts the stalls of the hosted CI runners.
	func waitUntil(description: @autoclosure () -> String = "", timeout: Duration = .seconds(120), pollInterval: Duration = .milliseconds(50), _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
		let deadline = ContinuousClock.now + timeout
		while !condition(), ContinuousClock.now < deadline {
			try await Task.sleep(for: pollInterval)
		}
		XCTAssert(condition(), "Timed out: \(description())", file: file, line: line)
	}
}

@MainActor
extension XCTestCase {
	/// UIKit refuses to present a progress HUD or an alert outside a window. The returned window speeds up its animations, and progress HUDs have no minimum display time.
	func showInWindow(_ rootViewController: UIViewController) throws -> UIWindow {
		let window = try UIWindow(windowScene: XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
		window.rootViewController = rootViewController
		window.layer.speed = 100
		let minimumDisplayTime = ProgressHUD.minimumDisplayTime
		ProgressHUD.minimumDisplayTime = 0
		addTeardownBlock { @MainActor in
			ProgressHUD.minimumDisplayTime = minimumDisplayTime
		}
		window.makeKeyAndVisible()
		// Only the layout moves the view of a navigation controller's screen into the window.
		window.layoutIfNeeded()
		return window
	}

	func waitForPresentedViewController(of viewController: UIViewController) async throws {
		try await waitUntil { viewController.presentedViewController?.viewIfLoaded?.window != nil && viewController.transitionCoordinator == nil }
	}

	@discardableResult
	func dismissAlert(of viewController: UIViewController) async throws -> UIAlertController {
		try await waitUntil { viewController.presentedViewController is UIAlertController && viewController.transitionCoordinator == nil }
		let alertController = try XCTUnwrap(viewController.presentedViewController as? UIAlertController)
		await withCheckedContinuation { continuation in
			viewController.dismiss(animated: false) {
				continuation.resume()
			}
		}
		return alertController
	}

	/// Logs in twice while the vault "Work" of the account has changed, and answers the question first with "Cancel", then with "Save".
	func assertAsksAboutChangedVaults(_ viewController: UIViewController, logIn: () -> Void, isLoggingIn: () -> Bool, savedLoginsCount: () -> Int, file: StaticString = #filePath, line: UInt = #line) async throws {
		let window = try showInWindow(viewController)
		defer { window.isHidden = true }
		for (answer, expectedCount) in [(UIAlertAction.Style.cancel, 0), (.default, 1)] {
			logIn()
			let alert = try await dismissAlert(of: viewController)
			XCTAssertEqual(true, alert.message?.contains("\"Work\""), file: file, line: line)
			try alert.tapButton(answer)
			try await waitUntil(description: "The progress is gone", { !isLoggingIn() && viewController.presentedViewController == nil }, file: file, line: line)
			XCTAssertEqual(expectedCount, savedLoginsCount(), file: file, line: line)
		}
	}

	/// UIKit doesn't tell the delegate about a dismissal from code, so this calls it directly.
	func swipeAway(_ sheet: UIViewController) throws {
		let presentationController = try XCTUnwrap(sheet.presentationController)
		sheet.presentingViewController?.dismiss(animated: false)
		try XCTUnwrap(presentationController.delegate).presentationControllerDidDismiss?(presentationController)
	}
}

extension UIAlertController {
	/// For an alert that `dismissAlert(of:)` closed. Nothing else holds such an alert, and its buttons lose their handlers when it is released.
	func tapButton(_ style: UIAlertAction.Style) throws {
		try XCTUnwrap(actions.first { $0.style == style }).trigger()
	}
}

extension UIAlertAction {
	/// UIKit has no API to tap an alert's button. Leaves the alert on screen.
	func trigger() {
		typealias Handler = @convention(block) (UIAlertAction) -> Void
		let handler = unsafeBitCast(value(forKey: "handler") as AnyObject, to: Handler.self)
		handler(self)
	}
}
