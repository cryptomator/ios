//
//  CloudProviderAccountError+Localization.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

extension CloudProviderAccountError: LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .accountNotFoundError:
			return LocalizedString.getValue("cloudProviderAccount.error.accountNotFound")
		case .credentialMissing:
			return LocalizedString.getValue("cloudProviderAccount.error.credentialMissing")
		case .loginHoldsOtherVaults:
			return LocalizedString.getValue("cloudProviderAccount.error.loginHoldsOtherVaults")
		case .vaultsUnreadable:
			return LocalizedString.getValue("cloudProviderAccount.error.vaultsUnreadable")
		}
	}
}
