//
//  CreateNewFolderViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 18.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import os
import XCTest
@testable import Cryptomator

@MainActor
class CreateNewFolderViewModelTests: XCTestCase {
	private var cloudProviderMock: CloudProviderMockOld!
	var viewModel: CreateNewFolderViewModel!

	override func setUp() async throws {
		try await super.setUp()
		cloudProviderMock = CloudProviderMockOld()
		viewModel = CreateNewFolderViewModel(parentPath: CloudPath("/"), provider: cloudProviderMock)
	}

	func testCreateNewFolder() async throws {
		setFolderName("Foo")
		let folderPath = try await viewModel.createFolder()
		let expectedFolderPath = CloudPath("/Foo")
		XCTAssertEqual(expectedFolderPath, folderPath)
		XCTAssertEqual(1, cloudProviderMock.createdFolders.count)
		XCTAssertEqual(expectedFolderPath, cloudProviderMock.createdFolders[0])
	}

	func testCreateNewFolderForEmptyFolderName() async {
		XCTAssert(viewModel.folderName.isEmpty)
		await XCTAssertThrowsAsyncError(try await viewModel.createFolder()) { error in
			guard case CreateNewFolderViewModelError.emptyFolderName = error else {
				XCTFail("Threw wrong error: \(error)")
				return
			}
		}
		XCTAssertEqual(0, cloudProviderMock.createdFolders.count)
	}

	func testReturnButtonSupport() {
		let folderNameCellViewModel = viewModel.folderNameCellViewModel
		XCTAssert(folderNameCellViewModel.isInitialFirstResponder)
		let lastReturnButtonPressedRecorder = viewModel.lastReturnButtonPressed.recordNext(1)
		folderNameCellViewModel.returnButtonPressed()
		wait(for: lastReturnButtonPressedRecorder)
	}

	func testSwipingAwaySheetReleasesIt() throws {
		let parentCoordinator = AddVaultCoordinator(navigationController: UINavigationController())
		let child = AuthenticatedFolderCreationCoordinator(navigationController: UINavigationController(), provider: cloudProviderMock, parentPath: CloudPath("/"))
		child.parentCoordinator = parentCoordinator
		parentCoordinator.childCoordinators = [child]
		child.start()

		try swipeAway(child.navigationController)

		XCTAssert(parentCoordinator.childCoordinators.isEmpty)
	}

	func setFolderName(_ name: String) {
		viewModel.folderNameCellViewModel.input.value = name
	}
}

private final class CloudProviderMockOld: CloudProvider {
	private let createdFoldersState = OSAllocatedUnfairLock(initialState: [CloudPath]())

	var createdFolders: [CloudPath] {
		createdFoldersState.withLock { $0 }
	}

	@concurrent
	func fetchItemMetadata(at _: CloudPath) async throws -> CloudItemMetadata {
		throw CloudProviderError.noInternetConnection
	}

	@concurrent
	func fetchItemList(forFolderAt _: CloudPath, withPageToken _: String?) async throws -> CloudItemList {
		throw CloudProviderError.noInternetConnection
	}

	@concurrent
	func downloadFile(from _: CloudPath, to _: URL, progress _: Progress?, onTaskCreation _: (@concurrent @Sendable (URLSessionDownloadTask) async -> Void)?) async throws -> CloudItemMetadata {
		throw CloudProviderError.noInternetConnection
	}

	@concurrent
	func uploadFile(from _: URL, to _: CloudPath, mode _: CloudUploadMode, progress _: Progress?, onTaskCreation _: (@concurrent @Sendable (URLSessionUploadTask) async -> Void)?) async throws -> CloudItemMetadata {
		throw CloudProviderError.noInternetConnection
	}

	@concurrent
	func createFolder(at cloudPath: CloudPath) async throws {
		try createdFoldersState.withLock { createdFolders in
			if createdFolders.contains(cloudPath) {
				throw CloudProviderError.itemAlreadyExists
			}
			createdFolders.append(cloudPath)
		}
	}

	@concurrent
	func deleteFile(at _: CloudPath) async throws {
		throw CloudProviderError.noInternetConnection
	}

	@concurrent
	func deleteFolder(at _: CloudPath) async throws {
		throw CloudProviderError.noInternetConnection
	}

	@concurrent
	func moveFile(from _: CloudPath, to _: CloudPath) async throws {
		throw CloudProviderError.noInternetConnection
	}

	@concurrent
	func moveFolder(from _: CloudPath, to _: CloudPath) async throws {
		throw CloudProviderError.noInternetConnection
	}
}
