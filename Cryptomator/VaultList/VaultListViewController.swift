//
//  VaultListViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 04.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import Dependencies
import Foundation
import UIKit

class VaultListViewController: ListViewController<VaultCellViewModel> {
	weak var coordinator: MainCoordinator?

	private let viewModel: VaultListViewModelProtocol
	private var willEnterForegroundObserver: NSObjectProtocol?
	private var premiumStatusDidRefreshObserver: NSObjectProtocol?
	@Dependency(\.fullVersionChecker) private var fullVersionChecker

	#if !ALWAYS_PREMIUM
	private var december2026BannerView: UIView?
	#endif

	init(with viewModel: VaultListViewModelProtocol) {
		self.viewModel = viewModel
		super.init(viewModel: viewModel)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = "Cryptomator"
		let settingsSymbol = UIImage(systemName: "gearshape")
		let settingsButton = UIBarButtonItem(image: settingsSymbol, style: .plain, target: self, action: #selector(showSettings))
		navigationItem.leftBarButtonItem = settingsButton
		let addNewVaulButton = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addNewVault))
		navigationItem.rightBarButtonItem = addNewVaulButton

		willEnterForegroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.refreshVaultLockStates()
			}
		}

		premiumStatusDidRefreshObserver = NotificationCenter.default.addObserver(forName: .premiumStatusDidRefresh, object: PremiumManager.shared, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.premiumStatusDidRefresh()
			}
		}

		#if !ALWAYS_PREMIUM
		if SalePromo.shared.shouldShowDecember2026Banner() {
			showDecember2026Banner()
		}
		#endif
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		refreshVaultLockStates()
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		if CryptomatorUserDefaults.shared.showOnboardingAtStartup {
			coordinator?.showOnboarding()
		} else {
			showTrialExpiredIfNeeded()
		}
	}

	private func premiumStatusDidRefresh() {
		showTrialExpiredIfNeeded()
		#if !ALWAYS_PREMIUM
		if december2026BannerView != nil, !SalePromo.shared.shouldShowDecember2026Banner() {
			dismissDecember2026Banner()
		}
		#endif
	}

	private func showTrialExpiredIfNeeded() {
		guard PremiumManager.shared.hasRefreshedSinceLaunch,
		      viewIfLoaded?.window != nil,
		      navigationController?.presentedViewController == nil,
		      !CryptomatorUserDefaults.shared.showOnboardingAtStartup,
		      fullVersionChecker.shouldOfferTrialExpiredPrompt,
		      !CryptomatorUserDefaults.shared.showedTrialExpiredAtStartup else {
			return
		}
		coordinator?.showTrialExpired()
	}

	private func refreshVaultLockStates() {
		Task {
			do {
				try await viewModel.refreshVaultLockStates()
			} catch {
				DDLogError("Refresh vault lock states failed with error: \(error)")
			}
		}
	}

	override func registerCells() {
		tableView.register(VaultCell.self, forCellReuseIdentifier: "VaultCell")
	}

	override func configureDataSource() {
		dataSource = EditableDataSource<Section, VaultCellViewModel>(tableView: tableView, cellProvider: { tableView, _, cellViewModel in
			let cell = tableView.dequeueReusableCell(withIdentifier: "VaultCell") as? VaultCell
			cell?.configure(with: cellViewModel)
			return cell
		})
	}

	override func setEditing(_ editing: Bool, animated: Bool) {
		super.setEditing(editing, animated: animated)
		header.isEditing = editing
	}

	override func removeRow(at indexPath: IndexPath) throws {
		guard let vaultCellViewModel = dataSource?.itemIdentifier(for: indexPath) else {
			return
		}
		try super.removeRow(at: indexPath)
		coordinator?.removedVault(vaultCellViewModel.vault)
	}

	@objc func addNewVault() {
		setEditing(false, animated: true)
		coordinator?.addVault()
	}

	@objc func showSettings() {
		setEditing(false, animated: true)
		coordinator?.showSettings()
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		super.tableView(tableView, didSelectRowAt: indexPath)
		if let vaultCellViewModel = dataSource?.itemIdentifier(for: indexPath) {
			coordinator?.showVaultDetail(for: vaultCellViewModel.vault)
		}
	}

	// MARK: - Sale Promo Banner

	#if !ALWAYS_PREMIUM
	private func showDecember2026Banner() {
		let banner = UIView()
		banner.backgroundColor = UIColor.cryptomatorPrimary
		banner.translatesAutoresizingMaskIntoConstraints = false
		banner.layer.cornerRadius = 12
		banner.layer.masksToBounds = true

		let emojiLabel = UILabel()
		emojiLabel.text = SalePromo.december2026Emoji
		emojiLabel.translatesAutoresizingMaskIntoConstraints = false
		emojiLabel.setContentHuggingPriority(.required, for: .horizontal)
		emojiLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		let textLabel = UILabel()
		textLabel.text = "Lifetime License is \(SalePromo.december2026Discount)!"
		textLabel.textColor = .white
		textLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
		textLabel.adjustsFontSizeToFitWidth = true
		textLabel.minimumScaleFactor = 0.5
		textLabel.numberOfLines = 2
		textLabel.translatesAutoresizingMaskIntoConstraints = false

		let dismissButton = UIButton(type: .close)
		dismissButton.addTarget(self, action: #selector(dismissDecember2026Banner), for: .touchUpInside)
		dismissButton.translatesAutoresizingMaskIntoConstraints = false
		dismissButton.setContentHuggingPriority(.required, for: .horizontal)
		dismissButton.setContentCompressionResistancePriority(.required, for: .horizontal)

		banner.addSubview(emojiLabel)
		banner.addSubview(textLabel)
		banner.addSubview(dismissButton)

		NSLayoutConstraint.activate([
			emojiLabel.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
			emojiLabel.centerYAnchor.constraint(equalTo: banner.centerYAnchor),

			textLabel.leadingAnchor.constraint(equalTo: emojiLabel.trailingAnchor, constant: 8),
			textLabel.centerYAnchor.constraint(equalTo: banner.centerYAnchor),

			dismissButton.leadingAnchor.constraint(equalTo: textLabel.trailingAnchor, constant: 8),
			dismissButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -16),
			dismissButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor)
		])

		let tapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(december2026BannerTapped))
		banner.addGestureRecognizer(tapGestureRecognizer)

		view.addSubview(banner)

		NSLayoutConstraint.activate([
			banner.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
			banner.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
			banner.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
			banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
			banner.heightAnchor.constraint(equalToConstant: 50)
		])

		december2026BannerView = banner
	}

	@objc private func dismissDecember2026Banner() {
		UIView.animate(withDuration: 0.3, animations: {
			self.december2026BannerView?.alpha = 0
		}, completion: { _ in
			self.december2026BannerView?.removeFromSuperview()
			self.december2026BannerView = nil
		})
		CryptomatorUserDefaults.shared.december2026BannerDismissed = true
	}

	@objc private func december2026BannerTapped() {
		coordinator?.showPurchase()
	}
	#endif
}
