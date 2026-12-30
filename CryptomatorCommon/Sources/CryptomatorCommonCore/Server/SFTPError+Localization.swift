//
//  SFTPError+Localization.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessSFTP
import Foundation

extension SFTPError: @retroactive LocalizedError {
	static let permissionDenied = SFTPError.status(3)

	public var errorDescription: String? {
		switch self {
		case .permissionDenied:
			return LocalizedString.getValue("server.error.permissionDenied")
		case .hostKeyMismatch:
			return LocalizedString.getValue("sftp.error.hostKeyMismatch")
		case .noCommonAlgorithm:
			return LocalizedString.getValue("sftp.error.noCommonAlgorithm")
		case .additionalAuthenticationRequired:
			return LocalizedString.getValue("sftp.error.additionalAuthenticationRequired")
		case .privateKeyUnreadable:
			return LocalizedString.getValue("sftp.error.privateKeyUnreadable")
		case .basePathNotFound:
			return LocalizedString.getValue("sftp.error.basePathNotFound")
		case .localNetworkAccessDenied:
			return LocalizedString.getValue("server.error.localNetworkAccessDenied")
		case .status, .fileChangedDuringDownload, .protocolError:
			return LocalizedString.getValue("server.error.general")
		}
	}
}
