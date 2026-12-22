//
//  AccountAccessRecoveryTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import GRDB
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class AccountAccessRecoveryTests: XCTestCase {
	private let accountUID = "account-1"
	private var database: DatabaseWriter!
	private var providerManagerMock: CloudProviderUpdatingMock!
	private var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!
	private var vaultLockingMock: VaultLockingMock!
	private var fileProviderConnectorMock: FileProviderConnectorMock!
	private var recoveredAccountUIDs = [String]()
	private var settledVaultLocks = [(vaultUID: String, succeeded: Bool)]()
	private var subscribers = Set<AnyCancellable>()

	override func setUp() async throws {
		try await super.setUp()
		let inMemoryDB = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(inMemoryDB)
		database = inMemoryDB
		try withDependencies {
			$0.database = database
		} operation: {
			try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .dropbox))
			try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: "account-2", cloudProviderType: .dropbox))
			try VaultAccountDBManager().saveNewAccount(VaultAccount(vaultUID: "vault-1", delegateAccountUID: accountUID, vaultPath: CloudPath("/Vault1"), vaultName: "Vault1"))
			try VaultAccountDBManager().saveNewAccount(VaultAccount(vaultUID: "vault-2", delegateAccountUID: accountUID, vaultPath: CloudPath("/Vault2"), vaultName: "Vault2"))
			try VaultAccountDBManager().saveNewAccount(VaultAccount(vaultUID: "vault-3", delegateAccountUID: "account-2", vaultPath: CloudPath("/Vault3"), vaultName: "Vault3"))
		}
		providerManagerMock = CloudProviderUpdatingMock()
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = true
		vaultLockingMock = VaultLockingMock()
		fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.proxy = vaultLockingMock
		NotificationCenter.default.publisher(for: .accountAccessDidRecover).sink { [weak self] notification in
			guard let self, let accountUID = notification.object as? String else {
				return
			}
			XCTAssertEqual(1, self.signInStatusManagerMock.clearSignInRequiredForAccountUIDCallsCount, "The marker must be cleared before the notification")
			XCTAssert(self.vaultLockingMock.gracefulLockVaultReceivedDomainIdentifiers.isEmpty, "No vault may be locked before the notification")
			self.recoveredAccountUIDs.append(accountUID)
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: .accountAccessRecoveryVaultLockDidSettle).sink { [weak self] notification in
			guard let vaultUID = notification.object as? String, let succeeded = notification.userInfo?[AccountAccessRecovery.vaultLockSucceededKey] as? Bool else {
				return
			}
			self?.settledVaultLocks.append((vaultUID, succeeded))
		}.store(in: &subscribers)
	}

	/// XCTest keeps every test case instance alive, so its observers would otherwise see the notifications of later tests.
	override func tearDown() async throws {
		subscribers.removeAll()
		try await super.tearDown()
	}

	func testRecoveryClearsMarkerAndGracefullyLocksEachVaultOfTheAccount() async {
		await recover(expectedSettledVaultLocks: 2)

		XCTAssertEqual([accountUID], providerManagerMock.providerShouldUpdateWithReceivedInvocations)
		XCTAssertEqual([accountUID], signInStatusManagerMock.clearSignInRequiredForAccountUIDReceivedInvocations)
		XCTAssertEqual([accountUID], recoveredAccountUIDs)
		XCTAssertEqual(Set(["vault-1", "vault-2"].map { NSFileProviderDomainIdentifier($0) }), Set(vaultLockingMock.gracefulLockVaultReceivedDomainIdentifiers))
		XCTAssertEqual(2, vaultLockingMock.gracefulLockVaultReceivedDomainIdentifiers.count)
		XCTAssert(vaultLockingMock.forceLockVaultReceivedDomainIdentifiers.isEmpty)
		XCTAssertEqual(["vault-1": true, "vault-2": true], settledVaultLocksByVaultUID())
		XCTAssertEqual(2, fileProviderConnectorMock.xpcInvalidationCallCount)
	}

	func testRecoveryOfUnmarkedAccountStillLocksItsVaults() async {
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false

		await recover(expectedSettledVaultLocks: 2)

		XCTAssertEqual([accountUID], recoveredAccountUIDs)
		XCTAssertEqual(Set(["vault-1", "vault-2"].map { NSFileProviderDomainIdentifier($0) }), Set(vaultLockingMock.gracefulLockVaultReceivedDomainIdentifiers))
	}

	func testSilentVaultDelaysNeitherAnotherVaultNorTheClearedMarker() async {
		vaultLockingMock.gracefulLockVaultSilentDomainIdentifiers = [NSFileProviderDomainIdentifier("vault-1")]
		vaultLockingMock.gracefulLockVaultErrors = [NSFileProviderDomainIdentifier("vault-2"): MaintenanceModeError.runningCloudTask]

		await recover(expectedSettledVaultLocks: 2, vaultLockTimeout: .milliseconds(300))

		XCTAssertEqual(["vault-2", "vault-1"], settledVaultLocks.map { $0.vaultUID })
		XCTAssertEqual(["vault-1": false, "vault-2": false], settledVaultLocksByVaultUID())
		XCTAssertEqual([accountUID], signInStatusManagerMock.clearSignInRequiredForAccountUIDReceivedInvocations)
		XCTAssertFalse(signInStatusManagerMock.markSignInRequiredForVaultUIDCalled)
		XCTAssertEqual(2, fileProviderConnectorMock.xpcInvalidationCallCount)
	}

	func testConnectionArrivingAfterTheDeadlineLocksNothingAndIsReleased() async {
		fileProviderConnectorMock.connectionDelay = .milliseconds(600)

		await recover(expectedSettledVaultLocks: 2, vaultLockTimeout: .milliseconds(300))

		XCTAssertEqual(["vault-1": false, "vault-2": false], settledVaultLocksByVaultUID())
		XCTAssert(vaultLockingMock.gracefulLockVaultReceivedDomainIdentifiers.isEmpty)
		XCTAssertEqual(2, fileProviderConnectorMock.xpcInvalidationCallCount)
	}

	func testRefusedConnectionSettlesWithoutWaitingForTheDeadline() async {
		fileProviderConnectorMock.proxy = nil

		await recover(expectedSettledVaultLocks: 2, expectedReleasedConnections: 0)

		XCTAssertEqual(["vault-1": false, "vault-2": false], settledVaultLocksByVaultUID())
		XCTAssertEqual(0, fileProviderConnectorMock.xpcInvalidationCallCount)
	}

	func testBrokenConnectionSettlesWithoutWaitingForTheDeadline() async {
		let brokenConnectionMock = BrokenConnectionVaultLockingMock()
		fileProviderConnectorMock.proxy = brokenConnectionMock

		await recover(expectedSettledVaultLocks: 2)

		XCTAssertEqual(["vault-1": false, "vault-2": false], settledVaultLocksByVaultUID())
		XCTAssertEqual(2, brokenConnectionMock.gracefulLockVaultReceivedDomainIdentifiers.count)
		XCTAssertEqual(2, fileProviderConnectorMock.xpcInvalidationCallCount)
	}

	func testNewAccountWithoutVaultsOrMarkerIsNeitherAnnouncedNorLocked() async throws {
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
		let recovery = createRecovery()

		recovery.providerShouldUpdate(with: "account-3")
		try await Task.sleep(for: .milliseconds(100))

		XCTAssertEqual(["account-3"], providerManagerMock.providerShouldUpdateWithReceivedInvocations)
		XCTAssertFalse(signInStatusManagerMock.clearSignInRequiredForAccountUIDCalled)
		XCTAssert(recoveredAccountUIDs.isEmpty)
		XCTAssert(vaultLockingMock.gracefulLockVaultReceivedDomainIdentifiers.isEmpty)
		XCTAssert(settledVaultLocks.isEmpty)
	}

	// MARK: - Helpers

	private func createRecovery(vaultLockTimeout: Duration = .seconds(600)) -> AccountAccessRecovery {
		return withDependencies {
			$0.database = database
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			AccountAccessRecovery(providerManager: providerManagerMock, signInStatusManager: signInStatusManagerMock, vaultAccountManager: VaultAccountDBManager(), vaultLockTimeout: vaultLockTimeout)
		}
	}

	private func recover(expectedSettledVaultLocks: Int, expectedReleasedConnections: Int? = nil, vaultLockTimeout: Duration = .seconds(600)) async {
		let allSettled = XCTestExpectation(description: "Every vault lock settled")
		allSettled.expectedFulfillmentCount = expectedSettledVaultLocks
		NotificationCenter.default.publisher(for: .accountAccessRecoveryVaultLockDidSettle).sink { _ in
			allSettled.fulfill()
		}.store(in: &subscribers)
		// A connection is released after its lock settled, so the test waits for both.
		var expectations = [allSettled]
		let releasedConnections = expectedReleasedConnections ?? expectedSettledVaultLocks
		if releasedConnections > 0 {
			let allReleased = XCTestExpectation(description: "Every connection released")
			allReleased.expectedFulfillmentCount = releasedConnections
			fileProviderConnectorMock.doneHandler = { allReleased.fulfill() }
			expectations.append(allReleased)
		}
		createRecovery(vaultLockTimeout: vaultLockTimeout).providerShouldUpdate(with: accountUID)
		// On a starved CI runner, these tests can take over a minute right after the simulator boots.
		// The default deadline outlasts this wait, so a lock that only settles at its deadline fails the test.
		await fulfillment(of: expectations, timeout: 120.0)
	}

	private func settledVaultLocksByVaultUID() -> [String: Bool] {
		return Dictionary(settledVaultLocks.map { ($0.vaultUID, $0.succeeded) }, uniquingKeysWith: { first, _ in first })
	}
}

/// Stands in for an XPC proxy whose connection breaks once a call was sent. A call on this proxy never gets an answer, as the error handler of the proxy `getXPC` returns only logs. A proxy derived from it answers each call by calling its own error handler in place of the reply.
private final class BrokenConnectionVaultLockingMock: VaultLockingMock, NSXPCProxyCreating {
	private var errorHandler: (@Sendable (Error) -> Void)?
	private var rootProxy: BrokenConnectionVaultLockingMock?

	func remoteObjectProxy() -> Any {
		return self
	}

	func remoteObjectProxyWithErrorHandler(_ handler: @escaping @Sendable (Error) -> Void) -> Any {
		let derivedProxy = BrokenConnectionVaultLockingMock()
		derivedProxy.errorHandler = handler
		derivedProxy.rootProxy = self
		return derivedProxy
	}

	override func gracefulLockVault(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Error?) -> Void) {
		let recordingProxy = rootProxy ?? self
		recordingProxy.lockedVaults.append(domainIdentifier)
		recordingProxy.gracefulLockVaultReceivedDomainIdentifiers.append(domainIdentifier)
		errorHandler?(NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionInterrupted))
	}
}
