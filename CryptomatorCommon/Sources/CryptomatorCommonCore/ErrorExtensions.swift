//
//  ErrorExtensions.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 21.04.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCryptoLib
import FileProvider
import Foundation

public extension Error {
	var isNoInternetConnectionError: Bool {
		if let cloudProviderError = self as? CloudProviderError, cloudProviderError == .noInternetConnection {
			return true
		}
		if let localizedError = self as? LocalizedCloudProviderError, case .noInternetConnection = localizedError {
			return true
		}
		if let fileProviderError = self as? NSFileProviderError, fileProviderError.code == .serverUnreachable {
			return true
		}
		return false
	}

	var isUnauthorizedError: Bool {
		if let cloudProviderError = self as? CloudProviderError, cloudProviderError == .unauthorized {
			return true
		}
		if let localizedError = self as? LocalizedCloudProviderError, case .unauthorized = localizedError {
			return true
		}
		return false
	}

	var isItemNotFoundError: Bool {
		if let cloudProviderError = self as? CloudProviderError, cloudProviderError == .itemNotFound {
			return true
		}
		if let localizedError = self as? LocalizedCloudProviderError, case .itemNotFound = localizedError {
			return true
		}
		return false
	}

	var isItemTypeMismatchError: Bool {
		if let cloudProviderError = self as? CloudProviderError, cloudProviderError == .itemTypeMismatch {
			return true
		}
		if let localizedError = self as? LocalizedCloudProviderError, case .itemTypeMismatch = localizedError {
			return true
		}
		return false
	}

	var relinkNeed: VaultRelinkNeed? {
		return VaultRelinkNeed.allCases.first { hasSameDomainAndCode(as: $0.error) }
	}

	var isCredentialMissingError: Bool {
		return hasSameDomainAndCode(as: CloudProviderAccountError.credentialMissing)
	}

	var isOperationRunningError: Bool {
		return hasSameDomainAndCode(as: MaintenanceModeError.operationRunning)
	}

	var isInvalidPassphraseError: Bool {
		return hasSameDomainAndCode(as: MasterkeyFileError.invalidPassphrase)
	}

	/// The server presented another key than the one that the user trusted.
	var isServerKeyChangedError: Bool {
		return hasSameDomainAndCode(as: SFTPError.hostKeyMismatch)
	}

	/// Only SMB or SFTP has such an error, and it has a text of its own.
	var isFileServerError: Bool {
		return self is SMBError || self is SFTPError
	}

	/// Whether the File Provider extension made it with `CocoaError.fileServerFailure(text:)`, also after it went through Files.
	var isReportedFileServerError: Bool {
		return (self as? CocoaError)?.userInfo[fileServerErrorKey] != nil
	}

	/// The user has no access to the item, which for the top level of a share says nothing about the folders below it.
	var isShareAccessDeniedError: Bool {
		return self as? SMBError == .accessDenied
	}

	/**
	 An error bridged over XPC arrives as a plain `NSError`, which a typed cast would miss.
	 */
	private func hasSameDomainAndCode(as expectedError: Error) -> Bool {
		let error = self as NSError
		let expectedError = expectedError as NSError
		return error.domain == expectedError.domain && error.code == expectedError.code
	}

	var isTransientConnectivityError: Bool {
		if isNoInternetConnectionError {
			return true
		}
		let nsError = self as NSError
		guard nsError.domain == NSURLErrorDomain else {
			return false
		}
		return [NSURLErrorTimedOut,
		        NSURLErrorCannotFindHost,
		        NSURLErrorCannotConnectToHost,
		        NSURLErrorNetworkConnectionLost,
		        NSURLErrorDNSLookupFailed,
		        NSURLErrorNotConnectedToInternet].contains(nsError.code)
	}
}

private let fileServerErrorKey = "fileServerError"

public extension CocoaError {
	/// How the File Provider extension reports an `isFileServerError`, because Files drops the text of an error outside the Cocoa and File Provider domains.
	static func fileServerFailure(text: String) -> CocoaError {
		return CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: text, fileServerErrorKey: true])
	}
}
