//
//  SinglePasswordViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit

class SinglePasswordViewController: SingleSectionStaticUITableViewController {
	private lazy var confirmButton: UIBarButtonItem = {
		let button = UIBarButtonItem(title: confirmButtonTitle, style: .done, target: self, action: #selector(confirm))
		button.isEnabled = false
		return button
	}()

	private let viewModel: SinglePasswordViewModel
	private let confirmButtonTitle: String

	private var viewToShake: UIView? {
		return navigationController?.view.superview // shake the whole modal dialog
	}

	private lazy var subscribers = Set<AnyCancellable>()

	init(viewModel: SinglePasswordViewModel, confirmButtonTitle: String) {
		self.viewModel = viewModel
		self.confirmButtonTitle = confirmButtonTitle
		super.init(viewModel: viewModel)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		navigationItem.rightBarButtonItem = confirmButton
		viewModel.enableConfirmButton.sink { [weak self] isEnabled in
			self?.confirmButton.isEnabled = isEnabled
		}.store(in: &subscribers)
		viewModel.lastReturnButtonPressed.sink { [weak self] in
			self?.confirm()
		}.store(in: &subscribers)
	}

	override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
		super.viewWillTransition(to: size, with: coordinator)
		viewToShake?.cancelShaking()
	}

	@objc func confirm() {
		fatalError("not implemented")
	}

	func showIncorrectPasswordError() {
		viewModel.showsIncorrectPasswordError = true
		tableView.showIncorrectPasswordFooter()
		viewToShake?.shake()
		viewModel.passwordCellViewModel.becomeFirstResponder()
	}

	func hideIncorrectPasswordError() {
		viewModel.showsIncorrectPasswordError = false
		tableView.hideIncorrectPasswordFooter()
	}

	override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
		return tableView.dequeuePasswordFooterView(hint: viewModel.passwordFooterHint, showsIncorrectPasswordError: viewModel.showsIncorrectPasswordError)
	}
}
