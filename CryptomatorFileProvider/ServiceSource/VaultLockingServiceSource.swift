//
//  VaultLockingServiceSource.swift
//  FileProviderExtension
//
//  Created by Philipp Schmid on 26.07.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import FileProvider
import Foundation

/// @unchecked Sendable: nothing is mutated after init
public class VaultLockingServiceSource: ServiceSource, VaultLocking, @unchecked Sendable {
	private let domain: NSFileProviderDomain?
	private let vaultIsUnlocked: @Sendable (NSFileProviderDomainIdentifier) -> Bool
	private let moveLeftoverLockLookup: @Sendable (String) throws -> VaultMoveLeftoverLock?

	public convenience init(domain: NSFileProviderDomain?) {
		self.init(domain: domain,
		          vaultIsUnlocked: { FileProviderAdapterManager.shared.vaultIsUnlocked(domainIdentifier: $0) },
		          moveLeftoverLockLookup: { try FileProviderAdapterManager.shared.moveLeftoverLock(forVaultUID: $0) })
	}

	init(domain: NSFileProviderDomain?, vaultIsUnlocked: @escaping @Sendable (NSFileProviderDomainIdentifier) -> Bool, moveLeftoverLockLookup: @escaping @Sendable (String) throws -> VaultMoveLeftoverLock?) {
		self.domain = domain
		self.vaultIsUnlocked = vaultIsUnlocked
		self.moveLeftoverLockLookup = moveLeftoverLockLookup
		super.init(serviceName: .vaultLocking, exportedInterface: NSXPCInterface(with: VaultLocking.self))
	}

	// MARK: - VaultLocking

	public func lockVault(domainIdentifier: NSFileProviderDomainIdentifier) {
		FileProviderAdapterManager.shared.forceLockVault(with: domainIdentifier)
		DDLogInfo("Locked vault \(domainIdentifier.rawValue)")
	}

	public func gracefulLockVault(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Error?) -> Void) {
		do {
			try FileProviderAdapterManager.shared.gracefulLockVault(with: domainIdentifier)
			reply(nil)
		} catch {
			reply(XPCErrorHelper.bridgeError(error))
		}
	}

	public func getIsUnlockedVault(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Bool) -> Void) {
		reply(vaultIsUnlocked(domainIdentifier))
	}

	public func cleanUpMoveLeftovers(domainIdentifier: NSFileProviderDomainIdentifier, reply: @escaping (Int) -> Void) {
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		Task {
			await reply(cleanUpMoveLeftovers(domainIdentifier: domainIdentifier).rawValue)
		}
	}

	/// Sends no cloud request for a locked vault, which includes a vault whose unlock duration expired.
	func cleanUpMoveLeftovers(domainIdentifier: NSFileProviderDomainIdentifier) async -> MoveLeftoverCheckStatus {
		guard domainIdentifier == domain?.identifier, vaultIsUnlocked(domainIdentifier) else {
			return .vaultLocked
		}
		let moveLeftoverLock: VaultMoveLeftoverLock?
		do {
			moveLeftoverLock = try moveLeftoverLockLookup(domainIdentifier.rawValue)
		} catch {
			DDLogError("Getting the move leftover lock of vault \(domainIdentifier.rawValue) failed with error: \(error)")
			return .checkFailed
		}
		guard let moveLeftoverLock = moveLeftoverLock else {
			return .noEntries
		}
		guard moveLeftoverLock.hasActiveProvider else {
			return .vaultLocked
		}
		switch await moveLeftoverLock.cleanUp() {
		case .noEntries:
			return .noEntries
		case .entriesRemain:
			return .entriesRemain
		case .failed:
			return .checkFailed
		}
	}
}
