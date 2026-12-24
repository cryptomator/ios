//
//  RecoveryKeyFieldCell.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit

class RecoveryKeyFieldCellViewModel: BindableTableViewCellViewModel {
	override var type: ConfigurableTableViewCell.Type {
		return RecoveryKeyFieldCell.self
	}

	let input = Bindable("")
}

class RecoveryKeyFieldCell: TableViewCell, UITextViewDelegate {
	/// Has no `textContentType`, because iOS would offer to save the recovery key as a password.
	lazy var textView: UITextView = {
		let textView = UITextView()
		textView.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
		textView.adjustsFontForContentSizeCategory = true
		textView.backgroundColor = .clear
		textView.isScrollEnabled = false
		textView.textContainerInset = .zero
		textView.textContainer.lineFragmentPadding = 0
		textView.autocapitalizationType = .none
		textView.autocorrectionType = .no
		textView.spellCheckingType = .no
		textView.inlinePredictionType = .no
		textView.smartQuotesType = .no
		textView.smartDashesType = .no
		textView.smartInsertDeleteType = .no
		textView.keyboardType = .asciiCapable
		textView.accessibilityLabel = LocalizedString.getValue("recoveryKey.title")
		textView.inputAccessoryView = wordBar
		textView.delegate = self
		return textView
	}()

	private(set) lazy var wordBar = RecoveryKeyWordBar { [weak self] word in
		self?.completeWord(with: word)
	}

	private weak var viewModel: RecoveryKeyFieldCellViewModel?
	private var isSceneActive = true

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		selectionStyle = .none
		textView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(textView)
		NSLayoutConstraint.activate([
			textView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
			textView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
			textView.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
			textView.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor)
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func configure(with viewModel: TableViewCellViewModel) {
		super.configure(with: viewModel)
		guard let viewModel = viewModel as? RecoveryKeyFieldCellViewModel else {
			return
		}
		self.viewModel = viewModel
		textView.text = viewModel.input.value
		textView.becomeFirstResponder()

		// The word bar belongs to the window of the keyboard, which a cover over the app's window doesn't hide in the app switcher.
		NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification).sink { [weak self] _ in
			self?.isSceneActive = false
			self?.updateWordBar()
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: UIScene.didActivateNotification).sink { [weak self] _ in
			self?.isSceneActive = true
			self?.updateWordBar()
		}.store(in: &subscribers)
	}

	private func completeWord(with word: String) {
		let completion = RecoveryKeyWordSuggestions.complete(textView.text, selectedRange: textView.selectedRange, with: word)
		textView.text = completion.text
		textView.selectedRange = completion.selectedRange
		textViewDidChange(textView)
	}

	private func updateWordBar() {
		wordBar.words = isSceneActive ? RecoveryKeyWordSuggestions.words(for: textView.text, selectedRange: textView.selectedRange) : []
	}

	// MARK: - UITextViewDelegate

	func textViewDidChange(_ textView: UITextView) {
		viewModel?.input.value = textView.text
		updateWordBar()
	}

	func textViewDidChangeSelection(_: UITextView) {
		updateWordBar()
	}
}
