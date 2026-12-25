//
//  UnlockRequestEndingTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import XCTest

class UnlockRequestEndingTests: XCTestCase {
	func testReloadsVaultAfterUnlock() {
		XCTAssertTrue(UnlockRequestEnding.unlocked.reloadsVault)
	}

	func testReloadsVaultAfterDeclinedBiometricUnlockToOfferThePassword() {
		XCTAssertTrue(UnlockRequestEnding.biometricUnlockDeclined.reloadsVault)
	}

	func testDoesNotReloadVaultAfterCancellation() {
		XCTAssertFalse(UnlockRequestEnding.canceled.reloadsVault)
	}
}
