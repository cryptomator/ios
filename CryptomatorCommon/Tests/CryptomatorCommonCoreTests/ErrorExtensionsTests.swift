//
//  ErrorExtensionsTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 21.04.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import CryptomatorCryptoLib
import FileProvider
import XCTest

class ErrorExtensionsTests: XCTestCase {
	// MARK: - isNoInternetConnectionError

	func testIsNoInternetConnectionErrorForCloudProviderError() {
		XCTAssertTrue(CloudProviderError.noInternetConnection.isNoInternetConnectionError)
	}

	func testIsNoInternetConnectionErrorForLocalizedCloudProviderError() {
		let error = LocalizedCloudProviderError.noInternetConnection
		XCTAssertTrue(error.isNoInternetConnectionError)
	}

	func testIsNoInternetConnectionErrorForNSFileProviderError() {
		let error = NSFileProviderError(.serverUnreachable)
		XCTAssertTrue(error.isNoInternetConnectionError)
	}

	func testIsNoInternetConnectionErrorReturnsFalseForUnrelatedError() {
		XCTAssertFalse(CloudProviderError.unauthorized.isNoInternetConnectionError)
	}

	// MARK: - isItemTypeMismatchError

	func testIsItemTypeMismatchError() {
		XCTAssertTrue(CloudProviderError.itemTypeMismatch.isItemTypeMismatchError)
		XCTAssertTrue(LocalizedCloudProviderError.itemTypeMismatch(cloudPath: CloudPath("/File")).isItemTypeMismatchError)
		XCTAssertFalse(CloudProviderError.itemNotFound.isItemTypeMismatchError)
	}

	// MARK: - isReportedFileServerError

	func testIsReportedFileServerErrorSurvivesSecureCoding() throws {
		let error = CocoaError.fileServerFailure(text: "Denied") as NSError
		let archive = try NSKeyedArchiver.archivedData(withRootObject: error, requiringSecureCoding: true)
		let receivedError = try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(ofClass: NSError.self, from: archive)) as Error
		XCTAssertTrue(receivedError.isReportedFileServerError)
		XCTAssertEqual("Denied", receivedError.localizedDescription)
	}

	func testIsReportedFileServerErrorReturnsFalseForTheSameCodeOfOtherProviders() {
		XCTAssertFalse(CocoaError(.fileReadUnknown).isReportedFileServerError)
	}

	// MARK: - isUnauthorizedError

	func testIsUnauthorizedErrorForCloudProviderError() {
		XCTAssertTrue(CloudProviderError.unauthorized.isUnauthorizedError)
	}

	func testIsUnauthorizedErrorForLocalizedCloudProviderError() {
		let error = LocalizedCloudProviderError.unauthorized
		XCTAssertTrue(error.isUnauthorizedError)
	}

	func testIsUnauthorizedErrorReturnsFalseForUnrelatedError() {
		XCTAssertFalse(CloudProviderError.noInternetConnection.isUnauthorizedError)
		XCTAssertFalse(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut).isUnauthorizedError)
	}

	// MARK: - isItemNotFoundError

	func testIsItemNotFoundErrorForCloudProviderError() {
		XCTAssertTrue(CloudProviderError.itemNotFound.isItemNotFoundError)
	}

	func testIsItemNotFoundErrorForLocalizedCloudProviderError() {
		let error = LocalizedCloudProviderError.itemNotFound(cloudPath: CloudPath("/Vault"))
		XCTAssertTrue(error.isItemNotFoundError)
	}

	func testIsItemNotFoundErrorReturnsFalseForUnrelatedError() {
		XCTAssertFalse(CloudProviderError.noInternetConnection.isItemNotFoundError)
		XCTAssertFalse(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut).isItemNotFoundError)
	}

	// MARK: - relinkNeed

	func testRelinkNeed() {
		XCTAssertEqual(.folderAccessLost, LocalFileSystemBookmarkError.bookmarkNotFound.relinkNeed)
		XCTAssertEqual(.folderNotFound, VaultManagerError.vaultFolderNotFound.relinkNeed)
		XCTAssertEqual(.hubVaultFolderNotFound, VaultManagerError.hubVaultFolderNotFound.relinkNeed)
	}

	func testRelinkNeedForErrorBridgedOverXPC() throws {
		let folderAccessLostError = try secureCodingRoundTrip(XPCErrorHelper.bridgeError(LocalFileSystemBookmarkError.bookmarkNotFound))
		XCTAssertEqual(.folderAccessLost, folderAccessLostError.relinkNeed)
		let folderNotFoundError = try secureCodingRoundTrip(XPCErrorHelper.bridgeError(VaultManagerError.vaultFolderNotFound))
		XCTAssertEqual(.folderNotFound, folderNotFoundError.relinkNeed)
		let hubVaultFolderNotFoundError = try secureCodingRoundTrip(XPCErrorHelper.bridgeError(VaultManagerError.hubVaultFolderNotFound))
		XCTAssertEqual(.hubVaultFolderNotFound, hubVaultFolderNotFoundError.relinkNeed)
	}

	func testRelinkNeedReturnsNilForUnrelatedError() {
		XCTAssertNil(VaultManagerError.vaultAlreadyExists.relinkNeed)
		XCTAssertNil(CloudProviderError.itemNotFound.relinkNeed)
	}

	// MARK: - isCredentialMissingError

	func testIsCredentialMissingError() throws {
		XCTAssertTrue(CloudProviderAccountError.credentialMissing.isCredentialMissingError)
		XCTAssertTrue(try secureCodingRoundTrip(XPCErrorHelper.bridgeError(CloudProviderAccountError.credentialMissing)).isCredentialMissingError)
		XCTAssertFalse(CloudProviderAccountError.accountNotFoundError.isCredentialMissingError)
	}

	// MARK: - isOperationRunningError

	func testIsOperationRunningError() throws {
		XCTAssertTrue(MaintenanceModeError.operationRunning.isOperationRunningError)
		XCTAssertTrue(try secureCodingRoundTrip(XPCErrorHelper.bridgeError(MaintenanceModeError.operationRunning)).isOperationRunningError)
		XCTAssertFalse(MaintenanceModeError.runningCloudTask.isOperationRunningError)
		XCTAssertFalse(try secureCodingRoundTrip(XPCErrorHelper.bridgeError(MaintenanceModeError.waitingChanges)).isOperationRunningError)
	}

	// MARK: - isInvalidPassphraseError

	func testIsInvalidPassphraseError() throws {
		XCTAssertTrue(MasterkeyFileError.invalidPassphrase.isInvalidPassphraseError)
		XCTAssertTrue(try secureCodingRoundTrip(XPCErrorHelper.bridgeError(MasterkeyFileError.invalidPassphrase)).isInvalidPassphraseError)
		XCTAssertFalse(MasterkeyFileError.malformedMasterkeyFile("").isInvalidPassphraseError)
	}

	// MARK: - isServerKeyChangedError

	func testIsServerKeyChangedError() throws {
		XCTAssertTrue(SFTPError.hostKeyMismatch.isServerKeyChangedError)
		XCTAssertTrue(try secureCodingRoundTrip(XPCErrorHelper.bridgeError(SFTPError.hostKeyMismatch)).isServerKeyChangedError)
		XCTAssertFalse(SFTPError.status(3).isServerKeyChangedError)
		XCTAssertFalse(SFTPError.noCommonAlgorithm.isServerKeyChangedError)
		XCTAssertFalse(CloudProviderError.unauthorized.isServerKeyChangedError)
	}

	// MARK: - isShareAccessDeniedError

	func testIsShareAccessDeniedError() {
		XCTAssertTrue(SMBError.status(0xC000_0022).isShareAccessDeniedError)
		XCTAssertFalse(SMBError.status(0xC000_0043).isShareAccessDeniedError)
		XCTAssertFalse(SMBAuthenticatorError.shareAccessDenied.isShareAccessDeniedError)
		XCTAssertFalse(CloudProviderError.unauthorized.isShareAccessDeniedError)
	}

	// MARK: - isTransientConnectivityError

	func testIsTransientConnectivityErrorIncludesNoInternetConnectionErrors() {
		XCTAssertTrue(CloudProviderError.noInternetConnection.isTransientConnectivityError)
		XCTAssertTrue(NSFileProviderError(.serverUnreachable).isTransientConnectivityError)
	}

	func testIsTransientConnectivityErrorForNSURLErrors() {
		let transientCodes = [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet]
		for code in transientCodes {
			let error = NSError(domain: NSURLErrorDomain, code: code)
			XCTAssertTrue(error.isTransientConnectivityError, "Expected NSURLError code \(code) to be transient")
		}
	}

	func testIsTransientConnectivityErrorReturnsFalseForNonTransientNSURLError() {
		let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL)
		XCTAssertFalse(error.isTransientConnectivityError)
	}

	func testIsTransientConnectivityErrorReturnsFalseForUnrelatedError() {
		XCTAssertFalse(CloudProviderError.unauthorized.isTransientConnectivityError)
	}

	private func secureCodingRoundTrip(_ error: NSError) throws -> NSError {
		let data = try NSKeyedArchiver.archivedData(withRootObject: error, requiringSecureCoding: true)
		return try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(ofClass: NSError.self, from: data))
	}
}
