//
//  SettingsViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Dependencies
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class SettingsViewControllerTests: XCTestCase {
	private var cacheControllerMock: CacheControllerMock!

	override func setUp() async throws {
		try await super.setUp()
		cacheControllerMock = CacheControllerMock()
	}

	func testCacheChangeRefreshesTheCacheSize() async throws {
		try await assertRefreshesTheCacheSize {
			CacheChangeNotification.post()
		}
	}

	func testReturningToTheAppRefreshesTheCacheSize() async throws {
		try await assertRefreshesTheCacheSize {
			NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
		}
	}

	func testClosedSettingsAreReleasedDuringARequest() async throws {
		let requestStarted = OneShotSignal<Void>()
		let cacheSizeInBytes = OneShotSignal<Int>()
		cacheControllerMock.getLocalCacheSizeInBytesClosure = {
			requestStarted.fulfill(())
			return try await cacheSizeInBytes.value
		}
		var viewController: SettingsViewController? = createSettingsViewController()
		weak let releasedViewController = viewController
		viewController?.loadViewIfNeeded()
		try await requestStarted.value

		viewController = nil

		try await waitUntil { releasedViewController == nil }
		cacheSizeInBytes.fulfill(0)
	}

	func testClosedSettingsAreReleasedWhileTheCacheIsCleared() async throws {
		let clearingStarted = OneShotSignal<Void>()
		let clearing = OneShotSignal<Void>()
		cacheControllerMock.clearCacheClosure = {
			clearingStarted.fulfill(())
			try await clearing.value
		}
		var viewController: SettingsViewController? = createSettingsViewController()
		weak let releasedViewController = viewController
		viewController?.loadViewIfNeeded()
		viewController?.clearCache()
		try await clearingStarted.value

		viewController = nil

		try await waitUntil { releasedViewController == nil }
		clearing.fulfill(())
	}

	func testFailedClearCacheShowsAnAlert() async throws {
		cacheControllerMock.getLocalCacheSizeInBytesClosure = { 1024 }
		cacheControllerMock.clearCacheClosure = {
			throw CacheControllerError.clearingFailed
		}
		let viewController = createSettingsViewController()
		let navigationController = UINavigationController(rootViewController: viewController)
		let coordinator = SettingsCoordinator(navigationController: navigationController)
		viewController.coordinator = coordinator
		let window = try showInWindow(navigationController)
		defer {
			window.isHidden = true
		}

		viewController.clearCache()

		let alertController = try await dismissAlert(of: viewController)
		XCTAssertEqual(LocalizedString.getValue("common.alert.error.title"), alertController.title)
		XCTAssertEqual(LocalizedString.getValue("cacheController.error.clearingFailed"), alertController.message)
	}

	func testCacheSizeStaysVisibleWhenItArrivesAsLoadingStarts() async {
		let cellViewModel = LoadingWithLabelCellViewModel(title: "Cache Size")
		let cell = LoadingWithLabelCell(style: .value1, reuseIdentifier: nil)
		cell.configure(with: cellViewModel)

		cellViewModel.isLoading.value = true
		cellViewModel.isLoading.value = false
		cellViewModel.detailTitle.value = "1 KB"

		let mainQueueDrained = expectation(description: "Main queue drained")
		DispatchQueue.main.async { mainQueueDrained.fulfill() }
		await fulfillment(of: [mainQueueDrained], timeout: 120)
		XCTAssertEqual("1 KB", cell.detailTextLabel?.text)
	}

	private func assertRefreshesTheCacheSize(after change: () -> Void) async throws {
		let firstRequest = OneShotSignal<Void>()
		cacheControllerMock.getLocalCacheSizeInBytesClosure = {
			firstRequest.fulfill(())
			return 0
		}
		let viewController = createSettingsViewController()
		viewController.loadViewIfNeeded()
		try await firstRequest.value

		let requestAfterChange = expectation(description: "Cache size requested again")
		requestAfterChange.assertForOverFulfill = false
		cacheControllerMock.getLocalCacheSizeInBytesClosure = {
			requestAfterChange.fulfill()
			return 1024
		}
		change()
		await fulfillment(of: [requestAfterChange], timeout: 120)
	}

	private func createSettingsViewController() -> SettingsViewController {
		withDependencies {
			$0.cacheController = cacheControllerMock
		} operation: {
			SettingsViewController(viewModel: SettingsViewModel(cryptomatorSettings: CryptomatorSettingsMock(), iapManager: IAPManagerMock()))
		}
	}
}
