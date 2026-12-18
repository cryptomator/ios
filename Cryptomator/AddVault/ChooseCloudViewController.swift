//
//  ChooseCloudViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 18.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation
import UIKit

class ChooseCloudViewController: BaseUITableViewController {
	weak var coordinator: CloudChoosing?

	private let viewModel: ChooseCloudViewModel

	init(viewModel: ChooseCloudViewModel) {
		self.viewModel = viewModel
		super.init()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		tableView.register(CloudCell.self, forCellReuseIdentifier: "ChooseCloudCell")
	}

	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		viewModel.reload()
		tableView.reloadData()
	}

	// MARK: - UITableViewDataSource

	override func numberOfSections(in tableView: UITableView) -> Int {
		return viewModel.sections.count
	}

	override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		return viewModel.sections[section].clouds.count
	}

	override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		// swiftlint:disable:next force_cast
		let cell = tableView.dequeueReusableCell(withIdentifier: "ChooseCloudCell", for: indexPath) as! CloudCell
		let cloudProviderType = viewModel.sections[indexPath.section].clouds[indexPath.row]
		cell.cloudProviderType = cloudProviderType
		cell.setNeedsUpdateConfiguration()
		return cell
	}

	override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		return viewModel.sections[section].title
	}

	// MARK: - UITableViewDelegate

	override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		let cloudProviderType = viewModel.sections[indexPath.section].clouds[indexPath.row]
		coordinator?.showAccountList(for: cloudProviderType)
	}

	override func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
		// Prevents the header title from being displayed in uppercase
		guard let headerView = view as? UITableViewHeaderFooterView else {
			return
		}
		headerView.textLabel?.text = viewModel.sections[section].title
	}
}

#if DEBUG
import SwiftUI

struct ChooseCloudVCPreview: PreviewProvider {
	static var previews: some View {
		ChooseCloudViewController(viewModel: ChooseCloudViewModel(builtInClouds: [.dropbox, .googleDrive, .webDAV(type: .custom), .localFileSystem(type: .iCloudDrive)], questionHeader: "Preview Header Title", hasAccounts: { $0 == .dropbox })).toPreview()
	}
}
#endif
