//
//  HubAuthenticationCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import AppAuthCore
import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Dependencies
import JOSESwift
import UIKit
import XCTest
@testable import CryptomatorCommonCore

/// Hosted by the app, because UIKit only presents alerts in a window.
@MainActor
class HubAuthenticationCoordinatorTests: XCTestCase {
	private let hubAuthority = "https://hub.example.com"
	private let unusableKeyId = "hub+"
	private var trustedHubAuthorities: Set<String>!
	private var window: UIWindow!
	private var navigationController: UINavigationController!
	private var parentCoordinator: ParentCoordinatorStub!
	private var hubAuthenticatorStub: HubAuthenticatorStub!

	private var keyId: String {
		return "hub+\(hubAuthority)/api/vaults/1"
	}

	override func setUp() async throws {
		try await super.setUp()
		trustedHubAuthorities = CryptomatorUserDefaults.shared.trustedHubAuthorities
		CryptomatorUserDefaults.shared.trustedHubAuthorities = []
		navigationController = UINavigationController(rootViewController: UIViewController())
		window = try showInWindow(navigationController)
		parentCoordinator = ParentCoordinatorStub(navigationController: navigationController)
		hubAuthenticatorStub = HubAuthenticatorStub()
	}

	override func tearDown() async throws {
		CryptomatorUserDefaults.shared.trustedHubAuthorities = trustedHubAuthorities
		window.isHidden = true
		window = nil
		navigationController = nil
		parentCoordinator = nil
		hubAuthenticatorStub = nil
		try await super.tearDown()
	}

	func testUnusableHubAddressIsShown() async throws {
		try startLogin(keyId: unusableKeyId)

		let alertController = try await dismissAlert(of: navigationController)
		XCTAssertEqual(LocalizedString.getValue("hubAuthentication.error.incompleteHubConfig"), alertController.message)
		XCTAssertEqual(0, parentCoordinator.dismissedErrorMessageCallsCount)

		try XCTUnwrap(alertController.actions.first).trigger()

		try await waitUntil { parentCoordinator.childCoordinators.isEmpty }
		XCTAssertEqual(1, parentCoordinator.dismissedErrorMessageCallsCount)
		XCTAssertEqual(0, hubAuthenticatorStub.authenticateCallsCount)
	}

	func testCancelDoesNotTrustHost() async throws {
		try startLogin(keyId: keyId)

		try await tapButton(LocalizedString.getValue("common.button.cancel"))

		try await waitUntil { parentCoordinator.childCoordinators.isEmpty }
		XCTAssertEqual(1, parentCoordinator.cancelCallsCount)
		XCTAssertEqual(0, hubAuthenticatorStub.authenticateCallsCount)
		XCTAssertEqual([], CryptomatorUserDefaults.shared.trustedHubAuthorities)
	}

	func testTrustedHostLeadsToLoginWithoutItsAddressInTheLog() async throws {
		let logger = CapturingLogger()
		DDLog.add(logger)
		defer { DDLog.remove(logger) }
		try startLogin(keyId: keyId)

		try await tapButton(LocalizedString.getValue("hubAuthentication.trustHost.alert.trustButton"))

		try await waitUntil { hubAuthenticatorStub.authenticateCallsCount == 1 }
		XCTAssertEqual([hubAuthority], CryptomatorUserDefaults.shared.trustedHubAuthorities)
		DDLog.flushLog()
		XCTAssertEqual(1, logger.messages.filter { $0.contains("trustedHubAuthorities") }.count)
		XCTAssertEqual([], logger.messages.filter { $0.contains("hub.example.com") })
	}

	func testRefusedAlertEndsLogin() async throws {
		let otherAlert = UIAlertController(title: "Thank You", message: nil, preferredStyle: .alert)
		navigationController.present(otherAlert, animated: false)
		try await waitForPresentedViewController(of: navigationController)

		for keyId in [unusableKeyId, keyId] {
			try startLogin(keyId: keyId)
			try await waitUntil { parentCoordinator.childCoordinators.isEmpty }
		}

		XCTAssertEqual(1, parentCoordinator.dismissedErrorMessageCallsCount)
		XCTAssertEqual(1, parentCoordinator.cancelCallsCount)
		XCTAssertEqual(0, hubAuthenticatorStub.authenticateCallsCount)
		XCTAssertEqual([], CryptomatorUserDefaults.shared.trustedHubAuthorities)
		XCTAssertIdentical(otherAlert, navigationController.presentedViewController)
	}

	private func startLogin(keyId: String) throws {
		let vaultConfig = try createVaultConfig(keyId: keyId)
		let coordinator = withDependencies {
			$0.hubAuthenticationService = hubAuthenticatorStub
		} operation: {
			HubAuthenticationCoordinator(navigationController: navigationController, vaultConfig: vaultConfig, unlockHandler: HubVaultUnlockHandlerMock(), parent: parentCoordinator, delegate: parentCoordinator)
		}
		parentCoordinator.childCoordinators.append(coordinator)
		coordinator.start()
	}

	private func tapButton(_ title: String) async throws {
		let alertController = try await dismissAlert(of: navigationController)
		XCTAssertEqual(LocalizedString.getValue("hubAuthentication.trustHost.alert.title"), alertController.title)
		try XCTUnwrap(alertController.actions.first { $0.title == title }).trigger()
	}

	private func createVaultConfig(keyId: String) throws -> UnverifiedVaultConfig {
		let hubConfig = HubConfig(clientId: "cryptomator", authEndpoint: "\(hubAuthority)/auth", tokenEndpoint: "\(hubAuthority)/token", authSuccessUrl: "\(hubAuthority)/success", authErrorUrl: "\(hubAuthority)/error", apiBaseUrl: "\(hubAuthority)/api/", devicesResourceUrl: nil)
		let header = try JSONSerialization.data(withJSONObject: ["alg": "HS256", "kid": keyId, "hub": JSONSerialization.jsonObject(with: JSONEncoder().encode(hubConfig))])
		let payload = try JSONSerialization.data(withJSONObject: ["jti": "1", "format": 8, "cipherCombo": "SIV_GCM", "shorteningThreshold": 220])
		let token = [header, payload, Data("signature".utf8)].map { $0.base64URLEncodedString() }.joined(separator: ".")
		return try UnverifiedVaultConfig(token: Data(token.utf8))
	}
}

@MainActor
private class ParentCoordinatorStub: Coordinator, HubAuthenticationCoordinatorDelegate {
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController
	private(set) var cancelCallsCount = 0
	private(set) var dismissedErrorMessageCallsCount = 0

	init(navigationController: UINavigationController) {
		self.navigationController = navigationController
	}

	func start() {}

	func userDidCancelHubAuthentication() {
		cancelCallsCount += 1
	}

	func userDismissedHubAuthenticationErrorMessage() {
		dismissedErrorMessageCallsCount += 1
	}
}

@MainActor
private class HubAuthenticatorStub: HubAuthenticating {
	private(set) var authenticateCallsCount = 0

	func authenticate(with hubConfig: HubConfig, from viewController: UIViewController) async throws -> OIDAuthState {
		authenticateCallsCount += 1
		throw CancellationError()
	}
}
