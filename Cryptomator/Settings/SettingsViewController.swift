//
//  SettingsViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 04.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import Foundation
import UIKit

class SettingsViewController: StaticUITableViewController<SettingsSection> {
	weak var coordinator: SettingsCoordinator?

	private let viewModel: SettingsViewModel
	private var subscribers = Set<AnyCancellable>()

	init(viewModel: SettingsViewModel) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel)
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		let doneButton = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(done))
		navigationItem.rightBarButtonItem = doneButton
		refreshCacheSize()
		NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification).sink { [weak self] _ in
			self?.refreshCacheSize()
		}.store(in: &subscribers)
		CacheChangeNotification.publisher.throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true).sink { [weak self] in
			self?.refreshCacheSize()
		}.store(in: &subscribers)
		viewModel.showDebugModeWarning.sink { [weak self] in
			self?.showDebugModeAlert()
		}.store(in: &subscribers)
		viewModel.isRestoringPurchase.sink { [weak self] isRestoringPurchase in
			self?.isModalInPresentation = isRestoringPurchase
			self?.navigationItem.rightBarButtonItem?.isEnabled = !isRestoringPurchase
			self?.tableView.allowsSelection = !isRestoringPurchase
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: .premiumStatusDidRefresh, object: PremiumManager.shared).sink { [weak self] _ in
			self?.refreshRows()
		}.store(in: &subscribers)
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		refreshRows()
	}

	@objc func done() {
		coordinator?.close()
	}

	func showAbout() {
		coordinator?.showAbout()
	}

	func sendLogFile(sender: UIView) {
		try? coordinator?.sendLogFile(sourceView: sender)
	}

	func clearCache() {
		// Without a strong `self`, because a running request would otherwise keep a closed screen and its subscriptions alive.
		Task { [viewModel, weak self] in
			do {
				try await viewModel.clearCache()
			} catch {
				guard let self else {
					return
				}
				coordinator?.handleError(error, for: self)
			}
		}
	}

	func refreshCacheSize() {
		Task { [viewModel] in
			await viewModel.refreshCacheSize()
		}
	}

	func showCloudServices() {
		coordinator?.showCloudServices()
	}

	func showContact() {
		coordinator?.openContact()
	}

	func showRateApp() {
		coordinator?.openRateApp()
	}

	func restorePurchase() {
		let restore = viewModel.restorePurchase()
		Task {
			do {
				let result = try await restore.value
				await coordinator?.showRestoreResult(result)
			} catch PurchaseError.paymentCancelled {
				return
			} catch {
				coordinator?.handleError(error, for: self)
			}
		}
	}

	func showDebugModeAlert() {
		let alertController = UIAlertController(title: LocalizedString.getValue("common.alert.attention.title"), message: LocalizedString.getValue("settings.debugMode.alert.message"), preferredStyle: .alert)
		let okAction = UIAlertAction(title: LocalizedString.getValue("common.button.enable"), style: .default) { _ in
			self.viewModel.enableDebugMode()
		}
		let cancelAction = UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel) { _ in
			self.viewModel.disableDebugMode()
		}
		alertController.addAction(okAction)
		alertController.addAction(cancelAction)

		present(alertController, animated: true, completion: nil)
	}

	// MARK: - UITableViewDelegate

	// swiftlint:disable:next cyclomatic_complexity
	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		let cellViewModel = dataSource?.itemIdentifier(for: indexPath) as? ButtonCellViewModel<SettingsButtonAction>
		if cellViewModel?.accessoryType.value != .disclosureIndicator {
			tableView.deselectRow(at: indexPath, animated: true)
		}
		switch cellViewModel?.action {
		case .showAbout:
			showAbout()
		case .sendLogFile:
			guard let cell = tableView.cellForRow(at: indexPath) else {
				return
			}
			sendLogFile(sender: cell)
		case .clearCache:
			clearCache()
		case .showTrustedHubHosts:
			coordinator?.showTrustedHubHosts()
		case .showCloudServices:
			showCloudServices()
		case .showContact:
			showContact()
		case .showRateApp:
			showRateApp()
		case .showUnlockFullVersion:
			coordinator?.showUnlockFullVersion()
		case .showUpgradeToLifetime:
			coordinator?.showUpgradeToLifetime()
		case .showManageSubscriptions:
			coordinator?.showManageSubscriptions()
		case .restorePurchase:
			restorePurchase()
		case .showShortcutsGuide:
			coordinator?.openShortcutsGuide()
		case .none:
			break
		}
	}

	private func refreshRows() {
		applySnapshot(sections: viewModel.sections, animatingDifferences: false)
	}
}
