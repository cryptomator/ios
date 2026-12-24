//
//  NewPasswordForm.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit

enum NewPasswordError: LocalizedError {
	case emptyPassword
	case nonMatchingPasswords
	case tooShortPassword

	var errorDescription: String? {
		switch self {
		case .emptyPassword:
			return LocalizedString.getValue("addVault.createNewVault.password.error.emptyPassword")
		case .nonMatchingPasswords:
			return LocalizedString.getValue("addVault.createNewVault.password.error.nonMatchingPasswords")
		case .tooShortPassword:
			return LocalizedString.getValue("addVault.createNewVault.password.error.tooShortPassword")
		}
	}
}

class NewPasswordForm {
	let entry: PasswordManagerEntry

	/// iOS takes the user name for a generated password that it saves by itself from this field. It ignores a field that is hidden or has an alpha of 0 or an empty size, but not one with clear text.
	let userNameField: UITextField = {
		let userNameField = UITextField(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
		userNameField.textContentType = .username
		userNameField.textColor = .clear
		userNameField.isEnabled = false
		userNameField.accessibilityElementsHidden = true
		return userNameField
	}()

	let passwordCellViewModel = TextFieldCellViewModel(type: .newPassword, isInitialFirstResponder: true)
	let confirmationCellViewModel = TextFieldCellViewModel(type: .newPassword)

	var password: String {
		return passwordCellViewModel.input.value
	}

	var confirmation: String {
		return confirmationCellViewModel.input.value
	}

	var enableConfirmButton: AnyPublisher<Bool, Never> {
		return passwordCellViewModel.input.$value.combineLatest(confirmationCellViewModel.input.$value).map { password, confirmation in
			return !password.isEmpty && !confirmation.isEmpty
		}.eraseToAnyPublisher()
	}

	private static let minimumPasswordLength = 8

	private var passwordCellViewModels: [TextFieldCellViewModel] {
		return [passwordCellViewModel, confirmationCellViewModel]
	}

	init(entry: PasswordManagerEntry) {
		self.entry = entry
		userNameField.text = entry.userName
	}

	func validate() throws {
		guard !password.isEmpty else {
			throw NewPasswordError.emptyPassword
		}
		guard password == confirmation else {
			throw NewPasswordError.nonMatchingPasswords
		}
		guard password.count >= NewPasswordForm.minimumPasswordLength else {
			throw NewPasswordError.tooShortPassword
		}
	}

	/// iOS saves or offers to save whatever the password fields hold when the form goes away.
	func clear() {
		passwordCellViewModels.forEach { $0.input.value = "" }
	}

	/// Keeps a password that iOS may have generated, because iOS saves it by itself only from the form. A pasted password looks the same and stays too.
	func clearIfTyped() {
		if !passwordCellViewModels.contains(where: \.isFilled) {
			clear()
		}
	}
}
