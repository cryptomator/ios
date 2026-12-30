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
	private var errorText: String?
	private var text: String {
		return errorText ?? hint
	}

	override init(reuseIdentifier: String?) {
		super.init(reuseIdentifier: reuseIdentifier)
		isAccessibilityElement = true
		accessibilityTraits = .staticText
		contentView.accessibilityElementsHidden = true
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(hint: String, errorText: String?) {
		self.hint = hint
		self.errorText = errorText
		accessibilityLabel = text
		applyConfiguration(for: configurationState)
	}

	func setErrorText(_ errorText: String?) {
		configure(hint: hint, errorText: errorText)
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
		if errorText != nil {
			configuration.textProperties.color = .systemRed
		}
		contentConfiguration = configuration
	}
}

public extension UITableView {
	func dequeuePasswordFooterView(hint: String, showsIncorrectPasswordError: Bool) -> UITableViewHeaderFooterView {
		return dequeuePasswordFooterView(hint: hint, errorText: showsIncorrectPasswordError ? PasswordFooterView.incorrectPasswordText : nil)
	}

	func dequeuePasswordFooterView(hint: String, errorText: String?) -> UITableViewHeaderFooterView {
		let footerView = dequeueReusableHeaderFooterView(withIdentifier: PasswordFooterView.reuseIdentifier) as? PasswordFooterView ?? PasswordFooterView(reuseIdentifier: PasswordFooterView.reuseIdentifier)
		footerView.configure(hint: hint, errorText: errorText)
		return footerView
	}

	func showIncorrectPasswordFooter() {
		updatePasswordFooter(errorText: PasswordFooterView.incorrectPasswordText)
	}

	func hideIncorrectPasswordFooter() {
		updatePasswordFooter(errorText: nil)
	}

	/// Updates the visible password footer in place, because reloading the section would recreate its cells and dismiss the keyboard.
	func updatePasswordFooter(errorText: String?) {
		for section in 0 ..< numberOfSections {
			(footerView(forSection: section) as? PasswordFooterView)?.setErrorText(errorText)
		}
		UIView.performWithoutAnimation {
			performBatchUpdates(nil)
		}
		if let errorText {
			UIAccessibility.post(notification: .announcement, argument: errorText)
		}
	}
}
