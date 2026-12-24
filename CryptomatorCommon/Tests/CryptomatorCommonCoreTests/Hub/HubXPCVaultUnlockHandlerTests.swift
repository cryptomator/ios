//
//  HubXPCVaultUnlockHandlerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 09.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import JOSESwift
import XCTest
@testable import CryptomatorCommonCore

@MainActor
final class HubXPCVaultUnlockHandlerTests: XCTestCase {
	private let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("vault-123456789"), displayName: "Vault", pathRelativeToDocumentStorage: "vault-123456789")

	func testSavesSubscriptionStateBeforeUnlockingVault() async throws {
		let hubRepositoryMock = HubRepositoryMock()
		let vaultUnlocking = VaultUnlockingMock()
		vaultUnlocking.unlockVaultRawKeyClosure = {
			XCTAssertEqual([HubVault(vaultUID: "vault-123456789", subscriptionState: .active)], hubRepositoryMock.saveReceivedInvocations)
		}
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.getXPCServiceNameDomainClosure = { _, _ in vaultUnlocking }
		let delegateMock = HubVaultUnlockHandlerDelegateMock()
		let unlockHandler = withDependencies {
			$0.hubRepository = hubRepositoryMock
		} operation: {
			HubXPCVaultUnlockHandler(fileProviderConnector: fileProviderConnectorMock, domain: domain, delegate: delegateMock)
		}

		let jwe = try JWE(compactSerialization: HubTestFixtures.unlockResponseVaultKey)
		try await unlockHandler.didSuccessfullyRemoteUnlock(.init(jwe: jwe, privateKey: .init(pemRepresentation: HubTestFixtures.unlockResponsePrivateKey), subscriptionState: .active))

		XCTAssertEqual(1, vaultUnlocking.unlockVaultRawKeyCallsCount)
		XCTAssertEqual(1, delegateMock.successfullyProcessedUnlockedVaultCallsCount)
		XCTAssertFalse(delegateMock.failedToProcessUnlockedVaultErrorCalled)
	}

	func testRefusedUnlockIsReportedToTheOwnerOfTheLogin() async throws {
		let vaultUnlocking = VaultUnlockingMock()
		vaultUnlocking.unlockVaultRawKeyError = XPCErrorHelper.bridgeError(MaintenanceModeError.operationRunning)
		let fileProviderConnectorMock = FileProviderConnectorMock()
		fileProviderConnectorMock.getXPCServiceNameDomainClosure = { _, _ in vaultUnlocking }
		var reportedErrors = [Error]()
		let coordinator = try HubXPCLoginCoordinator(navigationController: UINavigationController(),
		                                             domain: domain,
		                                             vaultConfig: UnverifiedVaultConfig(token: Data(HubTestFixtures.vaultConfigToken.utf8)),
		                                             onUnlocked: { XCTFail("Reported a refused unlock as successful") },
		                                             onUnlockFailed: { reportedErrors.append($0) },
		                                             onErrorAlertDismissed: { XCTFail("Ended the login without showing the reason") })
		let unlockHandler = withDependencies {
			$0.hubRepository = HubRepositoryMock()
		} operation: {
			HubXPCVaultUnlockHandler(fileProviderConnector: fileProviderConnectorMock, domain: domain, delegate: coordinator)
		}

		let jwe = try JWE(compactSerialization: HubTestFixtures.unlockResponseVaultKey)
		try await unlockHandler.didSuccessfullyRemoteUnlock(.init(jwe: jwe, privateKey: .init(pemRepresentation: HubTestFixtures.unlockResponsePrivateKey), subscriptionState: .active))

		XCTAssertEqual([true], reportedErrors.map(\.isOperationRunningError))
	}
}
