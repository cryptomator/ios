//
//  S3AuthenticationViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class S3AuthenticationViewControllerTests: XCTestCase {
	func testSecretKeyIsRemovedWhileFormIsHidden() {
		let viewModel = S3AuthenticationViewModel()
		viewModel.secretKey = "secret"
		let viewController = S3AuthenticationViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()

		viewController.beginAppearanceTransition(true, animated: false)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.secretKey)

		viewController.beginAppearanceTransition(false, animated: true)
		XCTAssert(viewModel.secretKey.isEmpty)

		// A cancelled swipe brings the form back.
		viewController.beginAppearanceTransition(true, animated: true)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.secretKey)
	}
}
