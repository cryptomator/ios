//
//  Snapshots.swift
//  Snapshots
//
//  Created by Philipp Schmid on 13.12.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import XCTest

@MainActor
class Snapshots: XCTestCase {
	var app: XCUIApplication!
	var filesApp: XCUIApplication!
	private var cryptomatorCell: XCUIElement {
		filesApp.collectionViews["Browse View"].cells["DOC.sidebar.item.Cryptomator"]
	}

	override func setUp() async throws {
		try await super.setUp()
		app = XCUIApplication()
		filesApp = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")

		// In UI tests it is usually best to stop immediately when a failure occurs.
		continueAfterFailure = false

		switch UIDevice.current.userInterfaceIdiom {
		case .pad:
			XCUIDevice.shared.orientation = .landscapeLeft
		default:
			XCUIDevice.shared.orientation = .portrait
		}
	}

	func testSnapshots() {
		enableBiometrics()
		filesAppSnapshots()
		mainAppSnapshots()
	}

	private func mainAppSnapshots() {
		setupSnapshot(app, waitForAnimations: false)
		app.launch()
		switch UIDevice.current.userInterfaceIdiom {
		case .phone:
			iPhoneMainAppSnapshots()
		case .pad:
			iPadMainAppSnapshots()
		default:
			XCTFail("Device \(UIDevice.current.userInterfaceIdiom) not supported")
		}
		app.terminate()
	}

	private func iPhoneMainAppSnapshots() {
		onboardingSnapshot()

		navigateFromOnboardingToVaultList()
		vaultListSnapshot()

		navigateFromVaultListToVaultDetail()
		vaultDetailSnapshot()

		navigateFromVaultDetailToOpenExistingVault()
		cloudServicesSnapshot()
	}

	private func iPadMainAppSnapshots() {
		onboardingSnapshot()

		navigateFromOnboardingToVaultList()
		navigateFromVaultListToVaultDetail()
		vaultDetailSnapshot()

		navigateFromVaultDetailToOpenExistingVault()
		cloudServicesSnapshot()
	}

	private func onboardingSnapshot() {
		let onboardingTable = app.tables["Snapshot_OnboardingViewController"]
		XCTAssert(onboardingTable.waitForExistence(timeout: 3.0))
		snapshot("01-Onboarding")
	}

	private func navigateFromOnboardingToVaultList() {
		let onboardingTable = app.tables["Snapshot_OnboardingViewController"]
		let continueButton = onboardingTable.cells.firstMatch
		XCTAssert(continueButton.waitForIsHittable(timeout: 3.0))
		continueButton.tap()
	}

	private func vaultListSnapshot() {
		let vaultListTable = app.tables["Snapshot_VaultListViewController"]
		let workVault = vaultListTable.cells.element(boundBy: 0)
		XCTAssert(workVault.waitForIsHittable(timeout: 3.0))
		snapshot("02-VaultList")
	}

	private func navigateFromVaultListToVaultDetail() {
		let vaultListTable = app.tables["Snapshot_VaultListViewController"]
		let workVault = vaultListTable.cells.element(boundBy: 0)
		workVault.tap()
	}

	private func vaultDetailSnapshot() {
		let vaultDetailTableView = app.tables["Snapshot_VaultDetailViewController"]
		XCTAssert(vaultDetailTableView.waitForExistence(timeout: 3.0))
		snapshot("04-VaultDetail")
	}

	private func navigateFromVaultDetailToOpenExistingVault() {
		let tablesQuery = app.tables
		if UIDevice.current.userInterfaceIdiom == .phone {
			// Tap on Back
			app.navigationBars.buttons.element(boundBy: 0).tap()
		}
		// Tap on the + symbol
		let addVaultButton = app.buttons["Snapshot_AddVaultButton"]
		XCTAssert(addVaultButton.waitForIsHittable(timeout: 3.0))
		addVaultButton.tap()

		// Open Existing Vault
		let openExistingVaultButton = tablesQuery["Snapshot_AddVaultViewController"].buttons.element(boundBy: 1)
		XCTAssert(openExistingVaultButton.waitForIsHittable(timeout: 3.0))
		openExistingVaultButton.tap()
	}

	private func cloudServicesSnapshot() {
		let tablesQuery = app.tables
		XCTAssert(tablesQuery.staticTexts["Dropbox"].waitForIsHittable(timeout: 3.0))
		snapshot("03-CloudServices")
	}

	// MARK: Files App

	private func filesAppSnapshots() {
		app.launch()
		XCTAssert(app.wait(for: .runningForeground, timeout: 10.0))
		app.terminate()
		setupSnapshot(filesApp)
		filesApp.activate()
		switch UIDevice.current.userInterfaceIdiom {
		case .phone:
			iPhoneFilesAppSnapshots()
		case .pad:
			iPadFilesAppSnapshots()
		default:
			XCTFail("Device \(UIDevice.current.userInterfaceIdiom) not supported for Files app snapshots")
		}
		filesApp.terminate()
	}

	private func iPhoneFilesAppSnapshots() {
		enableCryptomatorInFilesApp()
		snapshotFilesOverview()

		showFilesAppUnlock()
		snapshotFilesAppUnlock()

		closeFilesAppUnlock()
		snapshotFilesAppDirectoryList()
	}

	private func iPadFilesAppSnapshots() {
		enableCryptomatorInFilesApp()
		showFilesAppUnlock()
		snapshotFilesAppUnlock()

		closeFilesAppUnlock()
		snapshotFilesAppDirectoryList()
	}

	private func enableCryptomatorInFilesApp() {
		XCTAssert(filesApp.wait(for: .runningForeground, timeout: 5.0))

		navigateFromRecentsToFilesAppOverview()
	}

	private func navigateFromRecentsToFilesAppOverview() {
		guard XCUIDevice.shared.orientation == .portrait else {
			return
		}
		// Tap on Browse
		let browseButton = filesApp.tabBars["DOC.browsingModeTabBar"].buttons.element(boundBy: 2)
		browseButton.tap(withNumberOfTaps: 2, numberOfTouches: 1)
		// On its first launch, Files can still open "On My iPhone" after the second tap
		if !cryptomatorCell.waitForIsHittable(timeout: 5.0) {
			browseButton.tap()
		}
	}

	private func snapshotFilesOverview() {
		XCTAssert(cryptomatorCell.waitForIsHittable(timeout: 3.0))
		snapshot("05-Files-Overview")
	}

	private func showFilesAppUnlock() {
		// Start Cryptomator FileProvider
		cryptomatorCell.tap()

		// Enable Cryptomator as FileProvider, unless it is already enabled
		let activateButton = filesApp.alerts.element(boundBy: 0).buttons.element(boundBy: 1)
		if activateButton.waitForExistence(timeout: 5.0) {
			activateButton.tap()
		}

		// Unlock Screen
		let vaultUnlockTableView = filesApp.tables["Snapshot_UnlockVaultViewController"]
		XCTAssert(vaultUnlockTableView.waitForExistence(timeout: 20.0))

		let passwordField = vaultUnlockTableView.textFields.firstMatch
		passwordField.typeText("••••••••")
	}

	private func closeFilesAppUnlock() {
		filesApp.buttons["Snapshot_UnlockButton"].tap()
	}

	private func snapshotFilesAppUnlock() {
		sleep(1)
		snapshot("06-Files-UnlockWithPassword")
	}

	private func snapshotFilesAppDirectoryList() {
		let vaultRootFolderView = filesApp.collectionViews["File View"]
		XCTAssert(vaultRootFolderView.value as? String == "Icon Mode")
		let cryptomatorJPGFile = vaultRootFolderView.cells["Cryptomator, jpg"]
		XCTAssert(cryptomatorJPGFile.waitForIsHittable(timeout: 10.0))
		snapshot("07-Files-DirectoryList")
	}

	private func enableBiometrics() {
		SnapshotBiometrics.enrolled()
	}
}

extension XCUIElement {
	func waitForIsHittable(timeout: TimeInterval) -> Bool {
		return waitForPredicate(NSPredicate(format: "isHittable == true"), timeout: timeout)
	}

	private func waitForPredicate(_ predicate: NSPredicate, timeout: TimeInterval) -> Bool {
		let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
		let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
		return result == .completed
	}
}
