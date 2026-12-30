//
//  VaultUnlockingMock.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 21.04.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import FileProvider
import Foundation

final class VaultUnlockingMock: NSObject, VaultUnlocking {
	var unlockVaultKekCallsCount = 0
	var unlockVaultRawKeyCallsCount = 0
	var unlockVaultRawKeyClosure: (() -> Void)?
	var unlockVaultRawKeyError: NSError?

	let serviceName = NSFileProviderServiceName.vaultUnlocking

	func unlockVault(kek _: [UInt8], reply: @escaping (NSError?) -> Void) {
		unlockVaultKekCallsCount += 1
		reply(nil)
	}

	func unlockVault(rawKey _: [UInt8], reply: @escaping (NSError?) -> Void) {
		unlockVaultRawKeyCallsCount += 1
		unlockVaultRawKeyClosure?()
		reply(unlockVaultRawKeyError)
	}

	func startBiometricalUnlock() {}

	func endBiometricalUnlock() {}

	func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
		throw NSError(domain: "MockError", code: -100)
	}
}
#endif
