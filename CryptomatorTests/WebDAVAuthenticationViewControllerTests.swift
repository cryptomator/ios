//
//  WebDAVAuthenticationViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit
import XCTest
@testable import Cryptomator

@MainActor
class WebDAVAuthenticationViewControllerTests: XCTestCase {
	func testPasswordIsRemovedWhileFormIsHidden() {
		let viewModel = WebDAVAuthenticationViewModel()
		viewModel.password = "secret"
		let viewController = WebDAVAuthenticationViewController(viewModel: viewModel)
		viewController.loadViewIfNeeded()

		viewController.beginAppearanceTransition(true, animated: false)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.password)

		viewController.beginAppearanceTransition(false, animated: true)
		XCTAssert(viewModel.password.isEmpty)

		// A cancelled swipe brings the form back.
		viewController.beginAppearanceTransition(true, animated: true)
		viewController.endAppearanceTransition()
		XCTAssertEqual("secret", viewModel.password)
	}
}
