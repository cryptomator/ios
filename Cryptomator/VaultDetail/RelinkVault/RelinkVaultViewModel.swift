//
//  RelinkVaultViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation

extension Notification.Name {
	/// The notification's object is the UID of the relinked vault.
	static let vaultRelinkDidFinish = Notification.Name("VaultRelinkDidFinish")
}

enum RelinkVaultViewModelError: LocalizedError {
	case differentVault

	var errorDescription: String? {
		switch self {
		case .differentVault:
			return LocalizedString.getValue("relinkVault.error.differentVault")
		}
	}
}

/**
 The checks only read, thus a refused folder never locks the vault or changes stored state.
 */
protocol RelinkVaultViewModelProtocol {
	func checkLocalFolder(at rootURL: URL) async throws -> VaultRelinkTarget
	func checkCloudFolder(at vaultPath: CloudPath, provider: CloudProvider) async throws -> VaultRelinkTarget
	func relinkLocalVault(to rootURL: URL, validated: VaultRelinkTarget) async throws
	func relinkCloudVault(to vaultPath: CloudPath, validated: VaultRelinkTarget) async throws
}

class RelinkVaultViewModel: RelinkVaultViewModelProtocol {
	private let vaultInfo: VaultInfo
	private let vaultManager: VaultManager
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	init(vaultInfo: VaultInfo, vaultManager: VaultManager = VaultDBManager.shared) {
		self.vaultInfo = vaultInfo
		self.vaultManager = vaultManager
	}

	func checkLocalFolder(at rootURL: URL) async throws -> VaultRelinkTarget {
		let stopAccess = rootURL.startAccessingSecurityScopedResource()
		defer {
			if stopAccess {
				rootURL.stopAccessingSecurityScopedResource()
			}
		}
		let provider = try LocalFileSystemProvider(rootURL: rootURL)
		let itemList = try await LocalizedCloudProviderDecorator(delegate: provider).fetchItemListExhaustively(forFolderAt: CloudPath("/"))
		guard VaultDetector.getVaultItem(items: itemList.items, parentCloudPath: CloudPath("/")) != nil else {
			throw OpenExistingLocalVaultViewModelError.noVaultFound
		}
		let target = try await vaultManager.checkRelinkTarget(forVaultUID: vaultInfo.vaultUID, provider: provider, vaultPath: CloudPath("/"), localRootURL: rootURL)
		return try refuseMismatch(target)
	}

	func checkCloudFolder(at vaultPath: CloudPath, provider: CloudProvider) async throws -> VaultRelinkTarget {
		let target = try await vaultManager.checkRelinkTarget(forVaultUID: vaultInfo.vaultUID, provider: provider, vaultPath: vaultPath, localRootURL: nil)
		return try refuseMismatch(target)
	}

	func relinkLocalVault(to rootURL: URL, validated: VaultRelinkTarget) async throws {
		try await relinkExclusively {
			try await self.vaultManager.relinkLocalVault(account: self.vaultInfo.vaultAccount, rootURL: rootURL, validated: validated)
		}
	}

	func relinkCloudVault(to vaultPath: CloudPath, validated: VaultRelinkTarget) async throws {
		try await relinkExclusively {
			try await self.vaultManager.relinkCloudVault(account: self.vaultInfo.vaultAccount, to: vaultPath, validated: validated)
		}
	}

	private func refuseMismatch(_ target: VaultRelinkTarget) throws -> VaultRelinkTarget {
		guard target.match != .mismatch else {
			throw RelinkVaultViewModelError.differentVault
		}
		return target
	}

	private func relinkExclusively(_ relink: @escaping @MainActor @Sendable () async throws -> Void) async throws {
		let domain = NSFileProviderDomain(vaultUID: vaultInfo.vaultUID, displayName: vaultInfo.vaultName)
		let xpc: XPC<MaintenanceModeHelper> = try await fileProviderConnector.getXPC(serviceName: .maintenanceModeHelper, domain: domain)
		defer {
			fileProviderConnector.invalidateXPC(xpc)
		}
		try await xpc.proxy.executeExclusiveOperation { @MainActor in
			try await self.lockVault(domain: domain)
			try await relink()
		}
		NotificationCenter.default.post(name: .vaultRelinkDidFinish, object: vaultInfo.vaultUID)
	}

	private func lockVault(domain: NSFileProviderDomain) async throws {
		let xpc: XPC<VaultLocking> = try await fileProviderConnector.getXPC(serviceName: .vaultLocking, domain: domain)
		xpc.proxy.lockVault(domainIdentifier: domain.identifier)
		fileProviderConnector.invalidateXPC(xpc)
	}
}
