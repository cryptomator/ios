//
//  UIViewController+AwaitedAlert.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import UIKit

public struct AlertButton<Value: Sendable> {
	let title: String
	let style: UIAlertAction.Style
	let value: Value
	let isPreferred: Bool

	public init(title: String, style: UIAlertAction.Style, value: Value, isPreferred: Bool = false) {
		self.title = title
		self.style = style
		self.value = value
		self.isPreferred = isPreferred
	}
}

/// Only the handlers of an alert's buttons hold this. UIKit calls none of them when the alert goes away without a tap, but it releases them, which ends the wait.
private final class AlertLifetime<Value: Sendable>: Sendable {
	let tappedValue = OneShotSignal<Value>()

	deinit {
		tappedValue.reject(CancellationError())
	}
}

public extension UIViewController {
	/// - Returns: `false` if the wait ended without a tap.
	@discardableResult
	func presentAlert(title: String, message: String) async -> Bool {
		return await presentAlert(title: title, message: message, buttons: [AlertButton(title: LocalizedString.getValue("common.button.ok"), style: .default, value: true)]) ?? false
	}

	/// - Returns: The value of the tapped button, or `nil` if UIKit refused the alert, code dismissed it, or the calling task was cancelled, which leaves the alert on screen.
	func presentAlert<Value: Sendable>(title: String, message: String, buttons: [AlertButton<Value>]) async -> Value? {
		do {
			return try await startAlert(title: title, message: message, buttons: buttons).value
		} catch {
			DDLogError("An alert on \(type(of: self)) went away without an answer")
			return nil
		}
	}

	/// Not part of `presentAlert`, because an async function could keep the alert, and with it `AlertLifetime`, while it waits. The wait would then never end without a tap.
	private func startAlert<Value: Sendable>(title: String, message: String, buttons: [AlertButton<Value>]) -> OneShotSignal<Value> {
		let lifetime = AlertLifetime<Value>()
		let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
		for button in buttons {
			let action = UIAlertAction(title: button.title, style: button.style) { _ in
				withExtendedLifetime(lifetime) {
					lifetime.tappedValue.fulfill(button.value)
				}
			}
			alertController.addAction(action)
			if button.isPreferred {
				alertController.preferredAction = action
			}
		}
		present(alertController, animated: true)
		return lifetime.tappedValue
	}
}
