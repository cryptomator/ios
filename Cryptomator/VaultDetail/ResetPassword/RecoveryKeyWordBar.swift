//
//  RecoveryKeyWordBar.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

/// Mirrors the suggestion bar of the keyboard, which apps can't fill with their own words.
class RecoveryKeyWordBar: UIInputView {
	var words = [String]() {
		didSet {
			updateButtons()
		}
	}

	private let onSelect: (String) -> Void
	private lazy var buttons = (0 ..< RecoveryKeyWordSuggestions.maximumCount).map { index in
		var configuration = UIButton.Configuration.plain()
		configuration.baseForegroundColor = .label
		configuration.titleLineBreakMode = .byTruncatingTail
		configuration.contentInsets.leading = 4
		configuration.contentInsets.trailing = 4
		let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
			self?.selectWord(at: index)
		})
		button.titleLabel?.adjustsFontSizeToFitWidth = true
		return button
	}

	init(onSelect: @escaping (String) -> Void) {
		self.onSelect = onSelect
		super.init(frame: .zero, inputViewStyle: .keyboard)
		allowsSelfSizing = true
		translatesAutoresizingMaskIntoConstraints = false
		addWords(to: addContainer())
		updateButtons()
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	/// As of iOS 26, the bar floats above the keyboard without a background of its own.
	private func addContainer() -> UIView {
		guard #available(iOS 26, *) else {
			return self
		}
		let glassView = UIVisualEffectView(effect: UIGlassEffect())
		glassView.cornerConfiguration = .capsule()
		glassView.translatesAutoresizingMaskIntoConstraints = false
		addSubview(glassView)
		NSLayoutConstraint.activate([
			glassView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
			glassView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
			glassView.topAnchor.constraint(equalTo: topAnchor),
			glassView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -8)
		])
		return glassView.contentView
	}

	private func addWords(to container: UIView) {
		let stackView = UIStackView(arrangedSubviews: buttons)
		stackView.distribution = .fillEqually
		stackView.translatesAutoresizingMaskIntoConstraints = false
		container.addSubview(stackView)
		NSLayoutConstraint.activate([
			stackView.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
			stackView.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor),
			stackView.topAnchor.constraint(equalTo: container.topAnchor),
			stackView.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor),
			stackView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		])
		for button in buttons.dropFirst() {
			let separator = UIView()
			separator.backgroundColor = .separator
			separator.translatesAutoresizingMaskIntoConstraints = false
			container.addSubview(separator)
			NSLayoutConstraint.activate([
				separator.centerXAnchor.constraint(equalTo: button.leadingAnchor),
				separator.centerYAnchor.constraint(equalTo: stackView.centerYAnchor),
				separator.widthAnchor.constraint(equalToConstant: 1),
				separator.heightAnchor.constraint(equalToConstant: 24)
			])
		}
	}

	private func selectWord(at index: Int) {
		guard words.indices.contains(index) else {
			return
		}
		onSelect(words[index])
	}

	/// A button without a word keeps its place, so that the others don't move while typing.
	private func updateButtons() {
		UIView.performWithoutAnimation {
			for (index, button) in buttons.enumerated() {
				let word = words.indices.contains(index) ? words[index] : nil
				button.setTitle(word, for: .normal)
				button.alpha = word == nil ? 0 : 1
				button.layoutIfNeeded()
			}
		}
	}
}
