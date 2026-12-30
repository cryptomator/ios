//
//  VaultCell.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 12.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

class VaultCell: UITableViewCell, ConfigurableTableViewCell {
	private weak var viewModel: VaultCellViewModel?
	private var buttonSubscriber: AnyCancellable?
	private var detailSubscriber: AnyCancellable?

	private lazy var lockButton: ActionButton = {
		let button = ActionButton()
		let lockSymbol = UIImage(systemName: "lock.open.fill",
		                         withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .regular, scale: .default))
		button.setImage(lockSymbol, for: .normal)
		button.accessibilityLabel = LocalizedString.getValue("vaultDetail.button.lock")
		button.sizeToFit()
		button.isHidden = true
		button.primaryAction = { [weak self] _ in
			self?.lockButtonAction()
		}
		return button
	}()

	override init(style _: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: .subtitle, reuseIdentifier: reuseIdentifier)
		setCustomAccessoryView()
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(with viewModel: TableViewCellViewModel) {
		guard let viewModel = viewModel as? VaultCellViewModel else {
			return
		}
		configure(with: viewModel)
	}

	func configure(with viewModel: VaultCellViewModel) {
		buttonSubscriber = viewModel.lockButtonIsHidden.assign(to: \.isHidden, on: lockButton)
		self.viewModel = viewModel
		let vault = viewModel.vault
		imageView?.image = UIImage(vaultIconFor: vault.cloudProviderType, state: .normal)
		imageView?.highlightedImage = UIImage(vaultIconFor: vault.cloudProviderType, state: .highlighted)
		textLabel?.text = vault.vaultName
		detailSubscriber = viewModel.relinkNeed.combineLatest(viewModel.signInRequired, viewModel.serverKeyChanged, viewModel.credentialMissing).combineLatest(vault.pendingUploads.$value).sink { [weak self] accessState, pendingUploads in
			let (relinkNeed, signInRequired, serverKeyChanged, credentialMissing) = accessState
			let warning = VaultCell.warning(for: vault.cloudProviderType, relinkNeed: relinkNeed, signInRequired: signInRequired, serverKeyChanged: serverKeyChanged, credentialMissing: credentialMissing)
			self?.configureDetailTextLabel(for: vault, warning: warning, pendingUploads: pendingUploads)
		}
	}

	private static func warning(for cloudProviderType: CloudProviderType, relinkNeed: VaultRelinkNeed?, signInRequired: Bool, serverKeyChanged: Bool, credentialMissing: Bool) -> String? {
		if credentialMissing {
			return LocalizedString.getValue("vaultList.cell.credentialMissing")
		}
		if serverKeyChanged {
			return LocalizedString.getValue("vaultList.cell.serverKeyChanged")
		}
		if signInRequired, let signInRequiredWarningText = cloudProviderType.signInRequiredWarningText {
			return signInRequiredWarningText
		}
		return relinkNeed != nil ? LocalizedString.getValue("vaultList.cell.vaultFolderNotFound") : nil
	}

	private func configureDetailTextLabel(for vault: VaultInfo, warning: String?, pendingUploads: PendingUploads?) {
		defer {
			setNeedsLayout()
		}
		guard let warning else {
			detailTextLabel?.attributedText = nil
			detailTextLabel?.text = pendingUploads?.countText ?? vault.vaultPath.path
			detailTextLabel?.textColor = .secondaryLabel
			return
		}
		detailTextLabel?.attributedText = .warning(warning, font: detailTextLabel?.font ?? .preferredFont(forTextStyle: .subheadline))
	}

	private func setCustomAccessoryView() {
		let detailDisclosureIndicator = UIImageView(image: UIImage(systemName: "chevron.forward",
		                                                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold, scale: .default)))
		detailDisclosureIndicator.tintColor = .tertiaryLabel
		detailDisclosureIndicator.contentMode = .right
		let containerView = UIStackView(arrangedSubviews: [lockButton, detailDisclosureIndicator])
		let spacing: CGFloat = 10
		containerView.spacing = spacing
		let width = lockButton.bounds.width + detailDisclosureIndicator.bounds.width + spacing
		containerView.frame = CGRect(x: 0, y: 0, width: width, height: frame.height)
		accessoryView = containerView
	}

	private func lockButtonAction() {
		guard let viewModel else {
			return
		}
		Task {
			guard (try? await viewModel.lockVault()) != nil else {
				return
			}
			let feedbackGenerator = UINotificationFeedbackGenerator()
			feedbackGenerator.notificationOccurred(.success)
		}
	}
}
