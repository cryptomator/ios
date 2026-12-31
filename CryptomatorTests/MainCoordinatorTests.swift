//
//  MainCoordinatorTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Dependencies
import GRDB
import UIKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class MainCoordinatorTests: XCTestCase {
	private var window: UIWindow!
	private var vault: VaultInfo!
	private var otherVault: VaultInfo!
	private var coordinator: MainCoordinator!
	private var showOnboardingAtStartup: Bool!

	override func setUp() async throws {
		try await super.setUp()
		// The vault list would show the onboarding by itself, and UIKit refuses a second sheet.
		showOnboardingAtStartup = CryptomatorUserDefaults.shared.showOnboardingAtStartup
		CryptomatorUserDefaults.shared.showOnboardingAtStartup = false
		vault = createDropboxVault()
		otherVault = createDropboxVault(vaultUID: "Vault2")
		coordinator = MainCoordinator()
		coordinator.start()
		coordinator.rootViewController.traitOverrides.horizontalSizeClass = .regular
		window = try showInWindow(coordinator.rootViewController)
	}

	override func tearDown() async throws {
		CryptomatorUserDefaults.shared.showOnboardingAtStartup = showOnboardingAtStartup
		window.isHidden = true
		window = nil
		vault = nil
		otherVault = nil
		coordinator = nil
		try await super.tearDown()
	}

	func testShowingOtherVaultClosesScreensOfPreviousVault() async throws {
		let details = try await showDetails(of: vault)
		details.resetPassword()
		try await waitForTransition(of: details.navigationController)
		try details.verifiedRecoveryKey(Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64)))
		try await waitForTransition(of: details.navigationController)
		weak let recoveryKeyEntry = details.navigationController.viewControllers.dropFirst().first as? RecoveryKeyEntryViewController
		weak let newPassword = details.navigationController.viewControllers.last as? ChangePasswordViewController
		XCTAssertNotNil(recoveryKeyEntry)
		XCTAssertNotNil(newPassword)

		_ = try await showDetails(of: otherVault)

		try await waitUntil { recoveryKeyEntry == nil && newPassword == nil }
	}

	func testShowingOtherVaultReleasesPreviousDetails() async throws {
		weak let details = try await showDetails(of: vault)
		weak let detailsScreen = details?.navigationController

		_ = try await showDetails(of: otherVault)

		try await waitUntil { details == nil && detailsScreen == nil }
	}

	func testRemovingVaultReleasesItsDetails() async throws {
		for collapseIfNeeded in [{}, { self.collapse() }] {
			weak let details = try await showDetails(of: vault)
			weak let detailsScreen = details?.navigationController
			collapseIfNeeded()

			coordinator.removedVault(vault)
			expand()

			try await waitUntil { details == nil && detailsScreen == nil }
		}
	}

	func testDeletedVaultClosesItsDetails() async throws {
		let database = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(database)
		for collapseIfNeeded in [{}, { self.collapse() }] {
			try withDependencies {
				$0.database = database
			} operation: {
				try CloudProviderAccountDBManager().saveNewAccount(vault.cloudProviderAccount)
				try VaultAccountDBManager().saveNewAccount(vault.vaultAccount)
			}
			collapseIfNeeded()
			weak let details = try await showDetails(of: vault, database: database)

			try withDependencies {
				$0.database = database
			} operation: {
				try VaultAccountDBManager().removeAccounts(with: [vault.vaultUID])
			}

			try await waitUntil { details == nil }
			XCTAssertEqual(1, coordinator.navigationController.viewControllers.count)
			try await waitForTransition(of: coordinator.navigationController)
			expand()
		}
	}

	func testRemovingVaultClosesSheetsOfItsDetails() async throws {
		let showSheets: [(VaultDetailCoordinator) -> Void] = [
			{ $0.showRecoveryKey() },
			{ details in
				let moveVault = MoveVaultCoordinator(vaultInfo: self.vault, provider: self.createProvider(), navigationController: details.navigationController)
				details.childCoordinators.append(moveVault)
				moveVault.showCreateNewFolder(parentPath: CloudPath("/"), delegate: nil)
			}
		]
		for showSheet in showSheets {
			for collapseIfNeeded in [{}, { self.collapse() }] {
				collapseIfNeeded()
				let details = try await showDetails(of: vault)
				showSheet(details)
				try await waitForPresentedViewController(of: coordinator.rootViewController)

				coordinator.removedVault(vault)

				try await waitUntil { coordinator.rootViewController.presentedViewController == nil }
				try await waitForTransition(of: coordinator.navigationController)
				expand()
			}
		}
	}

	func testRemovingVaultEndsItsUnlock() async throws {
		let details = try await showDetails(of: vault)
		var unlockError: Error?
		Task {
			do {
				try await details.unlockVault(vault, biometryTypeName: "Face ID")
			} catch {
				unlockError = error
			}
		}
		try await waitForPresentedViewController(of: coordinator.rootViewController)

		coordinator.removedVault(vault)

		try await waitUntil { (unlockError as? CocoaError)?.code == .userCancelled && coordinator.rootViewController.presentedViewController == nil }
	}

	func testLateRemovalOfPreviousVaultKeepsShownDetails() async throws {
		collapse()
		let previousDetails = try await showDetails(of: vault)
		coordinator.navigationController.popToRootViewController(animated: true)
		try await waitForTransition(of: coordinator.navigationController)
		let details = try await showDetails(of: otherVault)

		previousDetails.removedVault()

		XCTAssertEqual(2, coordinator.navigationController.viewControllers.count)
		expand()
		XCTAssertIdentical(details.navigationController, coordinator.rootViewController.viewControllers.last)
	}

	func testExpandingShowsVaultThatWasOpenedLast() async throws {
		_ = try await showDetails(of: vault)
		collapse()
		let otherDetails = try await showDetails(of: otherVault)
		coordinator.navigationController.popToRootViewController(animated: true)
		try await waitForTransition(of: coordinator.navigationController)

		expand()

		XCTAssertIdentical(otherDetails.navigationController, coordinator.rootViewController.viewControllers.last)
	}

	func testExpandingSelectsShownVaultInList() async throws {
		let vaultList = VaultListViewController(with: VaultListViewModelStub(vaults: [otherVault, vault]))
		coordinator.navigationController.viewControllers = [vaultList]
		collapse()
		let indexPath = IndexPath(row: 1, section: 0)
		vaultList.tableView(vaultList.tableView, didSelectRowAt: indexPath)
		_ = try await showDetails(of: vault)
		XCTAssertNil(vaultList.tableView.indexPathForSelectedRow)

		expand()

		try await waitUntil { vaultList.tableView.indexPathForSelectedRow == indexPath }
	}

	func testExpandingMovesShownDetailsOutOfVaultList() async throws {
		collapse()
		let details = try await showDetails(of: vault)

		expand()

		XCTAssertIdentical(details.navigationController, coordinator.rootViewController.viewControllers.last)
		XCTAssertEqual(1, coordinator.navigationController.viewControllers.count)
	}

	func testExpandingDoesNotShowRemovedVault() async throws {
		let details = try await showDetails(of: vault)
		collapse()
		coordinator.removedVault(vault)

		expand()

		XCTAssertEqual(2, coordinator.rootViewController.viewControllers.count)
		XCTAssertNotIdentical(details.navigationController, coordinator.rootViewController.viewControllers.last)
	}

	func testShowingOtherVaultEmptiesNewPassword() async throws {
		let textField = try await typeNewPassword()

		_ = try await showDetails(of: otherVault)

		XCTAssertEqual("", textField.text)
	}

	func testRemovingVaultEmptiesNewPassword() async throws {
		let textField = try await typeNewPassword()

		coordinator.removedVault(vault)

		XCTAssertEqual("", textField.text)
	}

	func testRemovingVaultClosesItsScreens() async throws {
		for prepareRemoval in [{}, { self.coordinator.removedVault(self.otherVault) }, { self.collapse() }, moveVaultInList] {
			let details = try await showDetails(of: vault)
			details.resetPassword()
			try await waitForTransition(of: details.navigationController)
			prepareRemoval()

			coordinator.removedVault(vault)

			XCTAssertEqual(1, details.navigationController.viewControllers.count)
			expand()
		}
	}

	func testRemovingShownVaultHidesItsDetails() async throws {
		for prepareRemoval in [{}, { self.coordinator.removedVault(self.otherVault) }, moveVaultInList] {
			let details = try await showDetails(of: vault)
			prepareRemoval()

			coordinator.removedVault(vault)

			XCTAssertNotIdentical(details.navigationController, coordinator.rootViewController.viewControllers.last)
		}
	}

	func testRemovingOtherVaultKeepsShownScreen() async throws {
		let details = try await showDetails(of: vault)
		details.resetPassword()
		try await waitForTransition(of: details.navigationController)

		coordinator.removedVault(otherVault)

		XCTAssertIdentical(details.navigationController, coordinator.rootViewController.viewControllers.last)
		XCTAssert(details.navigationController.topViewController is RecoveryKeyEntryViewController)
	}

	func testSwipingAwaySheetReleasesIt() async throws {
		for showSheet in [coordinator.addVault, coordinator.showSettings, coordinator.showPurchase, coordinator.showTrialExpired] {
			try await assertSheetIsReleased(showSheet: {
				withDependencies {
					$0.cacheController = CacheControllerMock()
				} operation: {
					showSheet()
				}
			}, close: { sheetCoordinator in
				try swipeAway(sheetCoordinator.navigationController)
			})
		}
	}

	func testClosingPurchaseSheetReleasesIt() async throws {
		for showSheet in [coordinator.showPurchase, coordinator.showTrialExpired] {
			try await assertSheetIsReleased(showSheet: showSheet) { sheetCoordinator in
				try XCTUnwrap(sheetCoordinator as? PurchaseCoordinator).close()
			}
		}
	}

	func testFinishingOnboardingReleasesIt() async throws {
		for isFullVersion in [false, true] {
			let fullVersionCheckerMock = FullVersionCheckerMock()
			fullVersionCheckerMock.isFullVersion = isFullVersion
			try await assertSheetIsReleased(showSheet: {
				withDependencies {
					$0.fullVersionChecker = fullVersionCheckerMock
				} operation: {
					coordinator.showOnboarding()
				}
			}, close: { sheetCoordinator in
				try XCTUnwrap(sheetCoordinator as? OnboardingCoordinator).showIAP()
				if !isFullVersion {
					try XCTUnwrap(sheetCoordinator.childCoordinators.last as? PurchaseCoordinator).close()
				}
			})
		}
	}

	func testClosingFullVersionScreenReleasesSettings() async throws {
		try await assertSheetIsReleased(showSheet: {
			withDependencies {
				$0.cacheController = CacheControllerMock()
			} operation: {
				coordinator.showSettings()
			}
		}, close: { sheetCoordinator in
			try XCTUnwrap(sheetCoordinator as? SettingsCoordinator).showUnlockFullVersion()
			try XCTUnwrap(sheetCoordinator.childCoordinators.last as? PurchaseCoordinator).doneButtonTapped()
		})
	}

	func testCancelingFolderChooserReleasesAddVault() async throws {
		try await assertSheetIsReleased(showSheet: coordinator.addVault) { sheetCoordinator in
			try XCTUnwrap(sheetCoordinator as? AddVaultCoordinator).setVaultName("Vault")
			let createNewVault = try XCTUnwrap(sheetCoordinator.childCoordinators.last as? CreateNewVaultCoordinator)
			createNewVault.proceedWithValidatedAccount(provider: createProvider(), account: vault.cloudProviderAccount)
			try XCTUnwrap(createNewVault.childCoordinators.last as? FolderChoosing).close()
		}
	}

	func testClosingSuccessScreenReleasesAddVault() async throws {
		try await assertSheetIsReleased(showSheet: coordinator.addVault) { sheetCoordinator in
			try XCTUnwrap(sheetCoordinator as? AddVaultCoordinator).openExistingVault()
			let openExistingVault = try XCTUnwrap(sheetCoordinator.childCoordinators.last as? OpenExistingVaultCoordinator)
			openExistingVault.proceedWithValidatedAccount(provider: createProvider(), account: vault.cloudProviderAccount)
			let vaultInstalling = try XCTUnwrap(openExistingVault.childCoordinators.last as? VaultInstalling & Coordinator)
			vaultInstalling.showSuccessfullyAddedVault(withName: "Vault", vaultUID: vault.vaultUID)
			try XCTUnwrap(vaultInstalling.childCoordinators.last as? AddVaultSuccessCoordinator).done()
		}
	}

	private func assertSheetIsReleased(showSheet: () -> Void, close: (Coordinator) throws -> Void, file: StaticString = #filePath, line: UInt = #line) async throws {
		showSheet()
		weak let sheetCoordinator = coordinator.childCoordinators.last
		weak let sheet = sheetCoordinator?.navigationController
		try await waitForTransition(of: XCTUnwrap(sheet, file: file, line: line))

		try close(XCTUnwrap(sheetCoordinator, file: file, line: line))

		XCTAssertFalse(coordinator.childCoordinators.contains { $0 === sheetCoordinator }, file: file, line: line)
		try await waitUntil({ sheetCoordinator == nil && sheet == nil }, file: file, line: line)
	}

	private func createProvider() -> CloudProvider {
		let provider = CryptomatorCommonCore.CloudProviderMock()
		provider.fetchItemListForFolderAtWithPageTokenReturnValue = CloudItemList(items: [], nextPageToken: nil)
		return provider
	}

	private func moveVaultInList() {
		vault = createDropboxVault()
		vault.listPosition = 2
	}

	private func collapse() {
		coordinator.rootViewController.traitOverrides.horizontalSizeClass = .compact
		window.layoutIfNeeded()
		XCTAssert(coordinator.rootViewController.isCollapsed)
	}

	private func expand() {
		coordinator.rootViewController.traitOverrides.horizontalSizeClass = .regular
		window.layoutIfNeeded()
		XCTAssertFalse(coordinator.rootViewController.isCollapsed)
	}

	private func showDetails(of vault: VaultInfo, database: DatabaseWriter? = nil) async throws -> VaultDetailCoordinator {
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = VaultLockingMock()
		withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
			if let database = database {
				$0.database = database
			}
		} operation: {
			coordinator.showVaultDetail(for: vault)
		}
		let details = try XCTUnwrap(coordinator.childCoordinators.last as? VaultDetailCoordinator)
		try await waitForTransition(of: details.navigationController)
		return details
	}

	private func typeNewPassword() async throws -> UITextField {
		let details = try await showDetails(of: vault)
		details.changeVaultPassword()
		try await waitForTransition(of: details.navigationController)
		details.verifiedCurrentPassword("PW")
		try await waitForTransition(of: details.navigationController)
		let newPassword = try XCTUnwrap(details.navigationController.topViewController as? ChangePasswordViewController)
		let textField = try XCTUnwrap(newPassword.tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? TextFieldCell).textField
		textField.insertText("NewPassword")
		// The form takes over the text in the next turn of the run loop.
		await withCheckedContinuation { continuation in
			RunLoop.main.perform { continuation.resume() }
		}
		return textField
	}

	private func waitForTransition(of navigationController: UINavigationController) async throws {
		try await waitUntil { navigationController.topViewController?.viewIfLoaded?.window != nil && navigationController.transitionCoordinator == nil }
	}
}
