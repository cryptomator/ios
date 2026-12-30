//
//  VaultAccessScreen.swift
//  FileProviderExtensionUI
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import FileProvider

enum VaultAccessErrorReason: Equatable {
	case serverKeyChanged
	case unauthorized
	case relinkNeeded(VaultRelinkNeed)
	case credentialMissing
	case operationRunning
}

/// The screen on which the sheet opens for an error that Files handed over. Files keeps handing over an error until it relaunches, so the stored state of the vault's account decides whether it still holds.
enum VaultAccessScreen: Equatable {
	case accessError(VaultAccessErrorReason)
	case unlock
	/// The error has a text of its own.
	case message
	case onboarding

	struct State {
		/// Whether the error itself asks for an unlock.
		var needsUnlock = false
		var credentialMissing = false
		var relinkNeed: VaultRelinkNeed?
		var serverKeyChanged = false
		var signInRequired = false
	}

	init(error: Error, state: State) {
		if state.credentialMissing {
			self = .accessError(.credentialMissing)
			return
		}
		// Besides a missing credential, only lost folder access skips the unlock here. A cached `folderNotFound` or `hubVaultFolderNotFound` may be stale, and both unlock paths refresh the cache first, so a folder that came back unlocks normally.
		if state.relinkNeed == .folderAccessLost {
			self = .accessError(.relinkNeeded(.folderAccessLost))
			return
		}
		switch error {
		case _ where state.needsUnlock:
			self = .unlock
		case let error as NSError where error.domain == NSFileProviderErrorDomain && error.code == NSFileProviderError.notAuthenticated.rawValue:
			// A listing of an unlocked vault met an expired session or another server key, and the extension marked the account. Once the user fixed that, the marker is gone, and the vault that the recovery locked needs an unlock instead.
			if state.serverKeyChanged {
				self = .accessError(.serverKeyChanged)
			} else if state.signInRequired {
				self = .accessError(.unauthorized)
			} else {
				self = .unlock
			}
		case let error where error.relinkNeed == .folderNotFound || error.relinkNeed == .hubVaultFolderNotFound || error.isCredentialMissingError || error.isOperationRunningError:
			self = .unlock
		case let error where error.isReportedFileServerError:
			self = .message
		default:
			self = .onboarding
		}
	}
}
