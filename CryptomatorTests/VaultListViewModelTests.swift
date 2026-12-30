//
//  VaultListViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 08.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import LocalAuthentication
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class VaultListViewModelTests: XCTestCase {
	private var vaultManagerMock: VaultDBManagerMock!
	private var vaultAccountManagerMock: VaultAccountManagerMock!
	private var passwordManagerMock: VaultPasswordManagerMock!
	private var vaultCacheMock: VaultCacheMock!
	private var fileProviderConnectorMock: FileProviderConnectorMock!
	private var signInStatusManagerMock: CloudAccountSignInStatusManagerMock!

	override func setUp() async throws {
		try await super.setUp()
		let cloudProviderManager = CloudProviderDBManager(accountManager: CloudProviderAccountDBManager())
		vaultAccountManagerMock = VaultAccountManagerMock()
		passwordManagerMock = VaultPasswordManagerMock()
		vaultCacheMock = VaultCacheMock()
		vaultManagerMock = VaultDBManagerMock(providerManager: cloudProviderManager, vaultAccountManager: vaultAccountManagerMock, vaultCache: vaultCacheMock, passwordManager: passwordManagerMock, masterkeyCacheManager: MasterkeyCacheManagerMock(), masterkeyCacheHelper: MasterkeyCacheHelperMock())
		fileProviderConnectorMock = FileProviderConnectorMock()
		signInStatusManagerMock = CloudAccountSignInStatusManagerMock()
		signInStatusManagerMock.isSignInRequiredForAccountUIDReturnValue = false
	}

	func testRefreshVaultsIsSorted() throws {
		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		XCTAssert(vaultListViewModel.getVaults().isEmpty)
		try vaultListViewModel.refreshItems()
		XCTAssertEqual(2, vaultListViewModel.getVaults().count)
		XCTAssertEqual(0, vaultListViewModel.getVaults()[0].listPosition)
		XCTAssertEqual(1, vaultListViewModel.getVaults()[1].listPosition)

		XCTAssertEqual(1, dbManagerMock.vaults[0].listPosition)
		XCTAssertEqual(0, dbManagerMock.vaults[1].listPosition)
	}

	func testMoveRow() throws {
		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		try vaultListViewModel.refreshItems()

		XCTAssertEqual(0, vaultListViewModel.getVaults()[0].listPosition)
		XCTAssertEqual(1, vaultListViewModel.getVaults()[1].listPosition)

		try vaultListViewModel.moveRow(at: 0, to: 1)
		XCTAssertEqual("vault1", vaultListViewModel.getVaults()[0].vaultListPosition.vaultUID)
		XCTAssertEqual(0, vaultListViewModel.getVaults()[0].listPosition)
		XCTAssertEqual("vault2", vaultListViewModel.getVaults()[1].vaultListPosition.vaultUID)
		XCTAssertEqual(1, vaultListViewModel.getVaults()[1].listPosition)

		XCTAssertEqual("vault1", dbManagerMock.updatedPositions[0].vaultUID)
		XCTAssertEqual(0, dbManagerMock.updatedPositions[0].position)
		XCTAssertEqual("vault2", dbManagerMock.updatedPositions[1].vaultUID)
		XCTAssertEqual(1, dbManagerMock.updatedPositions[1].position)
	}

	func testRemoveRow() async throws {
		let cachedVault = CachedVault(vaultUID: "vault2", masterkeyFileData: Data("".utf8), vaultConfigToken: nil, lastUpToDateCheck: Date(), masterkeyFileLastModifiedDate: nil, vaultConfigLastModifiedDate: nil)
		try vaultCacheMock.cache(cachedVault)

		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		try vaultListViewModel.refreshItems()

		XCTAssertEqual(0, vaultListViewModel.getVaults()[0].listPosition)
		XCTAssertEqual(1, vaultListViewModel.getVaults()[1].listPosition)

		try vaultListViewModel.removeRow(at: 0, acceptedLoss: .count(0))
		for removalTask in vaultManagerMock.removalTasks {
			await removalTask.value
		}

		// No renumber on delete: positions may have gaps and we don't update here
		XCTAssertEqual(0, dbManagerMock.updatedPositions.count)

		XCTAssertEqual("vault2", vaultAccountManagerMock.removedVaultUIDs[0])
		XCTAssertEqual(1, vaultManagerMock.removedFileProviderDomains.count)
		XCTAssertEqual("vault2", vaultManagerMock.removedFileProviderDomains[0])

		XCTAssertEqual(1, passwordManagerMock.removedPasswordForVaultUIDs.count)
		XCTAssert(passwordManagerMock.removedPasswordForVaultUIDs.contains(where: { $0 == "vault2" }))
	}

	func testLockVault() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		let vaultInfo = VaultInfo(vaultAccount: VaultAccount(vaultUID: "vault1", delegateAccountUID: "1", vaultPath: CloudPath("/vault1"), vaultName: "vault1"),
		                          cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox),
		                          vaultListPosition: VaultListPosition(position: 1, vaultUID: "vault1"))
		let vaultLockingMock = VaultLockingMock()
		fileProviderConnectorMock.proxy = vaultLockingMock
		try await withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			try await vaultListViewModel.lockVault(vaultInfo)
		}
		XCTAssertEqual(NSFileProviderDomainIdentifier("vault1"), fileProviderConnectorMock.passedDomainIdentifier)
		XCTAssertEqual(NSFileProviderServiceName("org.cryptomator.ios.vault-locking"), fileProviderConnectorMock.passedServiceName)

		XCTAssertEqual(1, vaultLockingMock.lockedVaults.count)
		XCTAssertTrue(vaultLockingMock.lockedVaults.contains(NSFileProviderDomainIdentifier("vault1")))

		XCTAssertEqual(0, vaultLockingMock.unlockedVaults.count)
		XCTAssertEqual(1, fileProviderConnectorMock.xpcInvalidationCallCount)
	}

	func testRefreshVaultLockedStates() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		try vaultListViewModel.refreshItems()

		XCTAssertTrue(vaultListViewModel.getVaults().allSatisfy({ !$0.vaultIsUnlocked.value }))

		let vaultLockingMock = VaultLockingMock()
		fileProviderConnectorMock.proxy = vaultLockingMock

		// Simulate an unlocked vault
		vaultLockingMock.unlockedVaults.append(NSFileProviderDomainIdentifier("vault1"))

		await withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			await vaultListViewModel.refreshVaultLockStates()
		}
		XCTAssertEqual(Set([NSFileProviderDomainIdentifier("vault1"), NSFileProviderDomainIdentifier("vault2")]), Set(fileProviderConnectorMock.connections.openedDomainIdentifiers(for: .vaultLocking)))

		let unlockedVaults = vaultListViewModel.getVaults().filter({ $0.vaultIsUnlocked.value })
		XCTAssertEqual(1, unlockedVaults.count)
		XCTAssertTrue(unlockedVaults.contains(where: { $0.vaultUID == "vault1" }))
		XCTAssertEqual(2, fileProviderConnectorMock.connections.invalidatedConnections(for: .vaultLocking).count)
	}

	func testRefreshVaultLockStatesReleasesAbandonedMaintenanceMode() async throws {
		let vaultListViewModel = createVaultListViewModel(dbManager: DatabaseManagerMock())
		try vaultListViewModel.refreshItems()
		let maintenanceHelperMock = MaintenanceModeHelperMock()
		maintenanceHelperMock.isMaintenanceModeEnabled = true
		maintenanceHelperMock.operationID = "Abandoned"
		fileProviderConnectorMock.proxy = VaultLockingMock()
		fileProviderConnectorMock.connections.setProxy(maintenanceHelperMock, for: .maintenanceModeHelper)

		await withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			await vaultListViewModel.refreshVaultLockStates()
		}

		XCTAssertFalse(maintenanceHelperMock.isMaintenanceModeEnabled)
		XCTAssertEqual(Set([NSFileProviderDomainIdentifier("vault1"), NSFileProviderDomainIdentifier("vault2")]), Set(fileProviderConnectorMock.connections.openedDomainIdentifiers(for: .maintenanceModeHelper)))
	}

	func testRefreshVaultLockStatesLeavesTheMaintenanceModeOfARunningOperation() async throws {
		let vaultListViewModel = createVaultListViewModel(dbManager: DatabaseManagerMock())
		try vaultListViewModel.refreshItems()
		let maintenanceHelperMock = MaintenanceModeHelperMock()
		fileProviderConnectorMock.proxy = VaultLockingMock()
		fileProviderConnectorMock.connections.setProxy(maintenanceHelperMock, for: .maintenanceModeHelper)

		try await fileProviderConnectorMock.performWithLockedVault(domain: NSFileProviderDomain(vaultUID: "vault1", displayName: "vault1")) {
			await withDependencies {
				$0.fileProviderConnector = fileProviderConnectorMock
			} operation: {
				await vaultListViewModel.refreshVaultLockStates()
			}
			XCTAssert(maintenanceHelperMock.isMaintenanceModeEnabled)
			XCTAssertFalse(maintenanceHelperMock.disableMaintenanceModeCalled)
		}
	}

	func testUnansweredMaintenanceStateDoesNotDelayTheLockState() async throws {
		let vaultListViewModel = createVaultListViewModel(dbManager: DatabaseManagerMock())
		try vaultListViewModel.refreshItems()
		let vault1 = try XCTUnwrap(vaultListViewModel.getVaults().first(where: { $0.vaultUID == "vault1" }))
		let vaultLockingMock = VaultLockingMock()
		vaultLockingMock.unlockedVaults.append(NSFileProviderDomainIdentifier("vault1"))
		let maintenanceHelperMock = MaintenanceModeHelperMock()
		var heldReplies = [(Bool, String?, NSError?) -> Void]()
		let bothStatesRequested = XCTestExpectation(description: "Maintenance states requested")
		bothStatesRequested.expectedFulfillmentCount = 2
		maintenanceHelperMock.getMaintenanceStateClosure = {
			heldReplies.append($0)
			bothStatesRequested.fulfill()
		}
		fileProviderConnectorMock.proxy = vaultLockingMock
		fileProviderConnectorMock.connections.setProxy(maintenanceHelperMock, for: .maintenanceModeHelper)
		let shownAsUnlocked = XCTestExpectation(description: "Vault shown as unlocked")
		var hasRefreshed = false
		let subscriber = vault1.vaultIsUnlocked.$value.filter { $0 }.sink { _ in
			shownAsUnlocked.fulfill()
		}

		let refreshed = XCTestExpectation(description: "Refresh ended")
		withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			_ = Task {
				await vaultListViewModel.refreshVaultLockStates()
				hasRefreshed = true
				refreshed.fulfill()
			}
		}
		await fulfillment(of: [shownAsUnlocked, bothStatesRequested], timeout: 120.0)
		XCTAssertFalse(hasRefreshed, "The held answers must still be outstanding")
		heldReplies.forEach { $0(false, nil, nil) }
		await fulfillment(of: [refreshed], timeout: 120.0)
		subscriber.cancel()
	}

	func testRefreshVaultLockStatesUpdatesRelinkNeed() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		try vaultListViewModel.refreshItems()
		vaultManagerMock.relinkNeeds = ["vault1": .folderNotFound, "vault2": .folderAccessLost]
		fileProviderConnectorMock.proxy = VaultLockingMock()

		await withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			await vaultListViewModel.refreshVaultLockStates()
		}
		let vault1 = try XCTUnwrap(vaultListViewModel.getVaults().first(where: { $0.vaultUID == "vault1" }))
		let vault2 = try XCTUnwrap(vaultListViewModel.getVaults().first(where: { $0.vaultUID == "vault2" }))
		XCTAssertEqual(.folderNotFound, vault1.relinkNeed.value)
		XCTAssertEqual(.folderAccessLost, vault2.relinkNeed.value)

		vaultManagerMock.relinkNeeds["vault1"] = nil
		let relinkNeedCleared = XCTestExpectation()
		let subscriber = vault1.relinkNeed.$value.dropFirst().sink { relinkNeed in
			if relinkNeed == nil {
				relinkNeedCleared.fulfill()
			}
		}
		NotificationCenter.default.post(name: .vaultRelinkDidFinish, object: "vault1")
		await fulfillment(of: [relinkNeedCleared], timeout: 120.0)
		subscriber.cancel()
		XCTAssertEqual(.folderAccessLost, vault2.relinkNeed.value)
	}

	func testRefreshVaultLockStatesReadsSignInRequiredPerAccount() async throws {
		let dbManagerMock = DatabaseManagerMock()
		dbManagerMock.vaults.append(VaultInfo(vaultAccount: VaultAccount(vaultUID: "vault3", delegateAccountUID: "2", vaultPath: CloudPath("/vault3"), vaultName: "vault3"),
		                                      cloudProviderAccount: CloudProviderAccount(accountUID: "2", cloudProviderType: .dropbox),
		                                      vaultListPosition: VaultListPosition(position: 2, vaultUID: "vault3")))
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		try vaultListViewModel.refreshItems()
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "1" }
		fileProviderConnectorMock.proxy = VaultLockingMock()

		await withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			await vaultListViewModel.refreshVaultLockStates()
		}
		let signInRequiredByVaultUID = Dictionary(uniqueKeysWithValues: vaultListViewModel.getVaults().map { ($0.vaultUID, $0.signInRequired.value) })
		XCTAssertEqual(["vault1": true, "vault2": true, "vault3": false], signInRequiredByVaultUID)
		XCTAssertEqual(["1", "1", "2"], signInStatusManagerMock.isSignInRequiredForAccountUIDReceivedInvocations.sorted())

		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { _ in false }
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "1")
		XCTAssert(vaultListViewModel.getVaults().allSatisfy { !$0.signInRequired.value })
	}

	func testAccountAccessWasDeniedWarnsOnEveryVaultOfTheAccount() throws {
		let vaultListViewModel = createVaultListViewModel(dbManager: DatabaseManagerMock())
		try vaultListViewModel.refreshItems()
		signInStatusManagerMock.isSignInRequiredForAccountUIDClosure = { $0 == "1" }

		NotificationCenter.default.post(name: .accountAccessWasDenied, object: "1")

		XCTAssertEqual(["vault1", "vault2"], vaultListViewModel.getVaults().filter { $0.signInRequired.value }.map { $0.vaultUID }.sorted())
	}

	func testRefreshVaultLockStatesReadsCredentialMissingPerVault() async throws {
		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		try vaultListViewModel.refreshItems()
		vaultManagerMock.credentialMissingVaultUIDs = ["vault1", "vault2"]
		fileProviderConnectorMock.proxy = VaultLockingMock()

		await withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			await vaultListViewModel.refreshVaultLockStates()
		}
		XCTAssert(vaultListViewModel.getVaults().allSatisfy { $0.credentialMissing.value })

		vaultManagerMock.credentialMissingVaultUIDs = []
		NotificationCenter.default.post(name: .accountAccessDidRecover, object: "1")
		XCTAssert(vaultListViewModel.getVaults().allSatisfy { !$0.credentialMissing.value })
	}

	func testSettledRecoveryLockShowsOnlyThatVaultLocked() throws {
		let dbManagerMock = DatabaseManagerMock()
		let vaultListViewModel = createVaultListViewModel(dbManager: dbManagerMock)
		try vaultListViewModel.refreshItems()
		let vault1 = try XCTUnwrap(vaultListViewModel.getVaults().first(where: { $0.vaultUID == "vault1" }))
		let vault2 = try XCTUnwrap(vaultListViewModel.getVaults().first(where: { $0.vaultUID == "vault2" }))
		vault1.vaultIsUnlocked.value = true
		vault2.vaultIsUnlocked.value = true

		NotificationCenter.default.post(name: .accountAccessRecoveryVaultLockDidSettle, object: "vault2", userInfo: [AccountAccessRecovery.vaultLockSucceededKey: false])
		XCTAssert(vault2.vaultIsUnlocked.value)

		NotificationCenter.default.post(name: .accountAccessRecoveryVaultLockDidSettle, object: "vault2", userInfo: [AccountAccessRecovery.vaultLockSucceededKey: true])
		XCTAssertFalse(vault2.vaultIsUnlocked.value)
		XCTAssert(vault1.vaultIsUnlocked.value)
	}

	private func createVaultListViewModel(dbManager: DatabaseManager) -> VaultListViewModel {
		return withDependencies {
			$0.fileProviderConnector = FileProviderConnectorMock()
		} operation: {
			VaultListViewModel(dbManager: dbManager, vaultManager: vaultManagerMock, signInStatusManager: signInStatusManagerMock)
		}
	}
}

extension VaultListViewModel {
	func getVaults() -> [VaultInfo] {
		return vaultCellViewModels.map { $0.vault }
	}
}

private class DatabaseManagerMock: DatabaseManager {
	var updatedPositions = [VaultListPosition]()
	var vaults = [VaultInfo(vaultAccount: VaultAccount(vaultUID: "vault1", delegateAccountUID: "1", vaultPath: CloudPath("/vault1"), vaultName: "vault1"),
	                        cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox),
	                        vaultListPosition: VaultListPosition(position: 1, vaultUID: "vault1")),
	              VaultInfo(vaultAccount: VaultAccount(vaultUID: "vault2", delegateAccountUID: "1", vaultPath: CloudPath("/vault1"), vaultName: "vautlt1"),
	                        cloudProviderAccount: CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox),
	                        vaultListPosition: VaultListPosition(position: 0, vaultUID: "vault2"))]

	override func getAllVaults() throws -> [VaultInfo] {
		return vaults
	}

	override func updateVaultListPositions(_ positions: [VaultListPosition]) throws {
		updatedPositions = positions
	}
}

private class VaultAccountManagerMock: VaultAccountManager {
	func updateAccount(_ account: VaultAccount) throws {
		throw MockError.notMocked
	}

	func saveNewAccount(_ account: VaultAccount) throws {
		throw MockError.notMocked
	}

	func getAccount(with vaultUID: String) throws -> VaultAccount {
		throw MockError.notMocked
	}

	func getAllAccounts() throws -> [VaultAccount] {
		throw MockError.notMocked
	}

	var removedVaultUIDs = [String]()

	func removeAccount(with vaultUID: String) throws {
		removedVaultUIDs.append(vaultUID)
	}

	func removeAccounts(with vaultUIDs: [String]) throws {
		removedVaultUIDs.append(contentsOf: vaultUIDs)
	}
}

/// @unchecked Sendable: test double, only touched from the test and from the removal tasks it awaits
private final class VaultDBManagerMock: VaultDBManager, @unchecked Sendable {
	var removedFileProviderDomains = [String]()
	var removalTasks = [Task<Void, Never>]()
	var relinkNeeds = [String: VaultRelinkNeed]()
	var credentialMissingVaultUIDs = Set<String>()

	override func removeVault(withUID vaultUID: String) throws -> Task<Void, Never> {
		let removalTask = try super.removeVault(withUID: vaultUID)
		removalTasks.append(removalTask)
		return removalTask
	}

	override func removeFileProviderDomain(withVaultUID vaultUID: String) async throws {
		removedFileProviderDomains.append(vaultUID)
	}

	override func relinkNeed(forVaultUID vaultUID: String) -> VaultRelinkNeed? {
		return relinkNeeds[vaultUID]
	}

	override func credentialMissing(forVaultUID vaultUID: String) -> Bool {
		return credentialMissingVaultUIDs.contains(vaultUID)
	}
}

class VaultLockingMock: VaultLocking {
	var lockedVaults = [NSFileProviderDomainIdentifier]()
	var unlockedVaults = [NSFileProviderDomainIdentifier]()
	var forceLockVaultReceivedDomainIdentifiers = [NSFileProviderDomainIdentifier]()
	var gracefulLockVaultReceivedDomainIdentifiers = [NSFileProviderDomainIdentifier]()
	var gracefulLockVaultErrors = [NSFileProviderDomainIdentifier: Error]()
	/// A domain listed here never gets a reply, as with a hung service.
	var gracefulLockVaultSilentDomainIdentifiers = Set<NSFileProviderDomainIdentifier>()

	func lockVault(domainIdentifier: NSFileProviderDomainIdentifier) {
		lockedVaults.append(domainIdentifier)
		forceLockVaultReceivedDomainIdentifiers.append(domainIdentifier)
	}

	func gracefulLockVault(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Error?) -> Void) {
		lockedVaults.append(domainIdentifier)
		gracefulLockVaultReceivedDomainIdentifiers.append(domainIdentifier)
		guard !gracefulLockVaultSilentDomainIdentifiers.contains(domainIdentifier) else {
			return
		}
		reply(gracefulLockVaultErrors[domainIdentifier])
	}

	func getIsUnlockedVault(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Bool) -> Void) {
		reply(unlockedVaults.contains(domainIdentifier))
	}

	/// `nil` never replies, as a hung service does.
	var cleanUpMoveLeftoversReturnValue: MoveLeftoverCheckStatus? = .noEntries
	var cleanUpMoveLeftoversReceivedDomainIdentifiers = [NSFileProviderDomainIdentifier]()

	func cleanUpMoveLeftovers(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Int) -> Void) {
		cleanUpMoveLeftoversReceivedDomainIdentifiers.append(domainIdentifier)
		guard let cleanUpMoveLeftoversReturnValue else {
			return
		}
		reply(cleanUpMoveLeftoversReturnValue.rawValue)
	}

	let serviceName = NSFileProviderServiceName("org.cryptomator.ios.vault-locking")

	func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
		throw MockError.notMocked
	}
}

private class VaultPasswordManagerMock: VaultPasswordManager {
	var removedPasswordForVaultUIDs = [String]()

	func setPassword(_ password: String, forVaultUID vaultUID: String) throws {
		throw MockError.notMocked
	}

	func getPassword(forVaultUID vaultUID: String, context: LAContext) throws -> String {
		throw MockError.notMocked
	}

	func removePassword(forVaultUID vaultUID: String) throws {
		removedPasswordForVaultUIDs.append(vaultUID)
	}

	func hasPassword(forVaultUID vaultUID: String) throws -> Bool {
		throw MockError.notMocked
	}
}
