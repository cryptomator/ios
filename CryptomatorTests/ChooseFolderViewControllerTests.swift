//
//  ChooseFolderViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import FileProvider
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class ChooseFolderViewControllerTests: XCTestCase {
	private let accessDenied = SMBError.status(0xC000_0022)
	private var coordinator: FolderChoosingCoordinator!
	private var window: UIWindow!

	override func setUp() async throws {
		try await super.setUp()
		coordinator = FolderChoosingCoordinator()
		window = try showInWindow(coordinator.navigationController)
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testTopLevelThatIsOffLimitsOffersToEnterAPath() async throws {
		for (enteredPath, expectedPath) in [("Folder/Subfolder", "/Folder/Subfolder"), ("/Folder/", "/Folder"), (" Folder\\Subfolder ", "/Folder/Subfolder")] {
			let viewController = try await showFolderChooser(at: "/", error: accessDenied)
			XCTAssertEqual(1, viewController.tableView.numberOfRows(inSection: 0))
			XCTAssertNil(viewController.presentedViewController)

			viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
			let alert = try XCTUnwrap(viewController.presentedViewController as? UIAlertController)
			alert.textFields?.first?.text = enteredPath
			try await dismissAlert(of: viewController)
			try XCTUnwrap(alert.preferredAction).trigger()

			XCTAssertEqual(CloudPath(expectedPath), coordinator.shownPaths.last, enteredPath)
		}
	}

	func testEmptyPathOpensNothing() async throws {
		let viewController = try await showFolderChooser(at: "/", error: accessDenied)
		viewController.tableView(viewController.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
		let alert = try await dismissAlert(of: viewController)
		try XCTUnwrap(alert.preferredAction).trigger()
		XCTAssert(coordinator.shownPaths.isEmpty)
	}

	/// A mistyped path leads to a folder that doesn't exist.
	func testOnlyAReachableFolderCanBeChosen() async throws {
		let vaultInfo = VaultInfo(vaultAccount: VaultAccount(vaultUID: "vault-1", delegateAccountUID: "account", vaultPath: CloudPath("/Old/Vault"), vaultName: "Vault"), cloudProviderAccount: CloudProviderAccount(accountUID: "account", cloudProviderType: .smb), vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: "vault-1"))
		let screens: [(CloudPath, CloudProvider) -> ChooseFolderViewController] = [
			{ CreateNewVaultChooseFolderViewController(with: CreateNewVaultChooseFolderViewModel(vaultName: "Vault", cloudPath: $0, provider: $1, accountUID: "account")) },
			{ MoveVaultViewController(viewModel: MoveVaultViewModel(provider: $1, currentFolderChoosingCloudPath: $0, vaultInfo: vaultInfo, domain: NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("vault-1"), displayName: "Vault", pathRelativeToDocumentStorage: "vault-1"))) }
		]
		for makeScreen in screens {
			for (path, error, isUsable) in [("/", accessDenied as Error, false), ("/Mistyped", CloudProviderError.itemNotFound, false), ("/File", CloudProviderError.itemTypeMismatch, false), ("/Folder", CloudProviderError.noInternetConnection, true)] {
				let provider = makeProvider(error: error)
				let viewController = try await show(makeScreen(CloudPath(path), provider))
				let assertUsable = { (isUsable: Bool, message: String) in
					XCTAssertEqual(isUsable, viewController.navigationItem.rightBarButtonItem?.isEnabled, message)
					XCTAssertEqual(isUsable, viewController.toolbarItems?.last?.isEnabled, message)
				}
				assertUsable(isUsable, "\(type(of: viewController)) \(path)")
				let emptyFooter = LocalizedString.getValue("chooseFolder.emptyFolder.footer")
				if !isUsable {
					XCTAssertNotEqual(emptyFooter, viewController.tableView(viewController.tableView, titleForFooterInSection: 0), path)
				}
				if path != "/" {
					try await dismissAlert(of: viewController)
				}

				// Somebody created the folder meanwhile.
				provider.fetchItemListForFolderAtWithPageTokenThrowableError = nil
				provider.fetchItemListForFolderAtWithPageTokenReturnValue = CloudItemList(items: [])
				viewController.pullToRefresh()
				try await waitUntil { viewController.refreshControl?.isRefreshing == false && viewController.toolbarItems?.last?.isEnabled == true }
				assertUsable(true, "\(type(of: viewController)) \(path) after a refresh")
				XCTAssertEqual(emptyFooter, viewController.tableView(viewController.tableView, titleForFooterInSection: 0), path)
			}
		}
	}

	func testOtherErrorsAreShown() async throws {
		for (path, error) in [("/Folder", accessDenied as Error), ("/", CloudProviderError.unauthorized), ("/", SMBError.unexpectedResponse)] {
			let viewController = try await showFolderChooser(at: path, error: error)
			XCTAssertEqual(0, viewController.tableView.numberOfRows(inSection: 0), "\(path) \(error)")
			let alert = try await dismissAlert(of: viewController)
			XCTAssertEqual(LocalizedString.getValue("common.alert.error.title"), alert.title, "\(path) \(error)")
		}
	}

	func testChangedServerKeyIsRemembered() async throws {
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		var deniedAccountUIDs = [String?]()
		let subscriber = NotificationCenter.default.publisher(for: .accountAccessWasDenied).sink { deniedAccountUIDs.append($0.object as? String) }
		defer { subscriber.cancel() }
		let viewController = try await show(ChooseFolderViewController(with: ChooseFolderViewModel(canCreateFolder: true, cloudPath: CloudPath("/"), provider: makeProvider(error: serverKeyChangedErrorMock), accountUID: "account", signInStatusManager: signInStatusManagerMock)))
		try await dismissAlert(of: viewController)
		XCTAssertEqual(["account"], signInStatusManagerMock.markServerKeyChangedForAccountUIDReceivedInvocations)
		XCTAssertEqual(["account"], deniedAccountUIDs)
	}

	private func showFolderChooser(at path: String, error: Error) async throws -> ChooseFolderViewController {
		return try await show(ChooseFolderViewController(with: ChooseFolderViewModel(canCreateFolder: true, cloudPath: CloudPath(path), provider: makeProvider(error: error), accountUID: "account")))
	}

	/// Returns once the listing ended.
	private func show<T: ChooseFolderViewController>(_ viewController: T) async throws -> T {
		viewController.coordinator = coordinator
		coordinator.navigationController.setViewControllers([viewController], animated: false)
		viewController.loadViewIfNeeded()
		try await waitUntil { viewController.viewModel.isTopLevelOffLimits && viewController.refreshControl?.isRefreshing == false || viewController.presentedViewController is UIAlertController }
		return viewController
	}

	private func makeProvider(error: Error) -> CryptomatorCommonCore.CloudProviderMock {
		let provider = CryptomatorCommonCore.CloudProviderMock()
		provider.fetchItemListForFolderAtWithPageTokenThrowableError = error
		return provider
	}
}

private class FolderChoosingCoordinator: FolderChoosing, Coordinator {
	var childCoordinators = [Coordinator]()
	var navigationController = UINavigationController()
	var shownPaths = [CloudPath]()

	func start() {}

	func showItems(for path: CloudPath) {
		shownPaths.append(path)
	}

	func close() {}
	func chooseItem(_: Item) {}
	func showCreateNewFolder(parentPath _: CloudPath, delegate _: ChooseFolderViewModelProtocol?) {}
	func handleError(error _: Error) {}
}
