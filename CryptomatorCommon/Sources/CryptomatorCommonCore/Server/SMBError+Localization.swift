//
//  SMBError+Localization.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

extension SMBError: @retroactive LocalizedError {
	static let accessDenied = SMBError.status(0xC000_0022)

	public var errorDescription: String? {
		switch self {
		case .accessDenied:
			return LocalizedString.getValue("server.error.permissionDenied")
		case .signatureMismatch, .insecureNegotiation, .encryptionUnavailable:
			return LocalizedString.getValue("smb.error.unprotectedConnection")
		case .guestSession:
			return LocalizedString.getValue("smb.error.guestAccessOnly")
		case .status, .unexpectedResponse, .fileChangedDuringDownload:
			return LocalizedString.getValue("server.error.general")
		}
	}
}

extension SMBAuthenticatorError: @retroactive LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .shareNotFound:
			return LocalizedString.getValue("smb.error.shareNotFound")
		case .shareAccessDenied:
			return LocalizedString.getValue("smb.error.shareAccessDenied")
		case .unsupportedProtocolVersion:
			return LocalizedString.getValue("smb.error.unsupportedProtocolVersion")
		case .guestAccessOnly:
			return LocalizedString.getValue("smb.error.guestAccessOnly")
		case .localNetworkAccessDenied:
			return LocalizedString.getValue("server.error.localNetworkAccessDenied")
		}
	}
}
