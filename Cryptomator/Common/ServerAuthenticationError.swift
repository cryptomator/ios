//
//  ServerAuthenticationError.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

enum ServerAuthenticationError: Error, Equatable {
	case invalidServerAddress
	case invalidCredentials
	case serverUnreachable
	case credentialBelongsToAnotherAccount
	case privateKeyRejected
	case smbLoginRejected

	/// Names the reasons that the library reports for every provider in the words of a login form.
	static func convert(_ error: Error, loginRejection: ServerAuthenticationError = .invalidCredentials) -> Error {
		if error.isUnauthorizedError {
			return loginRejection
		} else if error.isNoInternetConnectionError {
			return ServerAuthenticationError.serverUnreachable
		}
		return error
	}
}

extension ServerAuthenticationError: LocalizedError {
	var errorDescription: String? {
		switch self {
		case .invalidServerAddress:
			return LocalizedString.getValue("serverAuthentication.error.invalidServerAddress")
		case .invalidCredentials:
			return LocalizedString.getValue("serverAuthentication.error.invalidCredentials")
		case .serverUnreachable:
			return LocalizedString.getValue("serverAuthentication.error.serverUnreachable")
		case .credentialBelongsToAnotherAccount:
			return LocalizedString.getValue("serverAuthentication.error.credentialBelongsToAnotherAccount")
		case .privateKeyRejected:
			return LocalizedString.getValue("sftpAuthentication.error.privateKeyRejected")
		case .smbLoginRejected:
			return LocalizedString.getValue("smbAuthentication.error.loginRejected")
		}
	}
}
