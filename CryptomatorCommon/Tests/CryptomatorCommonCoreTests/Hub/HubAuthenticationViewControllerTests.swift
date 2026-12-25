//
//  HubAuthenticationViewControllerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import CryptomatorCommonCore

@MainActor
final class HubAuthenticationViewControllerTests: XCTestCase {
	private let viewModelDelegate = HubAuthenticationViewModelDelegateMock()

	func testCancelButtonWithoutBackButton() throws {
		var cancelCount = 0
		let viewController = try createViewController(onCancel: { cancelCount += 1 })
		let navigationController = UINavigationController(rootViewController: viewController)

		viewController.loadViewIfNeeded()

		XCTAssertIdentical(navigationController, viewController.navigationController)
		let cancelButton = try XCTUnwrap(viewController.navigationItem.leftBarButtonItem)
		cancelButton.primaryAction?.performWithSender(nil, target: nil)
		XCTAssertEqual(1, cancelCount)
	}

	func testNoCancelButtonNextToBackButton() throws {
		let viewController = try createViewController(onCancel: { XCTFail("Canceled unexpectedly") })
		let navigationController = UINavigationController(rootViewController: UIViewController())
		navigationController.pushViewController(viewController, animated: false)

		viewController.loadViewIfNeeded()

		XCTAssertIdentical(navigationController, viewController.navigationController)
		XCTAssertNil(viewController.navigationItem.leftBarButtonItem)
	}

	private func createViewController(onCancel: @escaping () -> Void) throws -> HubAuthenticationViewController {
		let viewModel = try HubAuthenticationViewModel(authState: .stub,
		                                               vaultConfig: UnverifiedVaultConfig(token: Data(HubTestFixtures.vaultConfigToken.utf8)),
		                                               unlockHandler: HubVaultUnlockHandlerMock(),
		                                               delegate: viewModelDelegate)
		return HubAuthenticationViewController(viewModel: viewModel, onCancel: onCancel)
	}
}
