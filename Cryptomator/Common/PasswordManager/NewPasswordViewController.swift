//
//  NewPasswordViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import Dependencies
import UIKit

class NewPasswordViewController<SectionType: Hashable & Sendable>: StaticUITableViewController<SectionType> {
	private lazy var confirmButton: UIBarButtonItem = {
		let button = UIBarButtonItem(title: confirmButtonTitle, style: .done, target: self, action: #selector(confirm))
		button.isEnabled = false
		return button
	}()

	private let viewModel: TableViewModel<SectionType> & ReturnButtonSupport
	private let newPasswordForm: NewPasswordForm
	private let confirmButtonTitle: String
	private var isPasswordInUse = false
	private lazy var subscribers = Set<AnyCancellable>()
	@Dependency(\.passwordSaver) private var passwordSaver

	init(viewModel: TableViewModel<SectionType> & ReturnButtonSupport, newPasswordForm: NewPasswordForm, confirmButtonTitle: String) {
		self.viewModel = viewModel
		self.newPasswordForm = newPasswordForm
		self.confirmButtonTitle = confirmButtonTitle
		super.init(viewModel: viewModel)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.addSubview(newPasswordForm.userNameField)
		navigationItem.rightBarButtonItem = confirmButton
		newPasswordForm.enableConfirmButton.sink { [weak self] isEnabled in
			self?.confirmButton.isEnabled = isEnabled
		}.store(in: &subscribers)
		viewModel.lastReturnButtonPressed.sink { [weak self] in
			self?.confirm()
		}.store(in: &subscribers)
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		if !isPasswordInUse {
			newPasswordForm.clear()
		}
	}

	@objc func confirm() {
		fatalError("not implemented")
	}

	/// Offers to save the password once `operation` has succeeded. If `operation` throws, the caller has to dismiss the progress HUD.
	func usePassword<T>(progressHUD: ProgressHUD, in operation: () async throws -> T) async throws -> T {
		// A split view that becomes compact during `operation` removes this screen from its window, which also empties the form.
		let window = view.window
		let password = newPasswordForm.password
		let result = try await operation()
		isPasswordInUse = true
		await progressHUD.transformToSelfDismissingSuccess()
		await offerToSavePassword(password, as: newPasswordForm.entry, in: window, with: passwordSaver)
		newPasswordForm.clearIfTyped()
		return result
	}
}
