//
//  VaultUnlockingServiceSource.swift
//  FileProviderExtension
//
//  Created by Philipp Schmid on 02.07.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import FileProvider
import Foundation

/// @unchecked Sendable: nothing is mutated after init
public class VaultUnlockingServiceSource: ServiceSource, VaultUnlocking, @unchecked Sendable {
	private let domain: NSFileProviderDomain
	private let notificator: FileProviderNotificatorType?
	private let dbPath: URL?
	private let localURLProvider: LocalURLProviderType
	private var vaultUID: String {
		return domain.identifier.rawValue
	}

	private let taskRegistrator: SessionTaskRegistrator

	public init(domain: NSFileProviderDomain, notificator: FileProviderNotificatorType?, dbPath: URL?, delegate: LocalURLProviderType, taskRegistrator: SessionTaskRegistrator) {
		self.domain = domain
		self.notificator = notificator
		self.dbPath = dbPath
		self.localURLProvider = delegate
		self.taskRegistrator = taskRegistrator
		super.init(serviceName: .vaultUnlocking, exportedInterface: NSXPCInterface(with: VaultUnlocking.self))
	}

	// MARK: - VaultUnlocking

	public func unlockVault(kek: [UInt8], reply: @escaping (NSError?) -> Void) {
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		let vaultUID = vaultUID
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
			guard let notificator = self.notificator else {
				DDLogError("Unlocking vault failed, unable to find FileProviderDomain")
				reply(XPCErrorHelper.bridgeError(VaultManagerError.fileProviderDomainNotFound))
				return
			}
			do {
				try FileProviderAdapterManager.shared.unlockVault(with: self.domain.identifier, kek: kek, dbPath: self.dbPath, delegate: self.localURLProvider, notificator: notificator, taskRegistrator: self.taskRegistrator)
				FileProviderAdapterManager.shared.unlockMonitor.unlockSucceeded(forVaultUID: vaultUID)
				DDLogInfo("Unlocked vault \"\(self.domain.displayName)\" (\(self.domain.identifier.rawValue))")
				reply(nil)
			} catch {
				FileProviderAdapterManager.shared.unlockMonitor.unlockFailed(forVaultUID: vaultUID, error: error)
				DDLogError("Unlocking vault \"\(self.domain.displayName)\" (\(self.domain.identifier.rawValue)) failed with error: \(error)")
				reply(XPCErrorHelper.bridgeError(error))
			}
		}
	}

	public func startBiometricalUnlock() {
		DDLogInfo("startBiometricalUnlock called for \(vaultUID)")
		FileProviderAdapterManager.shared.unlockMonitor.startBiometricalUnlock(forVaultUID: vaultUID)
	}

	public func endBiometricalUnlock() {
		DDLogInfo("endBiometricalUnlock called for \(vaultUID)")
		FileProviderAdapterManager.shared.unlockMonitor.endBiometricalUnlock(forVaultUID: vaultUID)
	}

	public func unlockVault(rawKey: [UInt8], reply: @escaping (NSError?) -> Void) {
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		let vaultUID = vaultUID
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
			guard let notificator = self.notificator else {
				DDLogError("Unlocking vault failed, unable to find FileProviderDomain")
				reply(XPCErrorHelper.bridgeError(VaultManagerError.fileProviderDomainNotFound))
				return
			}
			do {
				try FileProviderAdapterManager.shared.unlockVault(with: self.domain.identifier, rawKey: rawKey, dbPath: self.dbPath, delegate: self.localURLProvider, notificator: notificator, taskRegistrator: self.taskRegistrator)
				FileProviderAdapterManager.shared.unlockMonitor.unlockSucceeded(forVaultUID: vaultUID)
				DDLogInfo("Unlocked vault \"\(self.domain.displayName)\" (\(self.domain.identifier.rawValue))")
				reply(nil)
			} catch {
				FileProviderAdapterManager.shared.unlockMonitor.unlockFailed(forVaultUID: vaultUID, error: error)
				DDLogError("Unlocking vault \"\(self.domain.displayName)\" (\(self.domain.identifier.rawValue)) failed with error: \(error)")
				reply(XPCErrorHelper.bridgeError(error))
			}
		}
	}
}
