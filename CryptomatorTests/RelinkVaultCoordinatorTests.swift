//
//  RelinkVaultCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class RelinkVaultCoordinatorTests: XCTestCase {
	private var window: UIWindow!
	private var rootViewController: UIViewController!
	private var navigationController: UINavigationController!
	private var viewModelMock: RelinkVaultViewModelMock!
	private var parentCoordinator: ParentCoordinatorStub!

	override func setUp() async throws {
		try await super.setUp()
		let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		rootViewController = UIViewController()
		navigationController = UINavigationController(rootViewController: rootViewController)
		// UIKit refuses to present the progress HUD and the error alert outside a window.
		window = UIWindow(windowScene: windowScene)
		window.rootViewController = navigationController
		window.makeKeyAndVisible()
		viewModelMock = RelinkVaultViewModelMock()
		parentCoordinator = ParentCoordinatorStub()
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		rootViewController = nil
		navigationController = nil
		viewModelMock = nil
		parentCoordinator = nil
		try await super.tearDown()
	}

	func testCloudRelinkPopsTheFolderChooserAndFinishes() async {
		let coordinator = createCoordinator(cloudProviderType: .dropbox)
		coordinator.start()
		XCTAssert(navigationController.topViewController is ChooseFolderViewController)

		coordinator.chooseItem(VaultDetailItem(name: "Moved", vaultPath: CloudPath("/Moved"), isLegacyVault: false))

		await fulfillment(of: [parentCoordinator.childFinished], timeout: 10.0)
		XCTAssertEqual([CloudPath("/Moved")], viewModelMock.relinkedCloudPaths)
		XCTAssertIdentical(rootViewController, navigationController.topViewController)
		XCTAssertNil(navigationController.presentedViewController)
	}

	func testFailedCloudRelinkKeepsTheFolderChooserOpen() async throws {
		viewModelMock.checkError = RelinkVaultViewModelError.differentVault
		let coordinator = createCoordinator(cloudProviderType: .dropbox)
		coordinator.start()

		coordinator.chooseItem(VaultDetailItem(name: "Other", vaultPath: CloudPath("/Other"), isLegacyVault: false))

		try await waitForErrorAlert()
		XCTAssert(viewModelMock.relinkedCloudPaths.isEmpty)
		XCTAssert(navigationController.topViewController is ChooseFolderViewController)
		XCTAssertEqual(1, parentCoordinator.childCoordinators.count)
	}

	func testLocalRelinkFinishesWithoutPopping() async {
		let coordinator = createCoordinator(cloudProviderType: .localFileSystem(type: .custom))
		let rootURL = URL(fileURLWithPath: "/Moved", isDirectory: true)

		coordinator.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.folder]), didPickDocumentsAt: [rootURL])

		await fulfillment(of: [parentCoordinator.childFinished], timeout: 10.0)
		XCTAssertEqual([rootURL], viewModelMock.relinkedLocalURLs)
		XCTAssertEqual([rootViewController], navigationController.viewControllers)
		XCTAssertNil(navigationController.presentedViewController)
	}

	func testFailedLocalRelinkFinishesAfterShowingTheError() async throws {
		viewModelMock.checkError = RelinkVaultViewModelError.differentVault
		let coordinator = createCoordinator(cloudProviderType: .localFileSystem(type: .custom))

		coordinator.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.folder]), didPickDocumentsAt: [URL(fileURLWithPath: "/Other", isDirectory: true)])

		await fulfillment(of: [parentCoordinator.childFinished], timeout: 10.0)
		try await waitForErrorAlert()
		XCTAssert(viewModelMock.relinkedLocalURLs.isEmpty)
	}

	// MARK: - Helpers

	private func createCoordinator(cloudProviderType: CloudProviderType) -> RelinkVaultCoordinator {
		let provider = CryptomatorCommonCore.CloudProviderMock()
		provider.fetchItemListForFolderAtWithPageTokenReturnValue = CloudItemList(items: [], nextPageToken: nil)
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		let cloudProviderAccount = CloudProviderAccount(accountUID: vaultAccount.delegateAccountUID, cloudProviderType: cloudProviderType)
		let vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: vaultAccount.vaultUID))
		let coordinator = RelinkVaultCoordinator(vaultInfo: vaultInfo, viewModel: viewModelMock, navigationController: navigationController, cloudProviderManager: CloudProviderManagerStub(provider: provider))
		coordinator.parentCoordinator = parentCoordinator
		parentCoordinator.childCoordinators.append(coordinator)
		return coordinator
	}

	private func waitForErrorAlert() async throws {
		let deadline = ContinuousClock.now + .seconds(10)
		while !(navigationController.presentedViewController is UIAlertController), ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(50))
		}
		XCTAssert(navigationController.presentedViewController is UIAlertController)
	}
}

@MainActor
private class RelinkVaultViewModelMock: RelinkVaultViewModelProtocol {
	var checkError: Error?
	var relinkedLocalURLs = [URL]()
	var relinkedCloudPaths = [CloudPath]()
	private let target = VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil)

	func checkLocalFolder(at rootURL: URL) async throws -> VaultRelinkTarget {
		if let checkError {
			throw checkError
		}
		return target
	}

	func checkCloudFolder(at vaultPath: CloudPath, provider: CloudProvider) async throws -> VaultRelinkTarget {
		if let checkError {
			throw checkError
		}
		return target
	}

	func relinkLocalVault(to rootURL: URL, validated: VaultRelinkTarget) async throws {
		relinkedLocalURLs.append(rootURL)
	}

	func relinkCloudVault(to vaultPath: CloudPath, validated: VaultRelinkTarget) async throws {
		relinkedCloudPaths.append(vaultPath)
	}
}

@MainActor
private class ParentCoordinatorStub: Coordinator {
	let childFinished = XCTestExpectation(description: "The relink coordinator finished")
	var navigationController = UINavigationController()
	var childCoordinators = [Coordinator]() {
		didSet {
			if childCoordinators.count < oldValue.count {
				childFinished.fulfill()
			}
		}
	}

	func start() {}
}
