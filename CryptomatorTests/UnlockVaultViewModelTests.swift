//
//  UnlockVaultViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 21.04.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCryptoLib
import Dependencies
import FileProvider
import XCTest
@testable import CryptomatorCommonCore

@MainActor
class UnlockVaultViewModelTests: XCTestCase {
	private let vaultUID = "UnlockTestVault"
	private let passphrase = "testPassword"
	private var domain: NSFileProviderDomain!
	private var vaultAccount: VaultAccount!
	private var masterkeyFileData: Data!

	private var vaultCacheMock: VaultCacheMock!
	private var passwordManagerMock: CryptomatorCommonCore.VaultPasswordManagerMock!
	private var providerManagerMock: CloudProviderManagerStub!
	private var vaultAccountManagerMock: VaultAccountManagerStub!
	private var fileProviderConnectorMock: FileProviderConnectorMock!
	private var vaultUnlockingMock: VaultUnlockingMock!

	override func setUp() async throws {
		try await super.setUp()
		domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(vaultUID), displayName: "Unlock Test Vault", pathRelativeToDocumentStorage: vaultUID)
		vaultAccount = VaultAccount(vaultUID: vaultUID, delegateAccountUID: "delegate-\(vaultUID)", vaultPath: CloudPath("/Vault"), vaultName: "Unlock Test Vault")

		let masterkey = try Masterkey.createFromRaw(rawKey: [UInt8](repeating: 0x55, count: 64))
		masterkeyFileData = try MasterkeyFile.lock(masterkey: masterkey, vaultVersion: 8, passphrase: passphrase, pepper: [UInt8](), scryptCostParam: 2)

		vaultCacheMock = VaultCacheMock()
		vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: nil, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		passwordManagerMock = CryptomatorCommonCore.VaultPasswordManagerMock()
		providerManagerMock = CloudProviderManagerStub()
		vaultAccountManagerMock = VaultAccountManagerStub(vaultAccount: vaultAccount)
		vaultUnlockingMock = VaultUnlockingMock()
		fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = vaultUnlockingMock
	}

	// MARK: - Swallow-path (offline / cached-only signals)

	func testUnlockSwallowsCloudProviderNoInternetConnection() async throws {
		try await assertUnlockSucceeds(withRefreshError: CloudProviderError.noInternetConnection)
	}

	func testUnlockSwallowsLocalizedCloudProviderNoInternetConnection() async throws {
		try await assertUnlockSucceeds(withRefreshError: LocalizedCloudProviderError.noInternetConnection)
	}

	func testUnlockSwallowsNSURLErrorTimedOut() async throws {
		try await assertUnlockSucceeds(withRefreshError: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
	}

	func testUnlockSwallowsNSURLErrorNotConnectedToInternet() async throws {
		try await assertUnlockSucceeds(withRefreshError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
	}

	func testUnlockSwallowsNSURLErrorNetworkConnectionLost() async throws {
		try await assertUnlockSucceeds(withRefreshError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost))
	}

	func testUnlockSwallowsLocalizedCloudProviderItemNotFound() async throws {
		try await assertUnlockSucceeds(withRefreshError: LocalizedCloudProviderError.itemNotFound(cloudPath: CloudPath("/Vault/masterkey.cryptomator")))
	}

	func testUnlockSwallowsCloudProviderItemNotFound() async throws {
		try await assertUnlockSucceeds(withRefreshError: CloudProviderError.itemNotFound)
	}

	// MARK: - Failure path (should still surface)

	func testUnlockFailsOnLocalizedCloudProviderUnauthorized() async throws {
		try await assertUnlockFails(withRefreshError: LocalizedCloudProviderError.unauthorized)
	}

	func testUnlockFailsOnNonTransientNSURLError() async throws {
		try await assertUnlockFails(withRefreshError: NSError(domain: NSURLErrorDomain, code: NSURLErrorUserCancelledAuthentication))
	}

	func testUnlockFailsOnUnrelatedError() async throws {
		try await assertUnlockFails(withRefreshError: NSError(domain: "TestDomain", code: 42))
	}

	// MARK: - Hub

	/// The masterkey file from before the conversion is still cached, and the password still matches it.
	func testUnlockOfVaultConvertedToHubRequiresHubSignIn() async throws {
		vaultCacheMock.refreshVaultCacheForWithClosure = { [vaultCacheMock, hubVault = try makeCachedVault(keyId: hubKeyId)] _, _ in
			vaultCacheMock?.getCachedVaultWithVaultUIDReturnValue = hubVault
		}

		await XCTAssertThrowsAsyncError(try await makeViewModel().unlock(withPassword: passphrase, storePasswordInKeychain: true)) { error in
			guard case UnlockVaultViewModelError.hubSignInRequired = error else {
				return XCTFail("Throws the wrong error: \(error)")
			}
		}

		XCTAssertEqual(0, vaultUnlockingMock.unlockVaultKekCallsCount)
		XCTAssertFalse(passwordManagerMock.setPasswordForVaultUIDCalled)
	}

	func testCanQuickUnlockOnlyWithoutHubConfig() throws {
		passwordManagerMock.hasPasswordForVaultUIDReturnValue = true
		for (keyId, canQuickUnlock) in [("masterkeyfile:masterkey.cryptomator", true), (hubKeyId, false)] {
			vaultCacheMock.getCachedVaultWithVaultUIDReturnValue = try makeCachedVault(keyId: keyId)
			XCTAssertEqual(canQuickUnlock, makeViewModel().canQuickUnlock, keyId)
		}
	}

	// MARK: - Helpers

	private let hubKeyId = "hub+https://example.com/api/vaults/1"

	private func makeCachedVault(keyId: String) throws -> CachedVault {
		let vaultConfigToken = try VaultConfig.createForNewVault().toToken(keyId: keyId, rawKey: [UInt8](repeating: 0x55, count: 64))
		return CachedVault(vaultUID: vaultUID, masterkeyFileData: masterkeyFileData, vaultConfigToken: vaultConfigToken, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
	}

	private func makeViewModel() -> UnlockVaultViewModel {
		return withDependencies({
			$0.fileProviderConnector = self.fileProviderConnectorMock
		}, operation: {
			UnlockVaultViewModel(domain: self.domain,
			                     wrongBiometricalPassword: false,
			                     passwordManager: self.passwordManagerMock,
			                     vaultAccountManager: self.vaultAccountManagerMock,
			                     providerManager: self.providerManagerMock,
			                     vaultCache: self.vaultCacheMock)
		})
	}

	private func assertUnlockSucceeds(withRefreshError refreshError: Error, file: StaticString = #filePath, line: UInt = #line) async throws {
		vaultCacheMock.refreshVaultCacheForWithThrowableError = refreshError
		let viewModel = makeViewModel()

		do {
			try await viewModel.unlock(withPassword: passphrase, storePasswordInKeychain: false)
		} catch {
			XCTFail("Expected unlock to succeed when refresh failed with swallowed error \(refreshError), but got \(error)", file: file, line: line)
		}
		XCTAssertEqual(1, vaultUnlockingMock.unlockVaultKekCallsCount, "XPC unlock should run after swallow", file: file, line: line)
	}

	private func assertUnlockFails(withRefreshError refreshError: Error, file: StaticString = #filePath, line: UInt = #line) async throws {
		vaultCacheMock.refreshVaultCacheForWithThrowableError = refreshError
		let viewModel = makeViewModel()

		await XCTAssertThrowsAsyncError(try await viewModel.unlock(withPassword: passphrase, storePasswordInKeychain: false), "Expected unlock to throw refresh error \(refreshError), but it succeeded", file: file, line: line)
		XCTAssertEqual(0, vaultUnlockingMock.unlockVaultKekCallsCount, "XPC unlock must not run on failure path", file: file, line: line)
	}
}

class VaultAccountManagerStub: VaultAccountManager {
	private let vaultAccount: VaultAccount

	init(vaultAccount: VaultAccount) {
		self.vaultAccount = vaultAccount
	}

	func getAccount(with _: String) throws -> VaultAccount {
		return vaultAccount
	}

	func saveNewAccount(_: VaultAccount) throws {
		throw MockError.notMocked
	}

	func removeAccount(with _: String) throws {
		throw MockError.notMocked
	}

	func removeAccounts(with _: [String]) throws {
		throw MockError.notMocked
	}

	func getAllAccounts() throws -> [VaultAccount] {
		throw MockError.notMocked
	}

	func updateAccount(_: VaultAccount) throws {
		throw MockError.notMocked
	}
}

class CloudProviderManagerStub: CloudProviderManager, CloudProviderUpdating {
	let provider: CloudProvider

	init(provider: CloudProvider = CryptomatorCommonCore.CloudProviderMock()) {
		self.provider = provider
	}

	func getProvider(with _: String) throws -> CloudProvider {
		return provider
	}

	func getBackgroundSessionProvider(with _: String, sessionIdentifier _: String) throws -> CloudProvider {
		throw MockError.notMocked
	}

	func providerShouldUpdate(with _: String) {}
}
