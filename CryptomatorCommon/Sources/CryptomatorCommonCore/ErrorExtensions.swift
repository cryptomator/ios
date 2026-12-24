//
//  ErrorExtensions.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 21.04.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import FileProvider
import Foundation

public extension Error {
	/// For logs, which users can export. The full error can hold cleartext: a `FileManager` error names the path it failed on, and a collision error carries the existing item.
	var domainAndCode: String {
		let error = self as NSError
		return "\(error.domain) \(error.code)"
	}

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
