//
//  VaultAccessScreenTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import FileProvider
import XCTest
@testable import CryptomatorCommonCore

class VaultAccessScreenTests: XCTestCase {
	func testStoredStateDecidesWhatADeniedLoginMeans() {
		let error = NSFileProviderError(.notAuthenticated)
		XCTAssertEqual(.accessError(.serverKeyChanged), VaultAccessScreen(error: error, state: .init(serverKeyChanged: true, signInRequired: true)))
		XCTAssertEqual(.accessError(.unauthorized), VaultAccessScreen(error: error, state: .init(signInRequired: true)))
		XCTAssertEqual(.unlock, VaultAccessScreen(error: error, state: .init()), "Files kept an error that no longer holds")
	}

	func testMissingCredentialAndLostFolderAccessComeFirst() {
		let error = NSFileProviderError(.notAuthenticated)
		XCTAssertEqual(.accessError(.credentialMissing), VaultAccessScreen(error: error, state: .init(credentialMissing: true, relinkNeed: .folderAccessLost, serverKeyChanged: true)))
		XCTAssertEqual(.accessError(.relinkNeeded(.folderAccessLost)), VaultAccessScreen(error: error, state: .init(relinkNeed: .folderAccessLost, serverKeyChanged: true)))
	}

	func testLockedVaultIsUnlockedEvenIfItsAccountIsMarked() {
		XCTAssertEqual(.unlock, VaultAccessScreen(error: CocoaError(.userCancelled), state: .init(needsUnlock: true, serverKeyChanged: true, signInRequired: true)))
		XCTAssertEqual(.unlock, VaultAccessScreen(error: CloudProviderAccountError.credentialMissing, state: .init()))
		XCTAssertEqual(.unlock, VaultAccessScreen(error: MaintenanceModeError.operationRunning, state: .init()))
	}

	func testErrorOfAFileServerIsShown() {
		XCTAssertEqual(.message, VaultAccessScreen(error: CocoaError.fileServerFailure(text: "Denied"), state: .init()))
	}

	func testOtherErrorsShowTheOnboarding() {
		XCTAssertEqual(.onboarding, VaultAccessScreen(error: CocoaError(.fileNoSuchFile), state: .init()))
	}
}
