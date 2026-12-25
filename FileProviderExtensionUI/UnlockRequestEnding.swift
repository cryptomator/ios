//
//  UnlockRequestEnding.swift
//  FileProviderExtensionUI
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

enum UnlockRequestEnding {
	case unlocked
	/// The biometric authentication was canceled or failed, or the password saved for it is wrong.
	case biometricUnlockDeclined
	/// The user canceled, dismissed an error, or left the Files app.
	case canceled

	/**
	 Whether the Files app has to load the vault again.

	 Without that, it keeps the error that it handed over. After a declined biometric unlock, its "Unlock" button would then start the biometric authentication again instead of showing the password screen.
	 */
	var reloadsVault: Bool {
		switch self {
		case .unlocked, .biometricUnlockDeclined:
			return true
		case .canceled:
			return false
		}
	}
}
