//
//  VaultListViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class VaultListViewControllerTests: XCTestCase {
	func testReturningToAppRefreshesLockStates() async throws {
		let viewModel = VaultListViewModelStub()
		let viewController = VaultListViewController(with: viewModel)
		viewController.loadViewIfNeeded()

		NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

		try await waitUntil { viewModel.refreshVaultLockStatesCallsCount == 1 }
	}
}

class VaultListViewModelStub: VaultListViewModelProtocol {
	let headerTitle = ""
	let emptyListMessage = ""
	let rowUIDs = [String]()
	private(set) var refreshVaultLockStatesCallsCount = 0

	let removeButtonTitle = ""
	private let vaults: [VaultInfo]

	init(vaults: [VaultInfo] = []) {
		self.vaults = vaults
	}

	func removeAlert(unsentFiles _: UnsentFiles) -> ListViewModelAlertContent {
		return ListViewModelAlertContent(title: "", message: "")
	}

	func countUnsentFiles(ofRowWithUID _: String) async -> UnsentFiles {
		return .count(0)
	}

	func moveRow(at _: Int, to _: Int) throws {}

	func removeRow(at _: Int, acceptedLoss _: UnsentFiles) throws {}

	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never> {
		return Just(.success(vaults.map { VaultCellViewModel(vault: $0) })).eraseToAnyPublisher()
	}

	func refreshVaultLockStates() async throws {
		refreshVaultLockStatesCallsCount += 1
	}
}
