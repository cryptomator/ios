//
//  AddLocalVaultViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class AddLocalVaultViewControllerTests: XCTestCase {
	private let documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
	private var viewModel: AddLocalVaultViewModelStub!
	private var coordinator: LocalVaultCoordinatorStub!
	private var viewController: PresentationRecordingViewController!
	private var window: UIWindow!

	override func setUp() async throws {
		try await super.setUp()
		viewModel = AddLocalVaultViewModelStub(selectedLocalFileSystemType: .custom)
		viewController = PresentationRecordingViewController(viewModel: viewModel)
		let navigationController = UINavigationController(rootViewController: viewController)
		coordinator = LocalVaultCoordinatorStub(navigationController: navigationController)
		viewController.coordinator = coordinator
		window = try showInWindow(navigationController)
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		viewController = nil
		coordinator = nil
		viewModel = nil
		try await super.tearDown()
	}

	func testSlowFolderShowsProgressUntilItIsRead() async throws {
		let reading = OneShotSignal<Void>()
		viewModel.readFolder = { try await reading.value }
		pickFolder()
		try await waitUntil { self.viewController.presentedViewController != nil }
		XCTAssertEqual(0, coordinator.shownResultsCount)

		reading.fulfill(())

		try await waitUntil { self.coordinator.shownResultsCount == 1 }
		XCTAssertNil(viewController.presentedViewController)
	}

	func testFolderThatIsReadAtOnceShowsNoProgress() async throws {
		pickFolder()

		try await waitUntil { self.coordinator.shownResultsCount == 1 }
		XCTAssertEqual(0, viewController.presentationsCount)
	}

	func testFailureIsReportedAfterTheProgressIsGone() async throws {
		let reading = OneShotSignal<Void>()
		viewModel.readFolder = {
			try await reading.value
			throw OpenExistingLocalVaultViewModelError.noVaultFound
		}
		pickFolder()
		try await waitUntil { self.viewController.presentedViewController != nil }

		reading.fulfill(())

		try await waitUntil { !self.coordinator.failures.isEmpty }
		XCTAssertNil(viewController.presentedViewController)
		XCTAssertEqual(0, coordinator.shownResultsCount)
	}

	private func pickFolder() {
		viewController.documentPicker(documentPicker, didPickDocumentsAt: [URL(fileURLWithPath: "/Folder", isDirectory: true)])
	}
}

private class PresentationRecordingViewController: AddLocalVaultViewController {
	private(set) var presentationsCount = 0

	override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
		presentationsCount += 1
		super.present(viewControllerToPresent, animated: flag, completion: completion)
	}
}

private class AddLocalVaultViewModelStub: OpenExistingLocalVaultViewModel {
	var readFolder: () async throws -> Void = {}

	override func addVault(for credential: LocalFileSystemCredential) async throws -> LocalFileSystemAuthenticationResult {
		try await readFolder()
		let account = CloudProviderAccount(accountUID: credential.identifier, cloudProviderType: .localFileSystem(type: .custom))
		return LocalFileSystemAuthenticationResult(credential: credential, account: account, item: Folder(path: CloudPath("/")))
	}
}

private class LocalVaultCoordinatorStub: LocalVaultAdding, Coordinator {
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController
	private(set) var shownResultsCount = 0
	private(set) var failures = [Error]()

	init(navigationController: UINavigationController) {
		self.navigationController = navigationController
	}

	func start() {}

	func validationFailed(with error: Error, at viewController: UIViewController) {
		failures.append(error)
	}

	func showPasswordScreen(for result: LocalFileSystemAuthenticationResult) {
		shownResultsCount += 1
	}
}
