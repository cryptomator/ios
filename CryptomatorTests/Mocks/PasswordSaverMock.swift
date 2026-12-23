//
//  PasswordSaverMock.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit
@testable import Cryptomator

@MainActor
final class PasswordSaverMock: PasswordSaving {
	var saveThrowableError: Error?
	var saveReceivedInvocations = [(password: String, entry: PasswordManagerEntry)]()
	var saveClosure: (() async throws -> Void)?

	func save(password: String, as entry: PasswordManagerEntry, in window: UIWindow) async throws {
		if let error = saveThrowableError {
			throw error
		}
		saveReceivedInvocations.append((password: password, entry: entry))
		try await saveClosure?()
	}
}
