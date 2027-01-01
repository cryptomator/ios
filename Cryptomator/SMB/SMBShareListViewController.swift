//
//  SMBShareListViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

class SMBShareListViewController: SingleSectionTableViewController {
	weak var coordinator: (Coordinator & SMBAuthenticating)?
	private let viewModel: SMBShareListViewModel

	init(viewModel: SMBShareListViewModel) {
		self.viewModel = viewModel
		super.init()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = LocalizedString.getValue("smbAuthentication.selectShare.title")
		tableView.register(TableViewCell.self, forCellReuseIdentifier: "SMBShareCell")
	}

	private func choose(_ share: String) {
		switch viewModel.purpose {
		case let .login(logIn):
			let hud = ProgressHUD()
			hud.show(text: LocalizedString.getValue("common.hud.authenticating"), presentingViewController: self)
			Task {
				do {
					let credential = try await logIn(share) { [weak self] in
						await self?.askAboutChangedVaults($0, progressHUD: hud) ?? false
					}
					// The question has dismissed the HUD already.
					guard let credential else {
						return
					}
					await hud.dismiss(animated: true)
					coordinator?.authenticated(with: credential)
				} catch {
					await handleError(error, coordinator: coordinator, progressHUD: hud)
				}
			}
		case let .selection(select):
			select(share)
			coordinator?.selectedShare()
		}
	}

	private func askForShare() {
		let alertController = UIAlertController(title: LocalizedString.getValue("smbAuthentication.selectShare.other.alert.title"), message: nil, preferredStyle: .alert)
		alertController.addTextField { textField in
			textField.autocapitalizationType = .none
			textField.autocorrectionType = .no
			textField.returnKeyType = .go
		}
		alertController.addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel))
		let chooseAction = UIAlertAction(title: LocalizedString.getValue("common.button.choose"), style: .default) { [weak self, weak alertController] _ in
			let share = alertController?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			if !share.isEmpty {
				self?.choose(share)
			}
		}
		alertController.addAction(chooseAction)
		alertController.preferredAction = chooseAction
		present(alertController, animated: true)
	}

	// MARK: - UITableViewDataSource

	override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
		return viewModel.shares.count + 1
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell = tableView.dequeueReusableCell(withIdentifier: "SMBShareCell", for: indexPath)
		var content = cell.defaultContentConfiguration()
		cell.accessoryType = .none
		if indexPath.row < viewModel.shares.count {
			let share = viewModel.shares[indexPath.row]
			content.text = share
			content.image = UIImage(systemName: "externaldrive.connected.to.line.below")
			cell.accessoryType = share == viewModel.selectedShare ? .checkmark : .none
		} else {
			content.text = LocalizedString.getValue("smbAuthentication.selectShare.other")
		}
		cell.contentConfiguration = content
		return cell
	}

	override func tableView(_: UITableView, titleForFooterInSection _: Int) -> String? {
		return viewModel.shares.isEmpty ? LocalizedString.getValue("smbAuthentication.selectShare.emptyList.footer") : nil
	}

	// MARK: - UITableViewDelegate

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		if indexPath.row < viewModel.shares.count {
			choose(viewModel.shares[indexPath.row])
		} else {
			askForShare()
		}
	}
}
