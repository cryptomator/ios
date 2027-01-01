//
//  VaultManagerMock.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 27.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Foundation

// swiftlint: disable all

/// @unchecked Sendable: test double, never touched concurrently
final class VaultManagerMock: VaultManager, @unchecked Sendable {
	// MARK: - createNewVault

	var createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordThrowableError: Error?
	var createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordCallsCount = 0
	var createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordCalled: Bool {
		createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordCallsCount > 0
	}

	var createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReceivedArguments: (vaultUID: String, delegateAccountUID: String, vaultPath: CloudPath, vaultConfig: VaultConfig, password: String)?
	var createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReceivedInvocations: [(vaultUID: String, delegateAccountUID: String, vaultPath: CloudPath, vaultConfig: VaultConfig, password: String)] = []
	var createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReturnValue: String!
	var createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordClosure: ((String, String, CloudPath, VaultConfig, String) async throws -> String)?

	func createNewVault(withVaultUID vaultUID: String, delegateAccountUID: String, vaultPath: CloudPath, vaultConfig: VaultConfig, password: String) async throws -> String {
		if let error = createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordThrowableError {
			throw error
		}
		createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordCallsCount += 1
		createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReceivedArguments = (vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultConfig: vaultConfig, password: password)
		createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReceivedInvocations.append((vaultUID: vaultUID, delegateAccountUID: delegateAccountUID, vaultPath: vaultPath, vaultConfig: vaultConfig, password: password))
		if let closure = createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordClosure {
			return try await closure(vaultUID, delegateAccountUID, vaultPath, vaultConfig, password)
		}
		return createNewVaultWithVaultUIDDelegateAccountUIDVaultPathVaultConfigPasswordReturnValue
	}

	// MARK: - manualUnlockVault

	var manualUnlockVaultWithUIDKekThrowableError: Error?
	var manualUnlockVaultWithUIDKekCallsCount = 0
	var manualUnlockVaultWithUIDKekCalled: Bool {
		manualUnlockVaultWithUIDKekCallsCount > 0
	}

	var manualUnlockVaultWithUIDKekReceivedArguments: (vaultUID: String, kek: [UInt8])?
	var manualUnlockVaultWithUIDKekReceivedInvocations: [(vaultUID: String, kek: [UInt8])] = []
	var manualUnlockVaultWithUIDKekReturnValue: CloudProvider!
	var manualUnlockVaultWithUIDKekClosure: ((String, [UInt8]) throws -> CloudProvider)?

	func manualUnlockVault(withUID vaultUID: String, kek: [UInt8]) throws -> CloudProvider {
		if let error = manualUnlockVaultWithUIDKekThrowableError {
			throw error
		}
		manualUnlockVaultWithUIDKekCallsCount += 1
		manualUnlockVaultWithUIDKekReceivedArguments = (vaultUID: vaultUID, kek: kek)
		manualUnlockVaultWithUIDKekReceivedInvocations.append((vaultUID: vaultUID, kek: kek))
		return try manualUnlockVaultWithUIDKekClosure.map({ try $0(vaultUID, kek) }) ?? manualUnlockVaultWithUIDKekReturnValue
	}

	// MARK: - createVaultProvider

	var createVaultProviderWithUIDMasterkeyThrowableError: Error?
	var createVaultProviderWithUIDMasterkeyCallsCount = 0
	var createVaultProviderWithUIDMasterkeyCalled: Bool {
		createVaultProviderWithUIDMasterkeyCallsCount > 0
	}

	var createVaultProviderWithUIDMasterkeyReceivedArguments: (vaultUID: String, masterkey: Masterkey)?
	var createVaultProviderWithUIDMasterkeyReceivedInvocations: [(vaultUID: String, masterkey: Masterkey)] = []
	var createVaultProviderWithUIDMasterkeyReturnValue: CloudProvider!
	var createVaultProviderWithUIDMasterkeyClosure: ((String, Masterkey) throws -> CloudProvider)?

	func createVaultProvider(withUID vaultUID: String, masterkey: Masterkey) throws -> CloudProvider {
		if let error = createVaultProviderWithUIDMasterkeyThrowableError {
			throw error
		}
		createVaultProviderWithUIDMasterkeyCallsCount += 1
		createVaultProviderWithUIDMasterkeyReceivedArguments = (vaultUID: vaultUID, masterkey: masterkey)
		createVaultProviderWithUIDMasterkeyReceivedInvocations.append((vaultUID: vaultUID, masterkey: masterkey))
		return try createVaultProviderWithUIDMasterkeyClosure.map({ try $0(vaultUID, masterkey) }) ?? createVaultProviderWithUIDMasterkeyReturnValue
	}

	// MARK: - removeVault

	var removeVaultWithUIDThrowableError: Error?
	var removeVaultWithUIDCallsCount = 0
	var removeVaultWithUIDCalled: Bool {
		removeVaultWithUIDCallsCount > 0
	}

	var removeVaultWithUIDReceivedVaultUID: String?
	var removeVaultWithUIDReceivedInvocations: [String] = []
	var removeVaultWithUIDReturnValue: Task<Void, Never>!
	var removeVaultWithUIDClosure: ((String) throws -> Task<Void, Never>)?

	func removeVault(withUID vaultUID: String) throws -> Task<Void, Never> {
		if let error = removeVaultWithUIDThrowableError {
			throw error
		}
		removeVaultWithUIDCallsCount += 1
		removeVaultWithUIDReceivedVaultUID = vaultUID
		removeVaultWithUIDReceivedInvocations.append(vaultUID)
		return try removeVaultWithUIDClosure.map({ try $0(vaultUID) }) ?? removeVaultWithUIDReturnValue
	}

	// MARK: - removeVaults

	var removeVaultsWithUIDsThrowableError: Error?
	var removeVaultsWithUIDsCallsCount = 0
	var removeVaultsWithUIDsCalled: Bool {
		removeVaultsWithUIDsCallsCount > 0
	}

	var removeVaultsWithUIDsReceivedVaultUIDs: [String]?
	var removeVaultsWithUIDsReceivedInvocations: [[String]] = []
	var removeVaultsWithUIDsClosure: (([String]) async throws -> Void)?

	func removeVaults(withUIDs vaultUIDs: [String]) async throws {
		if let error = removeVaultsWithUIDsThrowableError {
			throw error
		}
		removeVaultsWithUIDsCallsCount += 1
		removeVaultsWithUIDsReceivedVaultUIDs = vaultUIDs
		removeVaultsWithUIDsReceivedInvocations.append(vaultUIDs)
		try await removeVaultsWithUIDsClosure?(vaultUIDs)
	}

	// MARK: - removeAllUnusedFileProviderDomains

	var removeAllUnusedFileProviderDomainsThrowableError: Error?
	var removeAllUnusedFileProviderDomainsCallsCount = 0
	var removeAllUnusedFileProviderDomainsCalled: Bool {
		removeAllUnusedFileProviderDomainsCallsCount > 0
	}

	var removeAllUnusedFileProviderDomainsClosure: (() async throws -> Void)?

	func removeAllUnusedFileProviderDomains() async throws {
		if let error = removeAllUnusedFileProviderDomainsThrowableError {
			throw error
		}
		removeAllUnusedFileProviderDomainsCallsCount += 1
		try await removeAllUnusedFileProviderDomainsClosure?()
	}

	// MARK: - moveVault

	var moveVaultAccountToThrowableError: Error?
	var moveVaultAccountToCallsCount = 0
	var moveVaultAccountToCalled: Bool {
		moveVaultAccountToCallsCount > 0
	}

	var moveVaultAccountToReceivedArguments: (account: VaultAccount, targetVaultPath: CloudPath)?
	var moveVaultAccountToReceivedInvocations: [(account: VaultAccount, targetVaultPath: CloudPath)] = []
	var moveVaultAccountToClosure: ((VaultAccount, CloudPath) async throws -> Void)?

	func moveVault(account: VaultAccount, to targetVaultPath: CloudPath) async throws {
		if let error = moveVaultAccountToThrowableError {
			throw error
		}
		moveVaultAccountToCallsCount += 1
		moveVaultAccountToReceivedArguments = (account: account, targetVaultPath: targetVaultPath)
		moveVaultAccountToReceivedInvocations.append((account: account, targetVaultPath: targetVaultPath))
		try await moveVaultAccountToClosure?(account, targetVaultPath)
	}

	// MARK: - verifyPassword

	var verifyPasswordForVaultUIDThrowableError: Error?
	var verifyPasswordForVaultUIDCallsCount = 0
	var verifyPasswordForVaultUIDCalled: Bool {
		verifyPasswordForVaultUIDCallsCount > 0
	}

	var verifyPasswordForVaultUIDReceivedArguments: (password: String, vaultUID: String)?
	var verifyPasswordForVaultUIDReceivedInvocations: [(password: String, vaultUID: String)] = []
	var verifyPasswordForVaultUIDClosure: ((String, String) async throws -> Void)?

	func verifyPassword(_ password: String, forVaultUID vaultUID: String) async throws {
		if let error = verifyPasswordForVaultUIDThrowableError {
			throw error
		}
		verifyPasswordForVaultUIDCallsCount += 1
		verifyPasswordForVaultUIDReceivedArguments = (password: password, vaultUID: vaultUID)
		verifyPasswordForVaultUIDReceivedInvocations.append((password: password, vaultUID: vaultUID))
		try await verifyPasswordForVaultUIDClosure?(password, vaultUID)
	}

	// MARK: - changePassphrase

	var changePassphraseOldPassphraseNewPassphraseForVaultUIDThrowableError: Error?
	var changePassphraseOldPassphraseNewPassphraseForVaultUIDCallsCount = 0
	var changePassphraseOldPassphraseNewPassphraseForVaultUIDCalled: Bool {
		changePassphraseOldPassphraseNewPassphraseForVaultUIDCallsCount > 0
	}

	var changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments: (oldPassphrase: String, newPassphrase: String, vaultUID: String)?
	var changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedInvocations: [(oldPassphrase: String, newPassphrase: String, vaultUID: String)] = []
	var changePassphraseOldPassphraseNewPassphraseForVaultUIDClosure: ((String, String, String) async throws -> Void)?

	func changePassphrase(oldPassphrase: String, newPassphrase: String, forVaultUID vaultUID: String) async throws {
		if let error = changePassphraseOldPassphraseNewPassphraseForVaultUIDThrowableError {
			throw error
		}
		changePassphraseOldPassphraseNewPassphraseForVaultUIDCallsCount += 1
		changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedArguments = (oldPassphrase: oldPassphrase, newPassphrase: newPassphrase, vaultUID: vaultUID)
		changePassphraseOldPassphraseNewPassphraseForVaultUIDReceivedInvocations.append((oldPassphrase: oldPassphrase, newPassphrase: newPassphrase, vaultUID: vaultUID))
		try await changePassphraseOldPassphraseNewPassphraseForVaultUIDClosure?(oldPassphrase, newPassphrase, vaultUID)
	}

	// MARK: - verifyRecoveryKey

	var verifyRecoveryKeyForVaultUIDThrowableError: Error?
	var verifyRecoveryKeyForVaultUIDCallsCount = 0
	var verifyRecoveryKeyForVaultUIDCalled: Bool {
		verifyRecoveryKeyForVaultUIDCallsCount > 0
	}

	var verifyRecoveryKeyForVaultUIDReceivedArguments: (masterkey: Masterkey, vaultUID: String)?
	var verifyRecoveryKeyForVaultUIDReceivedInvocations: [(masterkey: Masterkey, vaultUID: String)] = []
	var verifyRecoveryKeyForVaultUIDClosure: ((Masterkey, String) async throws -> Void)?

	func verifyRecoveryKey(_ masterkey: Masterkey, forVaultUID vaultUID: String) async throws {
		if let error = verifyRecoveryKeyForVaultUIDThrowableError {
			throw error
		}
		verifyRecoveryKeyForVaultUIDCallsCount += 1
		verifyRecoveryKeyForVaultUIDReceivedArguments = (masterkey: masterkey, vaultUID: vaultUID)
		verifyRecoveryKeyForVaultUIDReceivedInvocations.append((masterkey: masterkey, vaultUID: vaultUID))
		try await verifyRecoveryKeyForVaultUIDClosure?(masterkey, vaultUID)
	}

	// MARK: - resetPassphrase

	var resetPassphraseMasterkeyNewPassphraseForVaultUIDThrowableError: Error?
	var resetPassphraseMasterkeyNewPassphraseForVaultUIDCallsCount = 0
	var resetPassphraseMasterkeyNewPassphraseForVaultUIDCalled: Bool {
		resetPassphraseMasterkeyNewPassphraseForVaultUIDCallsCount > 0
	}

	var resetPassphraseMasterkeyNewPassphraseForVaultUIDReceivedArguments: (masterkey: Masterkey, newPassphrase: String, vaultUID: String)?
	var resetPassphraseMasterkeyNewPassphraseForVaultUIDReceivedInvocations: [(masterkey: Masterkey, newPassphrase: String, vaultUID: String)] = []
	var resetPassphraseMasterkeyNewPassphraseForVaultUIDClosure: ((Masterkey, String, String) async throws -> Void)?

	func resetPassphrase(masterkey: Masterkey, newPassphrase: String, forVaultUID vaultUID: String) async throws {
		if let error = resetPassphraseMasterkeyNewPassphraseForVaultUIDThrowableError {
			throw error
		}
		resetPassphraseMasterkeyNewPassphraseForVaultUIDCallsCount += 1
		resetPassphraseMasterkeyNewPassphraseForVaultUIDReceivedArguments = (masterkey: masterkey, newPassphrase: newPassphrase, vaultUID: vaultUID)
		resetPassphraseMasterkeyNewPassphraseForVaultUIDReceivedInvocations.append((masterkey: masterkey, newPassphrase: newPassphrase, vaultUID: vaultUID))
		try await resetPassphraseMasterkeyNewPassphraseForVaultUIDClosure?(masterkey, newPassphrase, vaultUID)
	}

	// MARK: - addExistingHubVault

	var addExistingHubVaultThrowableError: Error?
	var addExistingHubVaultCallsCount = 0
	var addExistingHubVaultCalled: Bool {
		addExistingHubVaultCallsCount > 0
	}

	var addExistingHubVaultReceivedVault: ExistingHubVault?
	var addExistingHubVaultReceivedInvocations: [ExistingHubVault] = []
	var addExistingHubVaultClosure: ((ExistingHubVault) async throws -> Void)?

	func addExistingHubVault(_ vault: ExistingHubVault) async throws {
		if let error = addExistingHubVaultThrowableError {
			throw error
		}
		addExistingHubVaultCallsCount += 1
		addExistingHubVaultReceivedVault = vault
		addExistingHubVaultReceivedInvocations.append(vault)
		try await addExistingHubVaultClosure?(vault)
	}

	// MARK: - manualUnlockVault

	var manualUnlockVaultWithUIDRawKeyThrowableError: Error?
	var manualUnlockVaultWithUIDRawKeyCallsCount = 0
	var manualUnlockVaultWithUIDRawKeyCalled: Bool {
		manualUnlockVaultWithUIDRawKeyCallsCount > 0
	}

	var manualUnlockVaultWithUIDRawKeyReceivedArguments: (vaultUID: String, rawKey: [UInt8])?
	var manualUnlockVaultWithUIDRawKeyReceivedInvocations: [(vaultUID: String, rawKey: [UInt8])] = []
	var manualUnlockVaultWithUIDRawKeyReturnValue: CloudProvider!
	var manualUnlockVaultWithUIDRawKeyClosure: ((String, [UInt8]) throws -> CloudProvider)?

	func manualUnlockVault(withUID vaultUID: String, rawKey: [UInt8]) throws -> CloudProvider {
		if let error = manualUnlockVaultWithUIDRawKeyThrowableError {
			throw error
		}
		manualUnlockVaultWithUIDRawKeyCallsCount += 1
		manualUnlockVaultWithUIDRawKeyReceivedArguments = (vaultUID: vaultUID, rawKey: rawKey)
		manualUnlockVaultWithUIDRawKeyReceivedInvocations.append((vaultUID: vaultUID, rawKey: rawKey))
		return try manualUnlockVaultWithUIDRawKeyClosure.map({ try $0(vaultUID, rawKey) }) ?? manualUnlockVaultWithUIDRawKeyReturnValue
	}

	// MARK: - moveLeftoverLockBinding

	var moveLeftoverLockBindingForVaultUIDThrowableError: Error?
	var moveLeftoverLockBindingForVaultUIDCallsCount = 0
	var moveLeftoverLockBindingForVaultUIDCalled: Bool {
		moveLeftoverLockBindingForVaultUIDCallsCount > 0
	}

	var moveLeftoverLockBindingForVaultUIDReceivedVaultUID: String?
	var moveLeftoverLockBindingForVaultUIDReceivedInvocations: [String] = []
	var moveLeftoverLockBindingForVaultUIDReturnValue: MoveLeftoverLockBinding?
	var moveLeftoverLockBindingForVaultUIDClosure: ((String) throws -> MoveLeftoverLockBinding?)?

	func moveLeftoverLockBinding(forVaultUID vaultUID: String) throws -> MoveLeftoverLockBinding? {
		if let error = moveLeftoverLockBindingForVaultUIDThrowableError {
			throw error
		}
		moveLeftoverLockBindingForVaultUIDCallsCount += 1
		moveLeftoverLockBindingForVaultUIDReceivedVaultUID = vaultUID
		moveLeftoverLockBindingForVaultUIDReceivedInvocations.append(vaultUID)
		if let moveLeftoverLockBindingForVaultUIDClosure = moveLeftoverLockBindingForVaultUIDClosure {
			return try moveLeftoverLockBindingForVaultUIDClosure(vaultUID)
		}
		return moveLeftoverLockBindingForVaultUIDReturnValue
	}

	// MARK: - relinkNeed

	var relinkNeedForVaultUIDCallsCount = 0
	var relinkNeedForVaultUIDCalled: Bool {
		relinkNeedForVaultUIDCallsCount > 0
	}

	var relinkNeedForVaultUIDReceivedVaultUID: String?
	var relinkNeedForVaultUIDReceivedInvocations: [String] = []
	var relinkNeedForVaultUIDReturnValue: VaultRelinkNeed?
	var relinkNeedForVaultUIDClosure: ((String) -> VaultRelinkNeed?)?

	func relinkNeed(forVaultUID vaultUID: String) -> VaultRelinkNeed? {
		relinkNeedForVaultUIDCallsCount += 1
		relinkNeedForVaultUIDReceivedVaultUID = vaultUID
		relinkNeedForVaultUIDReceivedInvocations.append(vaultUID)
		if let relinkNeedForVaultUIDClosure = relinkNeedForVaultUIDClosure {
			return relinkNeedForVaultUIDClosure(vaultUID)
		}
		return relinkNeedForVaultUIDReturnValue
	}

	// MARK: - checkRelinkTarget

	var checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLThrowableError: Error?
	var checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLCallsCount = 0
	var checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLCalled: Bool {
		checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLCallsCount > 0
	}

	var checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReceivedArguments: (vaultUID: String, provider: CloudProvider, vaultPath: CloudPath, localRootURL: URL?)?
	var checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReceivedInvocations: [(vaultUID: String, provider: CloudProvider, vaultPath: CloudPath, localRootURL: URL?)] = []
	var checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReturnValue: VaultRelinkTarget!
	var checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLClosure: ((String, CloudProvider, CloudPath, URL?) async throws -> VaultRelinkTarget)?

	func checkRelinkTarget(forVaultUID vaultUID: String, provider: CloudProvider, vaultPath: CloudPath, localRootURL: URL?) async throws -> VaultRelinkTarget {
		if let error = checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLThrowableError {
			throw error
		}
		checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLCallsCount += 1
		checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReceivedArguments = (vaultUID: vaultUID, provider: provider, vaultPath: vaultPath, localRootURL: localRootURL)
		checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReceivedInvocations.append((vaultUID: vaultUID, provider: provider, vaultPath: vaultPath, localRootURL: localRootURL))
		if let checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLClosure = checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLClosure {
			return try await checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLClosure(vaultUID, provider, vaultPath, localRootURL)
		}
		return checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReturnValue
	}

	// MARK: - relinkCloudVault

	var relinkCloudVaultAccountToValidatedThrowableError: Error?
	var relinkCloudVaultAccountToValidatedCallsCount = 0
	var relinkCloudVaultAccountToValidatedCalled: Bool {
		relinkCloudVaultAccountToValidatedCallsCount > 0
	}

	var relinkCloudVaultAccountToValidatedReceivedArguments: (account: VaultAccount, targetVaultPath: CloudPath, validated: VaultRelinkTarget)?
	var relinkCloudVaultAccountToValidatedReceivedInvocations: [(account: VaultAccount, targetVaultPath: CloudPath, validated: VaultRelinkTarget)] = []
	var relinkCloudVaultAccountToValidatedClosure: ((VaultAccount, CloudPath, VaultRelinkTarget) async throws -> Void)?

	func relinkCloudVault(account: VaultAccount, to targetVaultPath: CloudPath, validated: VaultRelinkTarget) async throws {
		if let error = relinkCloudVaultAccountToValidatedThrowableError {
			throw error
		}
		relinkCloudVaultAccountToValidatedCallsCount += 1
		relinkCloudVaultAccountToValidatedReceivedArguments = (account: account, targetVaultPath: targetVaultPath, validated: validated)
		relinkCloudVaultAccountToValidatedReceivedInvocations.append((account: account, targetVaultPath: targetVaultPath, validated: validated))
		try await relinkCloudVaultAccountToValidatedClosure?(account, targetVaultPath, validated)
	}

	// MARK: - relinkLocalVault

	var relinkLocalVaultAccountRootURLValidatedThrowableError: Error?
	var relinkLocalVaultAccountRootURLValidatedCallsCount = 0
	var relinkLocalVaultAccountRootURLValidatedCalled: Bool {
		relinkLocalVaultAccountRootURLValidatedCallsCount > 0
	}

	var relinkLocalVaultAccountRootURLValidatedReceivedArguments: (account: VaultAccount, rootURL: URL, validated: VaultRelinkTarget)?
	var relinkLocalVaultAccountRootURLValidatedReceivedInvocations: [(account: VaultAccount, rootURL: URL, validated: VaultRelinkTarget)] = []
	var relinkLocalVaultAccountRootURLValidatedClosure: ((VaultAccount, URL, VaultRelinkTarget) async throws -> Void)?

	func relinkLocalVault(account: VaultAccount, rootURL: URL, validated: VaultRelinkTarget) async throws {
		if let error = relinkLocalVaultAccountRootURLValidatedThrowableError {
			throw error
		}
		relinkLocalVaultAccountRootURLValidatedCallsCount += 1
		relinkLocalVaultAccountRootURLValidatedReceivedArguments = (account: account, rootURL: rootURL, validated: validated)
		relinkLocalVaultAccountRootURLValidatedReceivedInvocations.append((account: account, rootURL: rootURL, validated: validated))
		try await relinkLocalVaultAccountRootURLValidatedClosure?(account, rootURL, validated)
	}

	// MARK: - providerShouldUpdate

	var providerShouldUpdateForVaultUIDCallsCount = 0
	var providerShouldUpdateForVaultUIDCalled: Bool {
		providerShouldUpdateForVaultUIDCallsCount > 0
	}

	var providerShouldUpdateForVaultUIDReceivedVaultUID: String?
	var providerShouldUpdateForVaultUIDReceivedInvocations: [String] = []
	var providerShouldUpdateForVaultUIDClosure: ((String) -> Void)?

	func providerShouldUpdate(forVaultUID vaultUID: String) {
		providerShouldUpdateForVaultUIDCallsCount += 1
		providerShouldUpdateForVaultUIDReceivedVaultUID = vaultUID
		providerShouldUpdateForVaultUIDReceivedInvocations.append(vaultUID)
		providerShouldUpdateForVaultUIDClosure?(vaultUID)
	}

	// MARK: - credentialMissing

	var credentialMissingForVaultUIDCallsCount = 0
	var credentialMissingForVaultUIDCalled: Bool {
		credentialMissingForVaultUIDCallsCount > 0
	}

	var credentialMissingForVaultUIDReceivedVaultUID: String?
	var credentialMissingForVaultUIDReceivedInvocations: [String] = []
	var credentialMissingForVaultUIDReturnValue: Bool!
	var credentialMissingForVaultUIDClosure: ((String) -> Bool)?

	func credentialMissing(forVaultUID vaultUID: String) -> Bool {
		credentialMissingForVaultUIDCallsCount += 1
		credentialMissingForVaultUIDReceivedVaultUID = vaultUID
		credentialMissingForVaultUIDReceivedInvocations.append(vaultUID)
		if let credentialMissingForVaultUIDClosure = credentialMissingForVaultUIDClosure {
			return credentialMissingForVaultUIDClosure(vaultUID)
		}
		return credentialMissingForVaultUIDReturnValue
	}

	// MARK: - checkLoginHoldsAccountVaults

	var checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError: Error?
	var checkLoginHoldsAccountVaultsAccountUIDProviderCallsCount = 0
	var checkLoginHoldsAccountVaultsAccountUIDProviderCalled: Bool {
		checkLoginHoldsAccountVaultsAccountUIDProviderCallsCount > 0
	}

	var checkLoginHoldsAccountVaultsAccountUIDProviderReceivedArguments: (accountUID: String, provider: CloudProvider)?
	var checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations: [(accountUID: String, provider: CloudProvider)] = []
	var checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue: [String] = []
	var checkLoginHoldsAccountVaultsAccountUIDProviderClosure: ((String, CloudProvider) async throws -> [String])?

	func checkLoginHoldsAccountVaults(accountUID: String, provider: CloudProvider) async throws -> [String] {
		if let error = checkLoginHoldsAccountVaultsAccountUIDProviderThrowableError {
			throw error
		}
		checkLoginHoldsAccountVaultsAccountUIDProviderCallsCount += 1
		checkLoginHoldsAccountVaultsAccountUIDProviderReceivedArguments = (accountUID: accountUID, provider: provider)
		checkLoginHoldsAccountVaultsAccountUIDProviderReceivedInvocations.append((accountUID: accountUID, provider: provider))
		if let checkLoginHoldsAccountVaultsAccountUIDProviderClosure = checkLoginHoldsAccountVaultsAccountUIDProviderClosure {
			return try await checkLoginHoldsAccountVaultsAccountUIDProviderClosure(accountUID, provider)
		}
		return checkLoginHoldsAccountVaultsAccountUIDProviderReturnValue
	}
}

// swiftlint: enable all
#endif
