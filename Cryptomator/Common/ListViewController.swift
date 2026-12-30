//
//  ListViewController.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 15.11.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import UIKit

class ListViewController<T: TableViewCellViewModel>: BaseUITableViewController {
	nonisolated enum Section {
		case main
	}

	lazy var header = EditableTableViewHeader(title: viewModel.headerTitle)
	lazy var subscribers = Set<AnyCancellable>()
	var dataSource: EditableDataSource<Section, T>?
	private let viewModel: ListViewModel
	private lazy var emptyListMessage = EmptyListMessage(message: viewModel.emptyListMessage)
	private var firstTimeLoading = true
	private var lastSelectedCellViewModel: T?

	init(viewModel: ListViewModel) {
		self.viewModel = viewModel
		super.init()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		header.editButton.addTarget(self, action: #selector(editButtonToggled), for: .touchUpInside)
		registerCells()
		configureDataSource()
		dataSource?.moveRowAction = { [weak self] tableView, sourceIndexPath, destinationIndexPath in
			self?.tableView(tableView, moveRowAt: sourceIndexPath, to: destinationIndexPath)
		}
		viewModel.startListenForChanges().sink { [weak self] result in
			switch result {
			case let .success(cellViewModels):
				self?.applySnapshot(cells: cellViewModels)
			case let .failure(error):
				self?.handleError(error)
			}
		}.store(in: &subscribers)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		(tableView.backgroundView as? EmptyListMessage)?.pointArrow(at: navigationItem.rightBarButtonItem)
	}

	func registerCells() {
		tableView.register(TableViewCell.self, forCellReuseIdentifier: "Cell")
	}

	func configureDataSource() {}

	func handleError(_ error: Error) {
		DDLogError("Error: \(error)")
	}

	func applySnapshot(cells: [TableViewCellViewModel]) {
		var snapshot = NSDiffableDataSourceSnapshot<Section, T>()
		snapshot.appendSections([.main])
		snapshot.appendItems(cells.compactMap({ $0 as? T }))
		dataSource?.apply(snapshot, animatingDifferences: false) { [weak self] in
			if snapshot.numberOfItems == 0 {
				self?.hideHeaderAndShowEmptyListMessage()
			} else {
				self?.header.isHidden = false
				self?.header.alpha = 1
				self?.tableView.backgroundView = nil
				self?.tableView.separatorStyle = .singleLine
				self?.tableView.contentInsetAdjustmentBehavior = .automatic
				self?.restoreSelection()
			}
			self?.firstTimeLoading = false
		}
	}

	override func setEditing(_ editing: Bool, animated: Bool) {
		super.setEditing(editing, animated: animated)
		header.isEditing = editing
		restoreSelection()
	}

	@objc func editButtonToggled() {
		setEditing(!isEditing, animated: true)
	}

	// MARK: - UITableViewDataSource

	override func tableView(_: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
		do {
			try viewModel.moveRow(at: sourceIndexPath.row, to: destinationIndexPath.row)
		} catch {
			handleError(error)
			return
		}
	}

	// MARK: - UITableViewDelegate

	override func tableView(_ tableView: UITableView, viewForHeaderInSection _: Int) -> UIView? {
		header.configure(with: tableView.traitCollection)
		return header
	}

	override func tableView(_: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
		let uid = viewModel.rowUIDs[indexPath.row]
		let deleteAction = UIContextualAction(style: .destructive, title: viewModel.removeButtonTitle) { _, _, completion in
			Task {
				await completion(self.removeRowAfterConfirmation(withUID: uid))
			}
		}
		return UISwipeActionsConfiguration(actions: [deleteAction])
	}

	override func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
		lastSelectedCellViewModel = dataSource?.itemIdentifier(for: indexPath)
	}

	// MARK: - Internal

	/// - Returns: `false` if the user declined or the removal failed.
	@discardableResult
	func removeRowAfterConfirmation(withUID uid: String) async -> Bool {
		let acceptedLoss = await confirmRemoval(buttonTitle: viewModel.removeButtonTitle,
		                                        countUnsentFiles: { await viewModel.countUnsentFiles(ofRowWithUID: uid) },
		                                        makeAlert: { viewModel.removeAlert(unsentFiles: $0) })
		guard let acceptedLoss else {
			return false
		}
		do {
			try removeRow(withUID: uid, acceptedLoss: acceptedLoss)
			return true
		} catch {
			handleError(error)
			return false
		}
	}

	/// Finds the row again, because the list can have changed while the user was asked.
	private func removeRow(withUID uid: String, acceptedLoss: UnsentFiles) throws {
		guard let row = viewModel.rowUIDs.firstIndex(of: uid) else {
			return
		}
		try removeRow(at: IndexPath(row: row, section: 0), acceptedLoss: acceptedLoss)
	}

	func removeRow(at indexPath: IndexPath, acceptedLoss: UnsentFiles) throws {
		try viewModel.removeRow(at: indexPath.row, acceptedLoss: acceptedLoss)
		guard let itemIdentifier = dataSource?.itemIdentifier(for: indexPath), var snapshot = dataSource?.snapshot() else {
			return
		}
		snapshot.deleteItems([itemIdentifier])
		dataSource?.apply(snapshot) {
			if snapshot.numberOfItems == 0 {
				self.hideHeaderAndShowEmptyListMessage(animated: true)
			}
		}
	}

	private var isEmpty: Bool {
		dataSource?.snapshot().numberOfItems == 0
	}

	func fadeOutHeader() async {
		await withCheckedContinuation { continuation in
			UIView.animate(withDuration: 0.5, animations: ({
				self.header.alpha = 0
			}), completion: { _ in continuation.resume() })
		}
	}

	func showEmptyListMessageAnimated() async {
		let emptyListMessage = self.emptyListMessage
		emptyListMessage.alpha = 0.0
		await withCheckedContinuation { continuation in
			UIView.animate(withDuration: 0.5, animations: ({
				emptyListMessage.alpha = 1.0
				self.tableView.backgroundView = emptyListMessage
				// Prevents `EmptyListMessage` from being placed under the navigation bar
				self.tableView.contentInsetAdjustmentBehavior = .never
				self.tableView.separatorStyle = .none
			}), completion: { _ in continuation.resume() })
		}
	}

	func hideHeaderAndShowEmptyListMessage() {
		hideHeaderAndShowEmptyListMessage(animated: !firstTimeLoading)
	}

	func hideHeaderAndShowEmptyListMessage(animated: Bool) {
		if animated {
			Task {
				// A failed removal or a new item can bring back a row before or while the header fades out.
				guard isEmpty else {
					return
				}
				await fadeOutHeader()
				guard isEmpty else {
					return
				}
				header.isHidden = true
				await showEmptyListMessageAnimated()
			}
		} else {
			header.isHidden = true
			tableView.backgroundView = emptyListMessage
			// Prevents `EmptyListMessage` from being placed under the navigation bar
			tableView.contentInsetAdjustmentBehavior = .never
			tableView.separatorStyle = .none
		}
	}

	func restoreSelection() {
		guard let splitViewController = splitViewController, !splitViewController.isCollapsed else {
			return
		}
		let snapshot = dataSource?.snapshot()
		let maybeLastSelectedCellViewModel = snapshot?.itemIdentifiers.first(where: { $0.hashValue == lastSelectedCellViewModel?.hashValue })
		if let lastSelectedCellViewModel = maybeLastSelectedCellViewModel, let lastSelectedIndexPath = dataSource?.indexPath(for: lastSelectedCellViewModel) {
			tableView.selectRow(at: lastSelectedIndexPath, animated: true, scrollPosition: .none)
		}
	}
}
