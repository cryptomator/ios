//
//  MicrosoftGraphLogins.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
import MSAL

/// Asks MSAL for a list of accounts, because its lookup of a single account reports an unknown one with neither an account nor an error, which Swift turns into a generic error.
@MainActor
public enum MicrosoftGraphLogins {
	/// - Throws: `CloudProviderAccountError.credentialMissing` if the login is gone or not signed in anymore, `MicrosoftGraphCredentialError.noUsername` if the account has no username, and otherwise what MSAL's account lookup throws.
	public static func username(for credentialID: String, setup: MicrosoftGraphSetup) throws -> String {
		let parameters = MSALAccountEnumerationParameters(identifier: credentialID)
		guard let account = try setup.clientApplication.accounts(for: parameters).first else {
			throw CloudProviderAccountError.credentialMissing
		}
		guard let username = account.username else {
			throw MicrosoftGraphCredentialError.noUsername
		}
		return username
	}

	/// Also removes the remaining tokens of a login that MSAL doesn't count as signed in anymore. Does nothing if MSAL doesn't know the login.
	public static func deauthenticate(credentialID: String, setup: MicrosoftGraphSetup) throws {
		let parameters = MSALAccountEnumerationParameters(identifier: credentialID)
		parameters.returnOnlySignedInAccounts = false
		for account in try setup.clientApplication.accounts(for: parameters) {
			try setup.clientApplication.remove(account)
		}
	}
}
