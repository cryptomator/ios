//
//  RemovalConfirmationTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 30.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class RemovalConfirmationTests: XCTestCase {
	private var window: UIWindow!

	override func tearDown() async throws {
		window?.isHidden = true
		window = nil
		try await super.tearDown()
	}

	func testAsksAgainOnlyIfMoreFilesWouldBeLost() async throws {
		let viewController = UIViewController()
		window = try showInWindow(viewController)
		for (counts, toldFiles) in [
			([.count(0), .count(0)], [.count(0)]),
			([.count(2), .count(1)], [.count(2)]),
			([.count(0), .count(1), .count(1)], [.count(0), .count(1)]),
			([.count(1), .count(2), .count(3), .count(3)], [.count(1), .count(2), .count(3)]),
			([.count(0), .unknown], [.count(0), .unknown]),
			([.unknown], [.unknown])
		] as [([UnsentFiles], [UnsentFiles])] {
			let counter = UnsentFilesCounter(counts)
			let task = Task {
				await viewController.confirmRemoval(buttonTitle: "Remove", countUnsentFiles: { counter.next() }, makeAlert: { ListViewModelAlertContent(title: "Title", message: "\($0)") })
			}

			for files in toldFiles {
				let alertController = try await dismissAlert(of: viewController)
				XCTAssertEqual("\(files)", alertController.message, "\(counts)")
				try alertController.tapButton(.destructive)
			}

			let acceptedLoss = await task.value
			XCTAssertEqual(toldFiles.last, acceptedLoss, "\(counts)")
			XCTAssertEqual([], counter.counts, "\(counts)")
		}
	}

	func testScreenTakesNoInputWhileFilesAreCounted() async throws {
		let viewController = UIViewController()
		let navigationController = UINavigationController(rootViewController: viewController)
		window = try showInWindow(navigationController)
		let counts = [OneShotSignal<UnsentFiles>(), OneShotSignal<UnsentFiles>()]
		var startedCounts = 0
		let task = Task {
			await viewController.confirmRemoval(buttonTitle: "Remove", countUnsentFiles: {
				startedCounts += 1
				return await(try? counts[startedCounts - 1].value) ?? .unknown
			}, makeAlert: { _ in ListViewModelAlertContent(title: "Title", message: "Message") })
		}

		try await waitUntil { startedCounts == 1 }
		XCTAssertFalse(navigationController.view.isUserInteractionEnabled)
		counts[0].fulfill(.count(0))
		let alertController = try await dismissAlert(of: viewController)
		XCTAssert(navigationController.view.isUserInteractionEnabled)
		try alertController.tapButton(.destructive)

		try await waitUntil { startedCounts == 2 }
		XCTAssertFalse(navigationController.view.isUserInteractionEnabled)
		counts[1].fulfill(.count(0))
		let acceptedLoss = await task.value
		XCTAssertEqual(.count(0), acceptedLoss)
		XCTAssert(navigationController.view.isUserInteractionEnabled)
	}

	func testFileSavedWhileVaultListAsksIsNotDeletedUnasked() async throws {
		let viewModel = ListViewModelStub(row: VaultCellViewModel(vault: createDropboxVault()))
		let viewController = VaultListViewController(with: viewModel)
		window = try showInWindow(viewController)
		try await waitUntil { viewController.tableView.visibleCells.count == 1 }

		for (secondAnswer, acceptedLosses) in [(.cancel, []), (.destructive, [.count(1)])] as [(UIAlertAction.Style, [UnsentFiles])] {
			viewModel.counter.counts = [.count(0), .count(1), .count(1)]
			var results = [Bool]()
			let action = try XCTUnwrap(viewController.tableView(viewController.tableView, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0))?.actions.first)
			action.handler(action, UIView()) { results.append($0) }

			try await dismissAlert(of: viewController).tapButton(.destructive)
			let secondAlert = try await dismissAlert(of: viewController)
			XCTAssertEqual([], viewModel.acceptedLosses)
			XCTAssertEqual("count(1)", secondAlert.message)
			try secondAlert.tapButton(secondAnswer)

			try await waitUntil { !results.isEmpty }
			XCTAssertEqual([!acceptedLosses.isEmpty], results)
			XCTAssertEqual(acceptedLosses, viewModel.acceptedLosses)
		}
	}

	func testFileSavedWhileSignOutAsksIsNotDeletedUnasked() async throws {
		let viewModel = ListViewModelStub(row: AccountCellContent(mainLabelText: "Account", detailLabelText: nil))
		let viewController = AccountListViewController(with: viewModel)
		window = try showInWindow(viewController)
		try await waitUntil { viewController.tableView.visibleCells.count == 1 }
		let button = try XCTUnwrap(viewController.tableView.visibleCells.first as? AccountCell).accessoryButton

		for (secondAnswer, acceptedLosses) in [(.cancel, []), (.destructive, [.count(1)])] as [(UIAlertAction.Style, [UnsentFiles])] {
			viewModel.counter.counts = [.count(0), .count(1), .count(1)]
			viewController.showLogoutActionSheet(button)
			try await dismissAlert(of: viewController).tapButton(.destructive)

			try await dismissAlert(of: viewController).tapButton(.destructive)
			let secondAlert = try await dismissAlert(of: viewController)
			XCTAssertEqual([], viewModel.acceptedLosses)
			XCTAssertEqual("count(1)", secondAlert.message)
			try secondAlert.tapButton(secondAnswer)

			try await waitUntil { !button.isSelected }
			XCTAssertEqual(acceptedLosses, viewModel.acceptedLosses)
		}
	}
}

@MainActor
private class UnsentFilesCounter {
	var counts: [UnsentFiles]

	init(_ counts: [UnsentFiles] = []) {
		self.counts = counts
	}

	func next() -> UnsentFiles {
		return counts.removeFirst()
	}
}

private class ListViewModelStub: VaultListViewModelProtocol, AccountListViewModelProtocol {
	let counter = UnsentFilesCounter()
	/// Of the removals, in their order.
	private(set) var acceptedLosses = [UnsentFiles]()
	let headerTitle = ""
	let emptyListMessage = ""
	let removeButtonTitle = "Remove"
	let rowUIDs = ["uid-1"]
	let title = ""
	let cloudProviderType = CloudProviderType.dropbox
	let accounts = [AccountCellContent]()
	let accountInfos = [AccountInfo(cloudProviderAccount: CloudProviderAccount(accountUID: "uid-1", cloudProviderType: .dropbox), accountListPosition: AccountListPosition(id: nil, position: 0, accountUID: "uid-1"))]
	let signOutErrorPublisher = Empty<Error, Never>().eraseToAnyPublisher()
	private let row: TableViewCellViewModel

	init(row: TableViewCellViewModel) {
		self.row = row
	}

	func removeAlert(unsentFiles: UnsentFiles) -> ListViewModelAlertContent {
		return ListViewModelAlertContent(title: "", message: "\(unsentFiles)")
	}

	func countUnsentFiles(ofRowWithUID uid: String) async -> UnsentFiles {
		return counter.next()
	}

	func moveRow(at sourceIndex: Int, to destinationIndex: Int) throws {}

	func removeRow(at index: Int, acceptedLoss: UnsentFiles) throws {
		acceptedLosses.append(acceptedLoss)
	}

	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never> {
		return Just(.success([row])).eraseToAnyPublisher()
	}

	func refreshVaultLockStates() async throws {}
}
