//
//  VaultDetailViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class VaultDetailViewControllerTests: XCTestCase {
	func testSectionsDidChangeReloadsTheTableBeforeReturning() {
		let viewModel = VaultDetailViewModelStub()
		let viewController = VaultDetailViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()
		XCTAssertEqual(2, viewController.tableView.numberOfSections)

		viewModel.numberOfSections = 3
		viewModel.sectionsDidChangeSubject.send()

		XCTAssertEqual(3, viewController.tableView.numberOfSections)
	}
}

private class VaultDetailViewModelStub: VaultDetailViewModelProtocol {
	var numberOfSections = 2
	let vaultUID = "vault-1"
	let vaultName = "Vault"
	let title = Bindable("Vault")
	let sectionsDidChangeSubject = PassthroughSubject<Void, Never>()

	var actionPublisher: AnyPublisher<Result<VaultDetailButtonAction, Error>, Never> {
		return Empty().eraseToAnyPublisher()
	}

	var sectionsDidChange: AnyPublisher<Void, Never> {
		return sectionsDidChangeSubject.eraseToAnyPublisher()
	}

	func numberOfRows(in section: Int) -> Int {
		return 0
	}

	func cellViewModel(for indexPath: IndexPath) -> BindableTableViewCellViewModel {
		return BindableTableViewCellViewModel()
	}

	func footerViewModel(for section: Int) -> HeaderFooterViewModel? {
		return nil
	}

	func didSelectRow(at indexPath: IndexPath) {}

	func removeVault() throws {}

	func lockVault() async throws {}

	func refreshVaultStatus() async throws {}

	func checkMoveLeftovers() async {}
}
