//
//  ChangePasswordViewControllerTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import CryptomatorFileProvider
import Dependencies
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class ChangePasswordViewControllerTests: XCTestCase {
	private let entry = PasswordManagerEntry.password(vaultName: "Vault", vaultID: "3F2A")
	private var window: UIWindow!
	private var viewModel: ChangePasswordViewModelStub!
	private var viewController: ChangePasswordViewController!
	private var coordinator: VaultPasswordChangingCoordinatorStub!
	private var passwordSaverMock: PasswordSaverMock!

	override func setUp() async throws {
		try await super.setUp()
		viewModel = ChangePasswordViewModelStub(vault: createDropboxVault(), passwordManagerEntry: entry)
		enterNewPassword()
		coordinator = VaultPasswordChangingCoordinatorStub()
		passwordSaverMock = PasswordSaverMock()
		viewController = withDependencies {
			$0.passwordSaver = passwordSaverMock
		} operation: {
			ChangePasswordViewController(viewModel: viewModel)
		}
		viewController.coordinator = coordinator
		window = try showInWindow(UINavigationController(rootViewController: viewController))
	}

	override func tearDown() async throws {
		window.isHidden = true
		window = nil
		viewModel = nil
		viewController = nil
		coordinator = nil
		passwordSaverMock = nil
		try await super.tearDown()
	}

	func testChangedPasswordIsSavedBeforeLeavingScreen() async throws {
		passwordSaverMock.saveClosure = { [unowned self] in
			XCTAssertEqual(0, coordinator.changedPasswordCallsCount)
		}

		try await changePassword()

		try await waitUntil { coordinator.changedPasswordCallsCount == 1 }
		XCTAssertEqual(["NewPassword"], passwordSaverMock.saveReceivedInvocations.map(\.password))
		XCTAssertEqual([entry], passwordSaverMock.saveReceivedInvocations.map(\.entry))
		XCTAssert(viewModel.newPasswordForm.password.isEmpty)
	}

	func testFailedSaveStillLeavesScreen() async throws {
		passwordSaverMock.saveThrowableError = CocoaError(.featureUnsupported)

		try await changePassword()

		try await waitUntil { coordinator.changedPasswordCallsCount == 1 }
		XCTAssertEqual(true, viewController.navigationController?.view.isUserInteractionEnabled)
	}

	func testScreenTakesNoInputUntilSaveReturns() async throws {
		let pendingSave = OneShotSignal<Void>()
		passwordSaverMock.saveClosure = { try await pendingSave.value }

		try await changePassword()

		try await waitUntil { !passwordSaverMock.saveReceivedInvocations.isEmpty }
		let navigationController = try XCTUnwrap(viewController.navigationController)
		XCTAssertFalse(navigationController.view.isUserInteractionEnabled)
		XCTAssertEqual(0, coordinator.changedPasswordCallsCount)

		pendingSave.fulfill(())
		try await waitUntil { coordinator.changedPasswordCallsCount == 1 }
		XCTAssert(navigationController.view.isUserInteractionEnabled)
	}

	func testKeyboardClosesBeforeScreenIsLocked() async throws {
		let navigationController = try XCTUnwrap(viewController.navigationController)
		let textField = UITextField()
		viewController.view.addSubview(textField)
		XCTAssert(textField.becomeFirstResponder())
		var wasLocked: Bool?
		textField.addAction(UIAction { _ in
			wasLocked = !navigationController.view.isUserInteractionEnabled
		}, for: .editingDidEnd)

		await viewController.lockScreen {
			XCTAssertFalse(textField.isFirstResponder)
		}

		XCTAssertEqual(false, wasLocked)
	}

	func testFailedChangeSavesNothing() async throws {
		viewModel.changePasswordClosure = { throw CocoaError(.fileWriteUnknown) }

		try await changePassword()

		try await waitUntil { (viewController.presentedViewController as? UIAlertController)?.title == LocalizedString.getValue("common.alert.error.title") }
		XCTAssert(passwordSaverMock.saveReceivedInvocations.isEmpty)
		XCTAssertEqual(0, coordinator.changedPasswordCallsCount)
	}

	func testCurrentPasswordRejectedDuringChangeReturnsToItsScreen() async throws {
		viewModel.changePasswordClosure = { throw MasterkeyFileError.invalidPassphrase }

		try await changePassword()

		try await waitUntil { coordinator.rejectedCurrentPasswordCallsCount == 1 }
		XCTAssertNil(viewController.presentedViewController)
		XCTAssert(passwordSaverMock.saveReceivedInvocations.isEmpty)
	}

	func testRefusedLoginAsksToSignInAgainAndStaysOnScreen() async throws {
		let vaultManagerMock = VaultManagerMock()
		vaultManagerMock.changePassphraseOldPassphraseNewPassphraseForVaultUIDThrowableError = CloudProviderError.unauthorized
		let signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		replaceScreenWithProductionViewModel(authorization: .currentPassword("PW"), vaultManager: vaultManagerMock, signInStatusManager: signInStatusManagerMock)

		try await assertSignInIsRequested(for: createDropboxVault(), by: viewController, signInStatusManagerMock: signInStatusManagerMock) {
			try await changePassword()
		}

		XCTAssert(passwordSaverMock.saveReceivedInvocations.isEmpty)
		XCTAssertEqual(0, coordinator.changedPasswordCallsCount)
	}

	func testResetPasswordIsOffered() async throws {
		let vaultManagerMock = VaultManagerMock()
		try replaceScreenWithProductionViewModel(authorization: .recoveryKey(Masterkey.createNew()), vaultManager: vaultManagerMock)

		try await changePassword()

		try await waitUntil { coordinator.changedPasswordCallsCount == 1 }
		XCTAssertEqual("NewPassword", vaultManagerMock.resetPassphraseMasterkeyNewPassphraseForVaultUIDReceivedArguments?.newPassphrase)
		XCTAssertEqual(["NewPassword"], passwordSaverMock.saveReceivedInvocations.map(\.password))
	}

	func testFailedResetOffersNothing() async throws {
		let vaultManagerMock = VaultManagerMock()
		vaultManagerMock.resetPassphraseMasterkeyNewPassphraseForVaultUIDThrowableError = RecoveryKeyError.wrongVault
		try replaceScreenWithProductionViewModel(authorization: .recoveryKey(Masterkey.createNew()), vaultManager: vaultManagerMock)

		try await changePassword()

		try await waitUntil { (viewController.presentedViewController as? UIAlertController)?.message == RecoveryKeyError.wrongVault.errorDescription }
		XCTAssert(passwordSaverMock.saveReceivedInvocations.isEmpty)
		XCTAssertEqual(0, coordinator.changedPasswordCallsCount)
	}

	func testGeneratedPasswordStaysInFormAfterChange() async throws {
		viewModel.newPasswordForm.fillWithGeneratedPassword()

		try await changePassword()
		try await waitUntil { coordinator.changedPasswordCallsCount == 1 }
		leaveScreen()

		XCTAssertEqual("generated", viewModel.newPasswordForm.password)
		XCTAssertEqual("generated", viewModel.newPasswordForm.confirmation)
	}

	func testGeneratedPasswordIsClearedAfterFailedChange() async throws {
		viewModel.newPasswordForm.fillWithGeneratedPassword()
		viewModel.changePasswordClosure = { throw CocoaError(.fileWriteUnknown) }

		try await changePassword()
		try await dismissAlert()
		leaveScreen()

		XCTAssert(viewModel.newPasswordForm.password.isEmpty)
	}

	func testCollapsedSplitViewTakesNoInputUntilSaveReturns() async throws {
		let splitViewController = try await showInSplitView(horizontalSizeClass: .compact)
		let pendingSave = OneShotSignal<Void>()
		passwordSaverMock.saveClosure = { try await pendingSave.value }

		try await changePassword()

		try await waitUntil { !passwordSaverMock.saveReceivedInvocations.isEmpty }
		XCTAssertFalse(splitViewController.view.isUserInteractionEnabled)

		pendingSave.fulfill(())
		try await waitUntil { coordinator.changedPasswordCallsCount == 1 }
		XCTAssert(splitViewController.view.isUserInteractionEnabled)
	}

	func testPasswordIsOfferedAfterCollapsingSplitViewRemovedScreen() async throws {
		let splitViewController = try await showInSplitView(horizontalSizeClass: .regular)
		let pendingChange = OneShotSignal<Void>()
		viewModel.changePasswordClosure = { try await pendingChange.value }
		try await changePassword()
		try await waitUntil { viewController.presentedViewController?.view.window != nil && viewController.transitionCoordinator == nil }

		splitViewController.traitOverrides.horizontalSizeClass = .compact
		try await waitUntil { viewController.view.window == nil }
		pendingChange.fulfill(())

		try await waitUntil { coordinator.changedPasswordCallsCount == 1 }
		XCTAssertEqual(["NewPassword"], passwordSaverMock.saveReceivedInvocations.map(\.password))
	}

	func testChangeButtonNeedsBothPasswords() {
		let changeButton = viewController.navigationItem.rightBarButtonItem
		XCTAssertEqual(true, changeButton?.isEnabled)

		viewModel.newPasswordForm.confirmationCellViewModel.input.value = ""
		XCTAssertEqual(false, changeButton?.isEnabled)

		enterNewPassword()
		viewModel.newPasswordForm.passwordCellViewModel.input.value = ""
		XCTAssertEqual(false, changeButton?.isEnabled)
	}

	func testFormHoldsUserNameForGeneratedPassword() {
		window.layoutIfNeeded()
		let userNameField = viewModel.newPasswordForm.userNameField
		XCTAssertIdentical(window, userNameField.window)
		XCTAssertFalse(userNameField.isHidden)
		XCTAssertFalse(userNameField.frame.isEmpty)
	}

	func testLeavingScreenEmptiesPasswords() {
		window.layoutIfNeeded()
		leaveScreen()

		XCTAssert(viewModel.newPasswordForm.password.isEmpty)
		XCTAssert(viewModel.newPasswordForm.confirmation.isEmpty)
	}

	@discardableResult
	private func dismissAlert() async throws -> UIAlertController {
		try await waitUntil { viewController.presentedViewController is UIAlertController && viewController.transitionCoordinator == nil }
		let alertController = try XCTUnwrap(viewController.presentedViewController as? UIAlertController)
		await withCheckedContinuation { continuation in
			viewController.dismiss(animated: false) {
				continuation.resume()
			}
		}
		return alertController
	}

	private func leaveScreen() {
		viewController.navigationController?.setViewControllers([UIViewController()], animated: false)
		window.layoutIfNeeded()
	}

	/// Mirrors the split view of `MainCoordinator`.
	private func showInSplitView(horizontalSizeClass: UIUserInterfaceSizeClass) async throws -> UISplitViewController {
		window.isHidden = true
		window.rootViewController = nil
		let splitViewController = UISplitViewController()
		splitViewController.preferredDisplayMode = .oneBesideSecondary
		splitViewController.delegate = self
		splitViewController.traitOverrides.horizontalSizeClass = horizontalSizeClass
		splitViewController.viewControllers = [UINavigationController(rootViewController: UIViewController()), UINavigationController()]
		window = try showInWindow(splitViewController)
		window.layoutIfNeeded()
		splitViewController.showDetailViewController(UINavigationController(rootViewController: viewController), sender: nil)
		try await waitUntil { viewController.view.window != nil && splitViewController.viewControllers.allSatisfy { $0.transitionCoordinator == nil } }
		XCTAssertEqual(horizontalSizeClass == .compact, splitViewController.isCollapsed)
		// Moving the screen has emptied the form.
		enterNewPassword()
		return splitViewController
	}

	private func enterNewPassword() {
		enterNewPassword(in: viewModel.newPasswordForm)
	}

	private func enterNewPassword(in newPasswordForm: NewPasswordForm) {
		newPasswordForm.passwordCellViewModel.input.value = "NewPassword"
		newPasswordForm.confirmationCellViewModel.input.value = "NewPassword"
	}

	private func replaceScreenWithProductionViewModel(authorization: ChangePasswordAuthorization, vaultManager: VaultManager, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusManagerMock()) {
		let maintenanceHelperMock = MaintenanceModeHelperMock()
		maintenanceHelperMock.enableMaintenanceModeReplyClosure = { $0(nil) }
		maintenanceHelperMock.disableMaintenanceModeReplyClosure = { $0(nil) }
		let vaultLockingMock = VaultLockingMock()
		let fileProviderConnectorMock = CryptomatorCommonCore.FileProviderConnectorMock()
		fileProviderConnectorMock.getXPCServiceNameDomainClosure = { serviceName, _ in
			return serviceName == .maintenanceModeHelper ? maintenanceHelperMock as Any : vaultLockingMock
		}
		let vault = createDropboxVault()
		withDependencies {
			$0.passwordSaver = passwordSaverMock
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			let viewModel = ChangePasswordViewModel(vault: vault, domain: NSFileProviderDomain(vaultUID: vault.vaultUID, displayName: vault.vaultName), authorization: authorization, passwordManagerEntry: entry, vaultManager: vaultManager, signInStatusManager: signInStatusManager)
			viewController = ChangePasswordViewController(viewModel: viewModel)
			viewController.coordinator = coordinator
			window.rootViewController = UINavigationController(rootViewController: viewController)
			window.layoutIfNeeded()
			enterNewPassword(in: viewModel.newPasswordForm)
		}
	}

	private func changePassword() async throws {
		viewController.confirm()
		let alertController = try await dismissAlert()
		let confirmAction = try XCTUnwrap(alertController.actions.first { $0.style == .default })
		// UIKit has no API to tap an alert's button.
		typealias Handler = @convention(block) (UIAlertAction) -> Void
		let handler = unsafeBitCast(confirmAction.value(forKey: "handler") as AnyObject, to: Handler.self)
		handler(confirmAction)
	}
}

extension ChangePasswordViewControllerTests: UISplitViewControllerDelegate {
	func splitViewController(_ splitViewController: UISplitViewController, collapseSecondary secondaryViewController: UIViewController, onto primaryViewController: UIViewController) -> Bool {
		return true
	}
}

extension NewPasswordForm {
	func fillWithGeneratedPassword() {
		for cellViewModel in [passwordCellViewModel, confirmationCellViewModel] {
			cellViewModel.textWillBeInserted("generated")
			cellViewModel.input.value = "generated"
		}
	}
}

private class ChangePasswordViewModelStub: TableViewModel<ChangePasswordSection>, ChangePasswordViewModelProtocol {
	let lastReturnButtonPressed = Empty<Void, Never>().eraseToAnyPublisher()
	let newPasswordForm: NewPasswordForm
	let accountAccess: VaultAccountAccess
	var changePasswordClosure: (() async throws -> Void)?

	init(vault: VaultInfo, passwordManagerEntry: PasswordManagerEntry) {
		self.newPasswordForm = NewPasswordForm(entry: passwordManagerEntry)
		self.accountAccess = VaultAccountAccess(vault: vault, signInStatusManager: CloudAccountSignInStatusManagerMock())
	}

	func changePassword() async throws {
		try await changePasswordClosure?()
	}
}

@MainActor
class VaultPasswordChangingCoordinatorStub: Coordinator, VaultPasswordChanging {
	var navigationController = UINavigationController()
	var childCoordinators = [Coordinator]()
	private(set) var verifiedPasswords = [String]()
	private(set) var rejectedCurrentPasswordCallsCount = 0
	private(set) var verifiedMasterkeys = [Masterkey]()
	private(set) var changedPasswordCallsCount = 0

	func start() {}

	func verifiedCurrentPassword(_ currentPassword: String) {
		verifiedPasswords.append(currentPassword)
	}

	func rejectedCurrentPassword() {
		rejectedCurrentPasswordCallsCount += 1
	}

	func verifiedRecoveryKey(_ masterkey: Masterkey) {
		verifiedMasterkeys.append(masterkey)
	}

	func changedPassword() {
		changedPasswordCallsCount += 1
	}
}
