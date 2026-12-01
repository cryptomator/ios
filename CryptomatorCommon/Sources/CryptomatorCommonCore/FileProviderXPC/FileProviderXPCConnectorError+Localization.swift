//
//  FileProviderXPCConnectorError+Localization.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 01.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

extension FileProviderXPCConnectorError: LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .serviceNotSupported, .rawProxyCastingFailed, .typeMismatch:
			return LocalizedString.getValue("fileProviderXPCConnector.error.connectionFailed")
		case .domainNotFound:
			return LocalizedString.getValue("fileProviderXPCConnector.error.domainNotFound")
		}
	}
}
