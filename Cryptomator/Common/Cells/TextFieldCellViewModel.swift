//
//  TextFieldCellViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 29.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import Foundation

enum TextFieldCellType {
	case normal
	case password
	case newPassword
	case username
	case url
}

class TextFieldCellViewModel: BindableTableViewCellViewModel {
	let textFielCellType: TextFieldCellType
	override var type: ConfigurableTableViewCell.Type {
		switch textFielCellType {
		case .normal:
			return TextFieldCell.self
		case .password:
			return PasswordFieldCell.self
		case .newPassword:
			return NewPasswordFieldCell.self
		case .username:
			return UsernameFieldCell.self
		case .url:
			return URLFieldCell.self
		}
	}

	let input: Bindable<String>
	let placeholder: String?
	let isInitialFirstResponder: Bool
	/// Whether iOS or a paste inserted text at once since an edit last left at most one character in the field.
	private(set) var isFilled = false
	private lazy var returnButtonPressedPublisher = PassthroughSubject<Void, Never>()
	private lazy var becomeFirstResponderPublisher = PassthroughSubject<Void, Never>()

	init(type: TextFieldCellType, text: String = "", placeholder: String? = nil, isInitialFirstResponder: Bool = false) {
		self.textFielCellType = type
		self.input = Bindable(text)
		self.placeholder = placeholder
		self.isInitialFirstResponder = isInitialFirstResponder
	}

	func textWillBeInserted(_ string: String) {
		if string.count > 1 {
			isFilled = true
		}
	}

	/// Only the resulting text shows that the person starts over: typing over the text of a secure field replaces it, although UIKit announces an insertion at its end.
	func textDidChange(to text: String) {
		if text.count <= 1 {
			isFilled = false
		}
	}

	func returnButtonPressed() {
		returnButtonPressedPublisher.send()
	}

	func startListeningToReturnButtonPressedEvents() -> AnyPublisher<Void, Never> {
		return returnButtonPressedPublisher.eraseToAnyPublisher()
	}

	func becomeFirstResponder() {
		becomeFirstResponderPublisher.send()
	}

	func startListeningToBecomeFirstResponder() -> AnyPublisher<Void, Never> {
		return becomeFirstResponderPublisher.eraseToAnyPublisher()
	}
}
