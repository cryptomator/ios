//
//  GoogleDriveAuthenticatorError+Localization.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccess
import CryptomatorCommonCore
import Foundation

extension GoogleDriveAuthenticatorError: @retroactive LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .authenticationFailed:
			return nil
		case .driveAccessNotGranted:
			return LocalizedString.getValue("googleDriveAuthenticator.error.driveAccessNotGranted")
		}
	}
}
