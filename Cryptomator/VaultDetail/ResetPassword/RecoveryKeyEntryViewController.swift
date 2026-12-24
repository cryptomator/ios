//
//  RecoveryKeyEntryViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import CryptomatorCryptoLib
import UIKit

class RecoveryKeyEntryViewController: SingleSectionStaticUITableViewController {
	weak var coordinator: (Coordinator & VaultPasswordChanging)?

	private lazy var nextButton: UIBarButtonItem = {
		let button = UIBarButtonItem(title: LocalizedString.getValue("common.button.next"), style: .done, target: self, action: #selector(confirm))
		button.isEnabled = false
		return button
	}()

	private let viewModel: RecoveryKeyEntryViewModel
	private let windowCover = WindowCover()
	private lazy var subscribers = Set<AnyCancellable>()

	init(viewModel: RecoveryKeyEntryViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		navigationItem.rightBarButtonItem = nextButton
		viewModel.recoveryKey.dropFirst().sink { [weak self] recoveryKey in
			self?.recoveryKeyDidChange(to: recoveryKey)
		}.store(in: &subscribers)
	}

	override func viewIsAppearing(_ animated: Bool) {
		super.viewIsAppearing(animated)
		windowCover.screenIsAppearing(in: view.window)
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if presentedViewController == nil {
			windowCover.screenDidDisappear()
		}
	}

	@objc func confirm() {
		do {
			let masterkey = try viewModel.decodeRecoveryKey()
			Task {
				await verify(masterkey)
			}
		} catch let error as RecoveryKeyError {
			showError(error)
		} catch {
			coordinator?.handleError(error, for: self)
		}
	}

	override func tableView(_ tableView: UITableView, viewForFooterInSection _: Int) -> UIView? {
		return tableView.dequeuePasswordFooterView(hint: "", errorText: viewModel.errorText)
	}

	private func recoveryKeyDidChange(to recoveryKey: String) {
		nextButton.isEnabled = !recoveryKey.isEmpty
		showError(viewModel.unknownWordError(in: recoveryKey))
		// The field grows with its text.
		UIView.performWithoutAnimation {
			tableView.performBatchUpdates(nil)
		}
		scrollToCursor()
	}

	/// The table doesn't follow the cursor by itself, so with large text the keyboard would hide what is being typed.
	private func scrollToCursor() {
		guard let textView = (tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? RecoveryKeyFieldCell)?.textView, let cursor = textView.selectedTextRange?.end else {
			return
		}
		tableView.scrollRectToVisible(tableView.convert(textView.caretRect(for: cursor), from: textView), animated: false)
	}

	private func verify(_ masterkey: Masterkey) async {
		showError(nil)
		await check(accountAccess: viewModel.accountAccess, coordinator: coordinator, operation: {
			try await viewModel.verify(masterkey)
		}, onSuccess: {
			coordinator?.verifiedRecoveryKey(masterkey)
		}, showExpectedError: { error in
			guard let error = error as? RecoveryKeyError else {
				return false
			}
			showError(error)
			return true
		})
	}

	private func showError(_ error: RecoveryKeyError?) {
		let errorText = error?.errorDescription
		guard errorText != viewModel.errorText else {
			return
		}
		viewModel.errorText = errorText
		tableView.updatePasswordFooter(errorText: errorText)
	}
}
