//
//  VaultAccessErrorViewController.swift
//  Cryptomator
//
//  Created by Majid Achhoud on 08.10.24.
//  Copyright © 2024 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

class VaultAccessErrorViewController: UITableViewController {
	enum Reason {
		case unauthorized
		case relinkNeeded(VaultRelinkNeed)
		case credentialMissing
		case operationRunning
	}

	weak var coordinator: FileProviderCoordinator?
	private var vaultName: String
	private let reason: Reason

	private lazy var openCryptomatorCell: UITableViewCell = {
		let cell = UITableViewCell()
		cell.textLabel?.text = LocalizedString.getValue("fileProvider.onboarding.button.openCryptomator")
		cell.textLabel?.textColor = .cryptomatorPrimary
		return cell
	}()

	init(vaultName: String, reason: Reason) {
		self.vaultName = vaultName
		self.reason = reason
		super.init(style: .insetGrouped)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = vaultName
		let doneButton = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(done))
		navigationItem.rightBarButtonItem = doneButton
		tableView.backgroundColor = .cryptomatorBackground
		tableView.cellLayoutMarginsFollowReadableWidth = true
	}

	@objc func done() {
		coordinator?.endRequest(.canceled)
	}

	override func numberOfSections(in tableView: UITableView) -> Int {
		return 1
	}

	// MARK: - UITableViewDataSource

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		return 1
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		return openCryptomatorCell
	}

	// MARK: - UITableViewDelegate

	override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
		return VaultAccessErrorHeaderView(vaultName: vaultName, reason: reason)
	}

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		coordinator?.openCryptomatorApp()
	}
}

private class VaultAccessErrorHeaderView: LargeHeaderFooterView {
	init(vaultName: String, reason: VaultAccessErrorViewController.Reason) {
		let config = UIImage.SymbolConfiguration(pointSize: 120)
		let symbolImage = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: config)?.withTintColor(.systemYellow, renderingMode: .alwaysOriginal)

		let infoText = String(format: LocalizedString.getValue(VaultAccessErrorHeaderView.infoTextKey(for: reason)), vaultName)

		super.init(image: symbolImage, infoText: infoText)
	}

	private static func infoTextKey(for reason: VaultAccessErrorViewController.Reason) -> String {
		switch reason {
		case .unauthorized:
			return "fileProvider.error.unauthorized.signIn.text"
		case .relinkNeeded(.folderAccessLost):
			return "fileProvider.error.vaultFolderAccessLost.text"
		case .relinkNeeded(.folderNotFound):
			return "fileProvider.error.vaultFolderNotFound.text"
		case .relinkNeeded(.hubVaultFolderNotFound):
			return "fileProvider.error.hubVaultFolderNotFound.text"
		case .credentialMissing:
			return "fileProvider.error.credentialMissing.text"
		case .operationRunning:
			return "fileProvider.error.operationRunning.text"
		}
	}
}
