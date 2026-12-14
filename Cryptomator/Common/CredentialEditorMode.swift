//
//  CredentialEditorMode.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 14.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

enum CredentialEditorMode {
	case adding
	case editing
	case repairing(vaultManager: VaultManager)

	/// A repair starts from empty fields, so it treats the input like adding does, e.g. composing a preset's server address.
	var isEditing: Bool {
		if case .editing = self {
			return true
		}
		return false
	}
}
