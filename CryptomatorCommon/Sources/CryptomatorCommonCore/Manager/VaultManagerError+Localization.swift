//
//  VaultManagerError+Localization.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

extension VaultManagerError: LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .vaultFolderNotFound:
			return LocalizedString.getValue("vaultManager.error.vaultFolderNotFound")
		case .hubVaultFolderNotFound:
			return LocalizedString.getValue("vaultManager.error.hubVaultFolderNotFound")
		case .filesMismatch:
			return LocalizedString.getValue("vaultManager.error.filesMismatch")
		case .passwordChangeNotConfirmed:
			return LocalizedString.getValue("vaultManager.error.passwordChangeNotConfirmed")
		case .vaultAlreadyExists, .vaultVersionNotSupported, .fileProviderDomainNotFound, .moveVaultInsideItself:
			return nil
		}
	}
}
