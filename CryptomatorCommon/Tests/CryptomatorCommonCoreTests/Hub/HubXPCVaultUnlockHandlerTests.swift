//
//  HubXPCVaultUnlockHandlerTests.swift
//  CryptomatorCommonCoreTests
//
//  Created by Tobias Hagemann on 09.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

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
		let vaultUnlocking = VaultUnlockingStub()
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
}

private final class VaultUnlockingStub: NSObject, VaultUnlocking {
	let serviceName = NSFileProviderServiceName.vaultUnlocking
	var unlockVaultRawKeyCallsCount = 0
	var unlockVaultRawKeyClosure: (() -> Void)?

	func unlockVault(kek: [UInt8], reply: @escaping (NSError?) -> Void) {
		reply(nil)
	}

	func startBiometricalUnlock() {}

	func endBiometricalUnlock() {}

	func unlockVault(rawKey: [UInt8], reply: @escaping (NSError?) -> Void) {
		unlockVaultRawKeyCallsCount += 1
		unlockVaultRawKeyClosure?()
		reply(nil)
	}

	func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
		throw NSError(domain: "VaultUnlockingStub", code: -1)
	}
}
