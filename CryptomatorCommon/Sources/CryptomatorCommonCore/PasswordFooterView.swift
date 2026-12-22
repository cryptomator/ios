//
//  PasswordFooterView.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit

/// Not a footer title, because the table owns a title's accessibility element, which keeps announcing the old text after an in-place change.
final class PasswordFooterView: UITableViewHeaderFooterView {
	static let reuseIdentifier = "PasswordFooterView"
	static let incorrectPasswordText = LocalizedString.getValue("unlockVault.error.incorrectPassword")

	private var hint = ""
	private var showsIncorrectPasswordError = false
	private var text: String {
		return showsIncorrectPasswordError ? PasswordFooterView.incorrectPasswordText : hint
	}

	override init(reuseIdentifier: String?) {
		super.init(reuseIdentifier: reuseIdentifier)
		isAccessibilityElement = true
		accessibilityTraits = .staticText
		contentView.accessibilityElementsHidden = true
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(hint: String, showsIncorrectPasswordError: Bool) {
		self.hint = hint
		self.showsIncorrectPasswordError = showsIncorrectPasswordError
		accessibilityLabel = text
		applyConfiguration(for: configurationState)
	}

	func setShowsIncorrectPasswordError(_ showsIncorrectPasswordError: Bool) {
		configure(hint: hint, showsIncorrectPasswordError: showsIncorrectPasswordError)
	}

	override func updateConfiguration(using state: UIViewConfigurationState) {
		applyConfiguration(for: state)
	}

	private func applyConfiguration(for state: UIViewConfigurationState) {
		var configuration: UIListContentConfiguration
		if #available(iOS 18, *) {
			configuration = .footer()
		} else {
			configuration = .groupedFooter()
		}
		configuration = configuration.updated(for: state)
		configuration.text = text
		if showsIncorrectPasswordError {
			configuration.textProperties.color = .systemRed
		}
		contentConfiguration = configuration
	}
}

public extension UITableView {
	func dequeuePasswordFooterView(hint: String, showsIncorrectPasswordError: Bool) -> UITableViewHeaderFooterView {
		let footerView = dequeueReusableHeaderFooterView(withIdentifier: PasswordFooterView.reuseIdentifier) as? PasswordFooterView ?? PasswordFooterView(reuseIdentifier: PasswordFooterView.reuseIdentifier)
		footerView.configure(hint: hint, showsIncorrectPasswordError: showsIncorrectPasswordError)
		return footerView
	}

	func showIncorrectPasswordFooter() {
		updatePasswordFooter(showsIncorrectPasswordError: true)
		UIAccessibility.post(notification: .announcement, argument: PasswordFooterView.incorrectPasswordText)
	}

	func hideIncorrectPasswordFooter() {
		updatePasswordFooter(showsIncorrectPasswordError: false)
	}

	/// Updates the visible password footer in place, because reloading the section would recreate its cells and dismiss the keyboard.
	private func updatePasswordFooter(showsIncorrectPasswordError: Bool) {
		for section in 0 ..< numberOfSections {
			(footerView(forSection: section) as? PasswordFooterView)?.setShowsIncorrectPasswordError(showsIncorrectPasswordError)
		}
		UIView.performWithoutAnimation {
			performBatchUpdates(nil)
		}
	}
}
