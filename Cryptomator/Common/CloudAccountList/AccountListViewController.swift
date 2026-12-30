//
//  AccountListViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 19.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import AuthenticationServices
import CocoaLumberjackSwift
import CryptomatorCommon
import CryptomatorCommonCore
import Foundation
import UIKit

class AccountListViewController: ListViewController<AccountCellContent>, ASWebAuthenticationPresentationContextProviding {
	weak var coordinator: (Coordinator & AccountListing)?
	private let viewModel: AccountListViewModelProtocol

	init(with viewModel: AccountListViewModelProtocol) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel)
		header.editButton.addTarget(self, action: #selector(editButtonToggled), for: .touchUpInside)

		let addNewVaulButton = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addNewAccount))
		navigationItem.rightBarButtonItem = addNewVaulButton
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = viewModel.title
		viewModel.signOutErrorPublisher.sink { [weak self] error in
			guard let self = self else {
				return
			}
			self.coordinator?.handleError(error, for: self)
		}.store(in: &subscribers)
	}

	override func setEditing(_ editing: Bool, animated: Bool) {
		super.setEditing(editing, animated: animated)
		header.isEditing = editing
	}

	override func registerCells() {
		tableView.register(AccountCell.self, forCellReuseIdentifier: "AccountCell")
	}

	override func configureDataSource() {
		dataSource = EditableDataSource(tableView: tableView, cellProvider: { [weak self] tableView, _, accountCellContent in
			let cell = tableView.dequeueReusableCell(withIdentifier: "AccountCell") as? AccountCell
			cell?.account = accountCellContent
			cell?.setNeedsUpdateConfiguration()
			cell?.accessoryButton.primaryAction = { sender in
				self?.showLogoutActionSheet(sender)
			}
			return cell
		})
	}

	func showLogoutActionSheet(_ sender: UIButton) {
		guard let sender = sender as? AccountCellButton, let accountCellContent = sender.cell?.account, let indexPath = dataSource?.indexPath(for: accountCellContent) else {
			return
		}
		let accountInfo = viewModel.accountInfos[indexPath.row]
		sender.setSelected(true)

		let actionSheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)

		let removeAction = UIAlertAction(title: viewModel.removeButtonTitle, style: .destructive, handler: { _ in
			Task {
				if await self.presentUserConfirmationForLogout(of: accountInfo) {
					self.handleLogout(of: accountInfo)
				}
				sender.setSelected(false)
			}
		})
		let cancelAction = UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel, handler: { _ in
			sender.setSelected(false)
		})
		if accountCellContent.isServerKeyChanged {
			actionSheet.addAction(UIAlertAction(title: LocalizedString.getValue("vaultDetail.button.checkServerKey"), style: .default) { [weak self] _ in
				sender.setSelected(false)
				self?.coordinator?.checkServerKey(for: accountInfo)
			})
		}
		if supportsEditing(accountInfo.cloudProviderType) {
			let editAction = UIAlertAction(title: LocalizedString.getValue("common.button.edit"), style: .default) { [weak self] _ in
				sender.setSelected(false)
				self?.coordinator?.showEdit(for: accountInfo)
			}
			actionSheet.addAction(editAction)
		}
		actionSheet.addAction(removeAction)
		actionSheet.addAction(cancelAction)
		actionSheet.popoverPresentationController?.sourceView = sender
		actionSheet.popoverPresentationController?.sourceRect = sender.bounds
		present(actionSheet, animated: true)
	}

	@objc func addNewAccount() {
		setEditing(false, animated: true)
		coordinator?.showAddAccount(for: viewModel.cloudProviderType, from: self)
	}

	// MARK: - UITableViewDelegate

	override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
		return !viewModel.accounts[indexPath.row].isMissingCredential
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard !viewModel.accounts[indexPath.row].isMissingCredential else {
			return
		}
		let accountInfo = viewModel.accountInfos[indexPath.row]
		if viewModel.accounts[indexPath.row].isServerKeyChanged {
			coordinator?.checkServerKey(for: accountInfo)
		} else if viewModel.accounts[indexPath.row].warningText != nil, accountInfo.cloudProviderType.accountRecoveryMode == .reauthenticate {
			coordinator?.selectedAccountRequiringSignIn(accountInfo)
		} else {
			coordinator?.selectedAccount(accountInfo)
		}
	}

	// MARK: - ASWebAuthenticationPresentationContextProviding

	func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
		guard let window = UIApplication.shared.windows.first else {
			DDLogInfo("No window could be found as presentation anchor.")
			return ASPresentationAnchor()
		}
		return window
	}

	// MARK: - Internal

	private func handleLogout(of account: AccountInfo) {
		do {
			try removeRow(withUID: account.accountUID)
		} catch {
			handleError(error)
		}
	}

	private func presentUserConfirmationForLogout(of account: AccountInfo) async -> Bool {
		let alert = await viewModel.removeAlert(unsentFiles: viewModel.countUnsentFiles(ofRowWithUID: account.accountUID))
		return await presentAlert(title: alert.title,
		                          message: alert.message,
		                          buttons: [
		                          	AlertButton(title: viewModel.removeButtonTitle, style: .destructive, value: true),
		                          	AlertButton(title: LocalizedString.getValue("common.button.cancel"), style: .cancel, value: false)
		                          ]) ?? false
	}

	private func supportsEditing(_ cloudProviderType: CloudProviderType) -> Bool {
		return cloudProviderType.accountRecoveryMode == .editExisting
	}
}

#if DEBUG

import Combine
import CryptomatorCommonCore
import SwiftUI

private class AccountListViewModelMock: AccountListViewModelProtocol {
	let removeButtonTitle = ""

	func removeAlert(unsentFiles: UnsentFiles) -> ListViewModelAlertContent {
		return ListViewModelAlertContent(title: "", message: "")
	}

	func countUnsentFiles(ofRowWithUID uid: String) async -> UnsentFiles {
		return .count(0)
	}

	let headerTitle = "Accounts"

	let emptyListMessage = ""

	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never> {
		Just(.success(accounts)).eraseToAnyPublisher()
	}

	let cloudProviderType = CloudProviderType.googleDrive
	let signOutErrorPublisher = Empty<Error, Never>().eraseToAnyPublisher()

	let accounts = [AccountCellContent(mainLabelText: "John AppleSeed", detailLabelText: "j.appleseed@icloud.com")]
	let accountInfos = [AccountInfo]()
	let rowUIDs = [String]()
	let title = "Google Drive"

	func refreshItems() {}

	func moveRow(at sourceIndex: Int, to destinationIndex: Int) throws {}
	func removeRow(at index: Int) throws {}
	func startListenForChanges(onError: @escaping (Error) -> Void, onChange: @escaping () -> Void) {}
}

struct AccountListVCPreview: PreviewProvider {
	static var previews: some View {
		AccountListViewController(with: AccountListViewModelMock()).toPreview()
	}
}
#endif
