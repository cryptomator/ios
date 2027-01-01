//
//  QuickUnlockFailure.swift
//  FileProviderExtensionUI
//
//  Created by Tobias Hagemann on 01.09.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation
import LocalAuthentication

/**
 What to do after a biometric unlock failed.

 The quick unlock has nothing else on screen, thus `dismiss` and `wrongSavedPassword` leave the user without a visible result. They are therefore correct only when the user chose to stop, or when Files explains the failure itself.
 */
enum QuickUnlockFailure: Equatable {
	/// The user asked for the password, or biometric authentication is unavailable on this device.
	case fallBackToPassword
	/// The vault was converted to a Hub vault, so the saved password must not unlock it anymore.
	case signInToHub
	/// The biometric authentication ended for a reason the user does not need explained, e.g. a cancellation or a failed match.
	case dismiss
	/// The password saved for the biometric unlock is wrong. Files explains it once the quick unlock is closed.
	case wrongSavedPassword
	/// The unlock failed for a reason the user must see, e.g. an expired cloud session.
	case report

	init(error: Error) {
		if case UnlockVaultViewModelError.hubSignInRequired = error {
			self = .signInToHub
			return
		}
		guard let laError = error as? LAError else {
			self = error.isInvalidPassphraseError ? .wrongSavedPassword : .report
			return
		}
		switch laError.code {
		case .userFallback, .biometryLockout, .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet, .notInteractive, .invalidContext:
			self = .fallBackToPassword
		default:
			self = .dismiss
		}
	}
}
