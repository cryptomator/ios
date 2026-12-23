//
//  NewPasswordFormTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class NewPasswordFormTests: XCTestCase {
	private var form: NewPasswordForm!
	private var passwordCell: TextFieldCell!
	private var confirmationCell: TextFieldCell!

	override func setUp() async throws {
		try await super.setUp()
		form = NewPasswordForm(entry: .password(vaultName: "Vault", vaultID: "3F2A"))
		passwordCell = try createCell(for: form.passwordCellViewModel)
		confirmationCell = try createCell(for: form.confirmationCellViewModel)
	}

	override func tearDown() async throws {
		form = nil
		passwordCell = nil
		confirmationCell = nil
		try await super.tearDown()
	}

	func testTypedPasswordIsCleared() async throws {
		try await type("password", into: passwordCell)
		try await type("password", into: confirmationCell)

		form.clearIfTyped()

		assertPasswords("", "")
	}

	func testPasswordInsertedAtOnceStays() async throws {
		try await insert("generated", into: passwordCell)
		try await insert("generated", into: confirmationCell)

		form.clearIfTyped()

		assertPasswords("generated", "generated")
	}

	func testInsertedPasswordStaysAfterChangingSingleCharacters() async throws {
		try await insert("generated", into: passwordCell)
		try await insert("generated", into: confirmationCell)
		for cell in try [XCTUnwrap(passwordCell), XCTUnwrap(confirmationCell)] {
			try await replaceText(in: NSRange(location: 8, length: 1), with: "", of: cell)
			try await type("x", into: cell)
		}

		form.clearIfTyped()

		assertPasswords("generatex", "generatex")
	}

	func testInsertedPasswordStaysAfterRetypingOnlyConfirmation() async throws {
		try await insert("generated", into: passwordCell)
		try await insert("generated", into: confirmationCell)
		try await empty(confirmationCell)
		try await type("generated", into: confirmationCell)

		form.clearIfTyped()

		assertPasswords("generated", "generated")
	}

	func testPartlyInsertedPasswordStays() async throws {
		for cell in try [XCTUnwrap(passwordCell), XCTUnwrap(confirmationCell)] {
			try await type("typed", into: cell)
			try await insert("inserted", into: cell)
		}

		form.clearIfTyped()

		assertPasswords("typedinserted", "typedinserted")
	}

	func testEmptyingFieldResetsMark() async throws {
		for cell in try [XCTUnwrap(passwordCell), XCTUnwrap(confirmationCell)] {
			try await insert("generated", into: cell)
			try await empty(cell)
			try await type("password", into: cell)
		}

		form.clearIfTyped()

		assertPasswords("", "")
	}

	func testClearButtonResetsMark() async throws {
		for cell in try [XCTUnwrap(passwordCell), XCTUnwrap(confirmationCell)] {
			try await insert("generated", into: cell)
			// The clear button empties the field without asking the delegate about the change.
			cell.textField.text = ""
			try await type("password", into: cell)
		}

		form.clearIfTyped()

		assertPasswords("", "")
	}

	func testClearEmptiesInsertedPassword() async throws {
		try await insert("generated", into: passwordCell)
		try await insert("generated", into: confirmationCell)

		form.clear()

		assertPasswords("", "")
	}

	func testCellsHaveContentTypesOfNewPasswordForm() throws {
		XCTAssertEqual("Vault (3F2A)", form.userNameField.text)
		XCTAssertEqual(.username, form.userNameField.textContentType)
		for cell in try [XCTUnwrap(passwordCell), XCTUnwrap(confirmationCell)] {
			XCTAssertEqual(.newPassword, cell.textField.textContentType)
			XCTAssert(cell.textField.isSecureTextEntry)
		}
	}

	func testTypingOverInsertedPasswordResetsMark() async throws {
		for cell in try [XCTUnwrap(passwordCell), XCTUnwrap(confirmationCell)] {
			try await insert("generated", into: cell)
			// Measured on iOS 27.3: UIKit announces an insertion at the end when typing replaces the text of a secure field.
			XCTAssert(cell.textField(cell.textField, shouldChangeCharactersIn: NSRange(location: 9, length: 0), replacementString: "p"))
			try await setText("p", of: cell)
			try await type("assword", into: cell)
		}

		form.clearIfTyped()

		assertPasswords("", "")
	}

	func testValidation() {
		XCTAssertNil(validationError(password: "password", confirmation: "password"))
		XCTAssertEqual(.emptyPassword, validationError(password: "", confirmation: ""))
		XCTAssertEqual(.emptyPassword, validationError(password: "", confirmation: "password"))
		XCTAssertEqual(.nonMatchingPasswords, validationError(password: "password", confirmation: ""))
		XCTAssertEqual(.nonMatchingPasswords, validationError(password: "password", confirmation: "passwort"))
		XCTAssertEqual(.tooShortPassword, validationError(password: "passwor", confirmation: "passwor"))
	}

	private func validationError(password: String, confirmation: String) -> NewPasswordError? {
		form.passwordCellViewModel.input.value = password
		form.confirmationCellViewModel.input.value = confirmation
		do {
			try form.validate()
			return nil
		} catch {
			return error as? NewPasswordError
		}
	}

	private func assertPasswords(_ password: String, _ confirmation: String, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(password, form.password, file: file, line: line)
		XCTAssertEqual(confirmation, form.confirmation, file: file, line: line)
		XCTAssertEqual(password, passwordCell.textField.text, file: file, line: line)
		XCTAssertEqual(confirmation, confirmationCell.textField.text, file: file, line: line)
	}

	private func createCell(for viewModel: TextFieldCellViewModel) throws -> TextFieldCell {
		let cell = try XCTUnwrap(viewModel.type.init(style: .default, reuseIdentifier: nil) as? TextFieldCell)
		cell.configure(with: viewModel)
		return cell
	}

	private func type(_ text: String, into cell: TextFieldCell) async throws {
		for character in text {
			try await insert(String(character), into: cell)
		}
	}

	private func insert(_ text: String, into cell: TextFieldCell) async throws {
		try await replaceText(in: NSRange(location: cell.textField.text?.utf16.count ?? 0, length: 0), with: text, of: cell)
	}

	private func empty(_ cell: TextFieldCell) async throws {
		try await replaceText(in: NSRange(location: 0, length: cell.textField.text?.utf16.count ?? 0), with: "", of: cell)
	}

	/// Changes the text the way UIKit does for most edits. The clear button and typing over the text of a secure field differ.
	private func replaceText(in range: NSRange, with string: String, of cell: TextFieldCell) async throws {
		let textField = cell.textField
		let newText = ((textField.text ?? "") as NSString).replacingCharacters(in: range, with: string)
		XCTAssert(cell.textField(textField, shouldChangeCharactersIn: range, replacementString: string))
		try await setText(newText, of: cell)
	}

	private func setText(_ text: String, of cell: TextFieldCell) async throws {
		cell.textField.text = text
		NotificationCenter.default.post(name: UITextField.textDidChangeNotification, object: cell.textField)
		let viewModel = cell === passwordCell ? form.passwordCellViewModel : form.confirmationCellViewModel
		try await waitUntil { viewModel.input.value == text }
	}
}
