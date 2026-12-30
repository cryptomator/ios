//
//  CloudAccountSignInStatusManagerMock.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import Foundation

// swiftlint:disable all

/// @unchecked Sendable: test double, never touched concurrently
final class CloudAccountSignInStatusManagerMock: CloudAccountSignInStatusManager, @unchecked Sendable {
	// MARK: - markSignInRequired

	var markSignInRequiredForVaultUIDCallsCount = 0
	var markSignInRequiredForVaultUIDCalled: Bool {
		markSignInRequiredForVaultUIDCallsCount > 0
	}

	var markSignInRequiredForVaultUIDReceivedVaultUID: String?
	var markSignInRequiredForVaultUIDReceivedInvocations: [String] = []
	var markSignInRequiredForVaultUIDClosure: ((String) -> Void)?

	func markSignInRequired(forVaultUID vaultUID: String) {
		markSignInRequiredForVaultUIDCallsCount += 1
		markSignInRequiredForVaultUIDReceivedVaultUID = vaultUID
		markSignInRequiredForVaultUIDReceivedInvocations.append(vaultUID)
		markSignInRequiredForVaultUIDClosure?(vaultUID)
	}

	// MARK: - clearSignInRequired

	var clearSignInRequiredForVaultUIDCallsCount = 0
	var clearSignInRequiredForVaultUIDCalled: Bool {
		clearSignInRequiredForVaultUIDCallsCount > 0
	}

	var clearSignInRequiredForVaultUIDReceivedVaultUID: String?
	var clearSignInRequiredForVaultUIDReceivedInvocations: [String] = []
	var clearSignInRequiredForVaultUIDClosure: ((String) -> Void)?

	func clearSignInRequired(forVaultUID vaultUID: String) {
		clearSignInRequiredForVaultUIDCallsCount += 1
		clearSignInRequiredForVaultUIDReceivedVaultUID = vaultUID
		clearSignInRequiredForVaultUIDReceivedInvocations.append(vaultUID)
		clearSignInRequiredForVaultUIDClosure?(vaultUID)
	}

	// MARK: - clearSignInRequired

	var clearSignInRequiredForAccountUIDCallsCount = 0
	var clearSignInRequiredForAccountUIDCalled: Bool {
		clearSignInRequiredForAccountUIDCallsCount > 0
	}

	var clearSignInRequiredForAccountUIDReceivedAccountUID: String?
	var clearSignInRequiredForAccountUIDReceivedInvocations: [String] = []
	var clearSignInRequiredForAccountUIDClosure: ((String) -> Void)?

	func clearSignInRequired(forAccountUID accountUID: String) {
		clearSignInRequiredForAccountUIDCallsCount += 1
		clearSignInRequiredForAccountUIDReceivedAccountUID = accountUID
		clearSignInRequiredForAccountUIDReceivedInvocations.append(accountUID)
		clearSignInRequiredForAccountUIDClosure?(accountUID)
	}

	// MARK: - isSignInRequired

	var isSignInRequiredForVaultUIDCallsCount = 0
	var isSignInRequiredForVaultUIDCalled: Bool {
		isSignInRequiredForVaultUIDCallsCount > 0
	}

	var isSignInRequiredForVaultUIDReceivedVaultUID: String?
	var isSignInRequiredForVaultUIDReceivedInvocations: [String] = []
	var isSignInRequiredForVaultUIDReturnValue: Bool!
	var isSignInRequiredForVaultUIDClosure: ((String) -> Bool)?

	func isSignInRequired(forVaultUID vaultUID: String) -> Bool {
		isSignInRequiredForVaultUIDCallsCount += 1
		isSignInRequiredForVaultUIDReceivedVaultUID = vaultUID
		isSignInRequiredForVaultUIDReceivedInvocations.append(vaultUID)
		return isSignInRequiredForVaultUIDClosure.map({ $0(vaultUID) }) ?? isSignInRequiredForVaultUIDReturnValue
	}

	// MARK: - isSignInRequired

	var isSignInRequiredForAccountUIDCallsCount = 0
	var isSignInRequiredForAccountUIDCalled: Bool {
		isSignInRequiredForAccountUIDCallsCount > 0
	}

	var isSignInRequiredForAccountUIDReceivedAccountUID: String?
	var isSignInRequiredForAccountUIDReceivedInvocations: [String] = []
	var isSignInRequiredForAccountUIDReturnValue: Bool!
	var isSignInRequiredForAccountUIDClosure: ((String) -> Bool)?

	func isSignInRequired(forAccountUID accountUID: String) -> Bool {
		isSignInRequiredForAccountUIDCallsCount += 1
		isSignInRequiredForAccountUIDReceivedAccountUID = accountUID
		isSignInRequiredForAccountUIDReceivedInvocations.append(accountUID)
		return isSignInRequiredForAccountUIDClosure.map({ $0(accountUID) }) ?? isSignInRequiredForAccountUIDReturnValue
	}

	// MARK: - markServerKeyChanged

	var markServerKeyChangedForVaultUIDReceivedInvocations: [String] = []
	var markServerKeyChangedForVaultUIDReturnValue = true

	@discardableResult
	func markServerKeyChanged(forVaultUID vaultUID: String) -> Bool {
		markServerKeyChangedForVaultUIDReceivedInvocations.append(vaultUID)
		return markServerKeyChangedForVaultUIDReturnValue
	}

	var markServerKeyChangedForAccountUIDReceivedInvocations: [String] = []

	func markServerKeyChanged(forAccountUID accountUID: String) {
		markServerKeyChangedForAccountUIDReceivedInvocations.append(accountUID)
	}

	// MARK: - isServerKeyChanged

	var isServerKeyChangedForVaultUIDReceivedInvocations: [String] = []
	var isServerKeyChangedForAccountUIDReceivedInvocations: [String] = []
	/// For both functions.
	var isServerKeyChangedReturnValue = false

	func isServerKeyChanged(forVaultUID vaultUID: String) -> Bool {
		isServerKeyChangedForVaultUIDReceivedInvocations.append(vaultUID)
		return isServerKeyChangedReturnValue
	}

	func isServerKeyChanged(forAccountUID accountUID: String) -> Bool {
		isServerKeyChangedForAccountUIDReceivedInvocations.append(accountUID)
		return isServerKeyChangedReturnValue
	}
}

// swiftlint:enable all
#endif
