//
//  NewPasswordViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Dependencies
import UIKit

class NewPasswordViewController<SectionType: Hashable & Sendable>: StaticUITableViewController<SectionType> {
	private let newPasswordForm: NewPasswordForm
	private var isPasswordInUse = false
	@Dependency(\.passwordSaver) private var passwordSaver

	init(viewModel: TableViewModel<SectionType>, newPasswordForm: NewPasswordForm) {
		self.newPasswordForm = newPasswordForm
		super.init(viewModel: viewModel)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.addSubview(newPasswordForm.userNameField)
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		if !isPasswordInUse {
			newPasswordForm.clear()
		}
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
