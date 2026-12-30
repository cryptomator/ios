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

	func testReturningToAppRefreshesVaultStatus() async throws {
		let viewModel = VaultDetailViewModelStub()
		let viewController = VaultDetailViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()

		NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)

		try await waitUntil { viewModel.refreshVaultStatusCallsCount == 1 }
	}

	func testRemovedVaultIsReportedToCoordinator() {
		let viewModel = VaultDetailViewModelStub()
		let viewController = VaultDetailViewController(viewModel: viewModel)
		let vault = createDropboxVault()
		let coordinator = VaultDetailCoordinator(vaultInfo: vault, navigationController: UINavigationController())
		let delegate = RemoveVaultDelegateStub()
		coordinator.removedVaultDelegate = delegate
		viewController.coordinator = coordinator
		viewController.loadViewIfNeeded()

		viewModel.vaultWasRemovedSubject.send()

		XCTAssertEqual([vault.vaultUID], delegate.removedVaultUIDs)
	}

	func testFileSavedWhileRemovalAsksIsNotDeletedUnasked() async throws {
		let viewModel = VaultDetailViewModelStub()
		let viewController = VaultDetailViewController(viewModel: viewModel)
		let window = try showInWindow(viewController)
		defer { window.isHidden = true }

		for secondAnswer in [UIAlertAction.Style.cancel, .destructive] {
			viewModel.unsentFileCounts = [0, 1, 1]
			viewModel.actionSubject.send(.success(.removeVault))

			try await dismissAlert(of: viewController).tapButton(.destructive)
			let secondAlert = try await dismissAlert(of: viewController)
			// In the second round, this is also the check that Cancel removed nothing.
			XCTAssertEqual(0, viewModel.removeVaultCallsCount)
			XCTAssertEqual(UnsentFiles.count(1).removalMessage(forKey: "vaultList.remove.alert.message"), secondAlert.message)
			try secondAlert.tapButton(secondAnswer)
		}

		try await waitUntil { viewModel.removeVaultCallsCount == 1 }
	}
}

private class RemoveVaultDelegateStub: RemoveVaultDelegate {
	private(set) var removedVaultUIDs = [String]()

	func removedVault(_ vault: VaultInfo) {
		removedVaultUIDs.append(vault.vaultUID)
	}
}

private class VaultDetailViewModelStub: VaultDetailViewModelProtocol {
	var numberOfSections = 2
	let vaultUID = "vault-1"
	let vaultName = "Vault"
	let title = Bindable("Vault")
	let sectionsDidChangeSubject = PassthroughSubject<Void, Never>()
	let vaultWasRemovedSubject = PassthroughSubject<Void, Never>()
	let actionSubject = PassthroughSubject<Result<VaultDetailButtonAction, Error>, Never>()
	private(set) var refreshVaultStatusCallsCount = 0
	var unsentFileCounts = [Int]()
	private(set) var removeVaultCallsCount = 0

	var actionPublisher: AnyPublisher<Result<VaultDetailButtonAction, Error>, Never> {
		return actionSubject.eraseToAnyPublisher()
	}

	var sectionsDidChange: AnyPublisher<Void, Never> {
		return sectionsDidChangeSubject.eraseToAnyPublisher()
	}

	var vaultWasRemoved: AnyPublisher<Void, Never> {
		return vaultWasRemovedSubject.eraseToAnyPublisher()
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

	func countUnsentFiles() async -> UnsentFiles {
		return .count(unsentFileCounts.removeFirst())
	}

	func removeVault() throws {
		removeVaultCallsCount += 1
	}

	func lockVault() async throws {}

	func refreshVaultStatus() async throws {
		refreshVaultStatusCallsCount += 1
	}

	func checkMoveLeftovers() async {}
}
