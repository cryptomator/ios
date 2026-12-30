//
//  VaultDetailViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 29.07.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit

class VaultDetailViewController: BaseUITableViewController {
	weak var coordinator: VaultDetailCoordinator?
	private let viewModel: VaultDetailViewModelProtocol
	private lazy var subscriber = Set<AnyCancellable>()

	init(viewModel: VaultDetailViewModelProtocol) {
		self.viewModel = viewModel
		super.init()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		viewModel.title.$value
			.receive(on: DispatchQueue.main)
			.sink { [weak self] title in
				self?.title = title
			}.store(in: &subscriber)
		title = viewModel.vaultName
		viewModel.actionPublisher
			.receive(on: DispatchQueue.main)
			.sink(receiveValue: { [weak self] result in
				self?.handleActionResult(result)
			}).store(in: &subscriber)
		// Reloads synchronously, because a footer update queued on the main queue would otherwise run against the old number of sections.
		viewModel.sectionsDidChange
			.sink { [weak self] in
				self?.tableView.reloadData()
			}.store(in: &subscriber)
		viewModel.vaultWasRemoved
			.sink { [weak self] in
				self?.coordinator?.removedVault()
			}.store(in: &subscriber)
		NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
			.sink { [weak self] _ in
				self?.refreshVaultLockStatus()
			}.store(in: &subscriber)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		refreshVaultLockStatus()
	}

	private func refreshVaultLockStatus() {
		Task {
			do {
				try await viewModel.refreshVaultStatus()
			} catch {
				coordinator?.handleError(error, for: self)
			}
		}
	}

	private func handleActionResult(_ result: Result<VaultDetailButtonAction, Error>) {
		switch result {
		case let .success(action):
			handleAction(action)
		case let .failure(error):
			coordinator?.handleError(error, for: self)
		}
	}

	// swiftlint:disable:next cyclomatic_complexity
	private func handleAction(_ action: VaultDetailButtonAction) {
		switch action {
		case .signInAgain:
			coordinator?.signInAgain()
		case .editAccount:
			coordinator?.editAccount()
		case .checkServerKey:
			coordinator?.checkServerKey()
		case .relinkVault:
			coordinator?.relinkVault()
		case .checkMoveLeftovers:
			Task {
				await viewModel.checkMoveLeftovers()
			}
		case .openVaultInFilesApp:
			FilesAppUtil.showFilesApp(forVaultUID: viewModel.vaultUID)
		case .lockVault:
			lockVault()
		case .removeVault:
			Task {
				await removeVault()
			}
		case let .showUnlockScreen(vault: vault, biometryTypeName: biometryType):
			showUnlockScreen(for: vault, biometryTypeName: biometryType)
		case .showRenameVault:
			coordinator?.renameVault()
		case .showMoveVault:
			coordinator?.moveVault()
		case .showChangeVaultPassword:
			coordinator?.changeVaultPassword()
		case .showRecoveryKey:
			coordinator?.showRecoveryKey()
		case .showResetPassword:
			coordinator?.resetPassword()
		case let .showKeepUnlockedScreen(currentKeepUnlockedDuration):
			coordinator?.showKeepUnlockedSettings(currentKeepUnlockedDuration: currentKeepUnlockedDuration)
		case .shareVault:
			coordinator?.showShareVault()
		}
	}

	// MARK: - UITableViewDelegate

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		if let cellViewModel = viewModel.cellViewModel(for: indexPath) as? ButtonCellViewModel<VaultDetailButtonAction>, !cellViewModel.isEnabled.value {
			return
		}
		tableView.deselectRow(at: indexPath, animated: true)
		viewModel.didSelectRow(at: indexPath)
	}

	// MARK: - UITableViewDataSource

	override func numberOfSections(in tableView: UITableView) -> Int {
		return viewModel.numberOfSections
	}

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		return viewModel.numberOfRows(in: section)
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cellViewModel = viewModel.cellViewModel(for: indexPath)
		let cell = cellViewModel.type.init(style: cellViewModel.cellStyle, reuseIdentifier: nil)
		cell.configure(with: cellViewModel)
		return cell
	}

	override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
		guard let footerViewModel = viewModel.footerViewModel(for: section) else {
			return nil
		}
		let footerView = footerViewModel.viewType.init()
		footerView.configure(with: footerViewModel)
		footerView.tableView = tableView
		return footerView
	}

	// MARK: Internal

	private func showUnlockScreen(for vault: VaultInfo, biometryTypeName: String) {
		Task {
			do {
				try await coordinator?.unlockVault(vault, biometryTypeName: biometryTypeName)
			} catch CocoaError.userCancelled {
				// The user cancelled the unlock, which needs no alert.
			} catch {
				coordinator?.handleError(error, for: self)
			}
			try? await viewModel.refreshVaultStatus()
		}
	}

	private func removeVault() async {
		let message = await viewModel.countUnsentFiles().removalMessage(forKey: "vaultList.remove.alert.message")
		let alertController = UIAlertController(title: LocalizedString.getValue("vaultList.remove.alert.title"), message: message, preferredStyle: .alert)
		let okAction = UIAlertAction(title: LocalizedString.getValue("common.button.remove"), style: .destructive) { _ in
			do {
				try self.viewModel.removeVault()
				self.coordinator?.removedVault()
			} catch {
				self.coordinator?.handleError(error, for: self)
			}
		}
		alertController.addAction(okAction)
		alertController.addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel))
		present(alertController, animated: true, completion: nil)
	}

	private func lockVault() {
		Task {
			do {
				try await viewModel.lockVault()
				let feedbackGenerator = UINotificationFeedbackGenerator()
				feedbackGenerator.notificationOccurred(.success)
			} catch {
				coordinator?.handleError(error, for: self)
			}
		}
	}
}
