//
//  RecoveryKeyEntryViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class RecoveryKeyEntryViewControllerTests: XCTestCase {
	private let zeroKeyWords = Array(repeating: "ad", count: 42) + ["at", "assume"]
	private var window: UIWindow!
	private var vault: VaultInfo!
	private var vaultManagerMock: VaultManagerMock!
	private var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!
	private var viewController: RecoveryKeyEntryViewController!
	private var coordinator: VaultPasswordChangingCoordinatorStub!

	override func setUp() async throws {
		try await super.setUp()
		vault = createDropboxVault()
		vaultManagerMock = VaultManagerMock()
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		viewController = RecoveryKeyEntryViewController(viewModel: RecoveryKeyEntryViewModel(vault: vault, vaultManager: vaultManagerMock, signInStatusManager: signInStatusManagerMock))
		coordinator = VaultPasswordChangingCoordinatorStub()
		viewController.coordinator = coordinator
		window = try showInWindow(UINavigationController(rootViewController: viewController))
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		vault = nil
		vaultManagerMock = nil
		signInStatusManagerMock = nil
		viewController = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testVerifiedKeyContinues() async throws {
		try enter(zeroKeyWords.joined(separator: " "))
		viewController.confirm()
		try await waitUntil { !coordinator.verifiedMasterkeys.isEmpty }
		XCTAssertEqual([[UInt8](repeating: 0x00, count: 64)], coordinator.verifiedMasterkeys.map(\.rawKey))
		XCTAssertEqual("Vault1", vaultManagerMock.verifyRecoveryKeyForVaultUIDReceivedArguments?.vaultUID)
	}

	func testCompletedUnknownWordIsNamedUntilCorrected() throws {
		XCTAssertEqual(false, nextButton?.isEnabled)
		try enter("ad zzz")
		XCTAssertEqual("", footerText)
		XCTAssertEqual(true, nextButton?.isEnabled)

		try enter("ad zzz ")
		XCTAssertEqual(RecoveryKeyError.unknownWord("zzz").errorDescription, footerText)

		try enter("ad at ")
		XCTAssertEqual("", footerText)
	}

	func testKeyThatCannotBeDecodedIsNotChecked() throws {
		for (recoveryKey, error) in [("ad zzz", RecoveryKeyError.unknownWord("zzz")), ("ad at", .invalid)] {
			try enter(recoveryKey)
			viewController.confirm()
			XCTAssertEqual(error.errorDescription, footerText)
		}
		XCTAssertNil(viewController.presentedViewController)
		XCTAssertFalse(vaultManagerMock.verifyRecoveryKeyForVaultUIDCalled)
	}

	func testKeyOfOtherVaultShowsFooterWithoutAlert() async throws {
		vaultManagerMock.verifyRecoveryKeyForVaultUIDThrowableError = RecoveryKeyError.wrongVault
		try enter(zeroKeyWords.joined(separator: " "))
		viewController.confirm()
		try await waitUntil { footerText == RecoveryKeyError.wrongVault.errorDescription }
		XCTAssertNil(viewController.presentedViewController)
		XCTAssert(coordinator.verifiedMasterkeys.isEmpty)
	}

	func testUnsupportedVaultShowsAlert() async throws {
		vaultManagerMock.verifyRecoveryKeyForVaultUIDThrowableError = VaultProviderFactoryError.unsupportedVaultConfig
		try enter(zeroKeyWords.joined(separator: " "))
		viewController.confirm()
		try await waitUntil { (viewController.presentedViewController as? UIAlertController)?.message == LocalizedString.getValue("vaultProviderFactory.error.unsupportedVaultConfig") }
		XCTAssertEqual("", footerText)
		XCTAssert(coordinator.verifiedMasterkeys.isEmpty)
	}

	func testRefusedLoginAsksToSignInAgain() async throws {
		vaultManagerMock.verifyRecoveryKeyForVaultUIDThrowableError = CloudProviderError.unauthorized
		try enter(zeroKeyWords.joined(separator: " "))
		try await assertSignInIsRequested(for: vault, by: viewController, signInStatusManagerMock: signInStatusManagerMock) {
			viewController.confirm()
		}
		XCTAssert(coordinator.verifiedMasterkeys.isEmpty)
	}

	func testTappedSuggestionReplacesWordAroundCursor() throws {
		let cell = try fieldCell()
		try enter("lift abanbon at", cursor: 9)
		XCTAssertEqual(["abandon"], cell.wordBar.words)

		try XCTUnwrap(wordBarButtons.first { $0.currentTitle == "abandon" }).sendActions(for: .primaryActionTriggered)

		XCTAssertEqual("lift abandon at", cell.textView.text)
		XCTAssertEqual(NSRange(location: 13, length: 0), cell.textView.selectedRange)
		XCTAssertEqual([], cell.wordBar.words)

		viewController.confirm()
		XCTAssertEqual(RecoveryKeyError.invalid.errorDescription, footerText)
	}

	func testSuggestionsFollowCursor() throws {
		let cell = try fieldCell()
		XCTAssertIdentical(cell.wordBar, cell.textView.inputAccessoryView)
		try enter("ad lift")
		XCTAssertEqual(["lift"], cell.wordBar.words)
		cell.textView.selectedRange = NSRange(location: 2, length: 0)
		XCTAssertEqual(["ad", "adapt", "add"], cell.wordBar.words)
	}

	func testFieldIsReleasedWithScreen() async throws {
		try enter("ad")
		weak let cell = try fieldCell()
		window.rootViewController = UIViewController()
		viewController = nil
		try await waitUntil { cell == nil }
	}

	func testWindowIsCoveredAndWordBarIsEmptyWhileSceneIsInactive() throws {
		let cell = try fieldCell()
		try enter("ad")
		XCTAssertEqual(["ad", "adapt", "add"], wordBarButtons.compactMap(\.currentTitle))
		let uncoveredSubviews = window.subviews

		NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: window.windowScene)
		XCTAssertEqual(uncoveredSubviews.count + 1, window.subviews.count)
		XCTAssertEqual([], wordBarButtons.compactMap(\.currentTitle))

		// The password list of iOS deactivates the scene and then inserts its text.
		try enter("ada")
		XCTAssertEqual([], cell.wordBar.words)

		NotificationCenter.default.post(name: UIScene.didActivateNotification, object: window.windowScene)
		XCTAssertEqual(uncoveredSubviews, window.subviews)
		XCTAssertEqual(["adapt"], wordBarButtons.compactMap(\.currentTitle).prefix(1))
	}

	private var nextButton: UIBarButtonItem? {
		return viewController.navigationItem.rightBarButtonItem
	}

	private var footerText: String? {
		return viewController.tableView.footerView(forSection: 0)?.accessibilityLabel
	}

	private var wordBarButtons: [UIButton] {
		return (try? fieldCell()).map { buttons(in: $0.wordBar) } ?? []
	}

	private func buttons(in view: UIView) -> [UIButton] {
		return view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
	}

	private func fieldCell() throws -> RecoveryKeyFieldCell {
		return try XCTUnwrap(viewController.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? RecoveryKeyFieldCell)
	}

	private func enter(_ text: String, cursor: Int? = nil) throws {
		let textView = try fieldCell().textView
		textView.text = ""
		textView.insertText(text)
		if let cursor {
			textView.selectedRange = NSRange(location: cursor, length: 0)
		}
	}
}
