//
//  MaintenanceModeErrorLocalizationTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 31.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import XCTest

class MaintenanceModeErrorLocalizationTests: XCTestCase {
	func testWaitingChangesHaveAReadableTextOfTheirOwn() {
		let key = "maintenanceModeError.waitingChanges"
		let text = LocalizedString.getValue(key)
		XCTAssertNotEqual(key, text)
		XCTAssertEqual(text, MaintenanceModeError.waitingChanges.localizedDescription)
		XCTAssertNotEqual(text, MaintenanceModeError.runningCloudTask.localizedDescription)
	}
}
