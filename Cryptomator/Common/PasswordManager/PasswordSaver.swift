//
//  PasswordSaver.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import AuthenticationServices
import CocoaLumberjackSwift
import CryptomatorCommonCore
import Dependencies
import UIKit

nonisolated protocol PasswordSaving: Sendable {
	/// Returns normally as well when the person declines, because iOS doesn't report the choice.
	@MainActor func save(password: String, as entry: PasswordManagerEntry, in window: UIWindow) async throws
}

nonisolated struct PasswordSaver: PasswordSaving {
	private static let domain = "cryptomator.app"

	@MainActor func save(password: String, as entry: PasswordManagerEntry, in window: UIWindow) async throws {
		if #available(iOS 26.2, *) {
			try await ASCredentialDataManager().save(password: ASPasswordCredential(user: entry.userName, password: password), for: ASAutoFillURLScope(host: PasswordSaver.domain), title: entry.title, anchor: window)
		} else {
			try await saveInICloudKeychain(password: password, userName: entry.userName)
		}
	}

	private func saveInICloudKeychain(password: String, userName: String) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			SecAddSharedWebCredential(PasswordSaver.domain as CFString, userName as CFString, password as CFString) { @Sendable error in
				if let error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			}
		}
	}
}

extension UIViewController {
	/// Only logs a failure and does nothing without a window, because the operation that used the password has already succeeded.
	func offerToSavePassword(_ password: String, as entry: PasswordManagerEntry, in window: UIWindow?, with passwordSaver: PasswordSaving) async {
		guard let window else {
			return
		}
		do {
			try await lockScreen {
				try await passwordSaver.save(password: password, as: entry, in: window)
			}
		} catch {
			DDLogError("Offering to save the vault password failed with error: \(error)")
		}
	}

	/// Takes no input while `operation` runs, because the person could otherwise leave the screen or start the same action again. That holds even if iOS shows something itself, such as its offer to save, because it needs a moment to do so.
	func lockScreen<T>(during operation: () async throws -> T) async rethrows -> T {
		let lockedView = outermostParent.view
		let wasModalInPresentation = isModalInPresentation
		// Locking the screen would close the keyboard too, but on iOS 27.3 the next screen then still leaves room for the keyboard.
		view.endEditing(true)
		lockedView?.isUserInteractionEnabled = false
		isModalInPresentation = true
		defer {
			lockedView?.isUserInteractionEnabled = true
			isModalInPresentation = wasModalInPresentation
		}
		return try await operation()
	}

	/// A collapsed split view shows the bar buttons of the detail screen in the bar of the primary navigation controller.
	private var outermostParent: UIViewController {
		var viewController: UIViewController = self
		while let parent = viewController.parent {
			viewController = parent
		}
		return viewController
	}
}

private nonisolated enum PasswordSaverKey: DependencyKey {
	static var liveValue: any PasswordSaving {
		PasswordSaver()
	}

	#if DEBUG
	static let testValue: any PasswordSaving = UnimplementedPasswordSaver()
	#endif
}

nonisolated extension DependencyValues {
	var passwordSaver: any PasswordSaving {
		get { self[PasswordSaverKey.self] }
		set { self[PasswordSaverKey.self] = newValue }
	}
}

#if DEBUG
private nonisolated struct UnimplementedPasswordSaver: PasswordSaving {
	@MainActor func save(password _: String, as _: PasswordManagerEntry, in _: UIWindow) async throws {
		reportIssue("\(Self.self).save(password:as:in:) not implemented")
		throw UnimplementedError()
	}

	private struct UnimplementedError: Error {}
}
#endif
