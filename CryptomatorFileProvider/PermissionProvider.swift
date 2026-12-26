//
//  PermissionProvider.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.09.23.
//  Copyright © 2023 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation
import os

public protocol PermissionProvider: Sendable {
	/**
	 Returns the permission for a given `item` at a given `domain`.

	 The following restrictions can apply to any item:
	 - in case of an upload error it's only allowed to read and delete the item, even in a free version. The same goes for a folder that is gone from the cloud.
	 - in case of a free version only reading is allowed, except if the vault belongs to Cryptomator Hub and it has an active subscription state.

	 The following capabilities hold for folders:
	 - reading
	 - adding sub items
	 - content enumerating
	 - deleting
	 - renaming
	 - reparenting

	 - Note: In case of a running upload, i.e. a creation of the folder in the cloud, renaming and reparenting are not allowed.

	 The following capabilities hold for files:
	 - reading
	 - writing
	 - deleting
	 - renaming
	 - reparenting
	 - Note: While a file's upload runs, it can only be read and deleted, so that nothing else modifies it. A deletion waits for the upload to finish.

	 */
	func getPermissions(for item: ItemMetadata, at domain: NSFileProviderDomainIdentifier) -> NSFileProviderItemCapabilities

	func getPermissionsForRootItem(at domain: NSFileProviderDomainIdentifier?) -> NSFileProviderItemCapabilities

	/// Call whenever the vault is asked to unlock, because the Hub subscription state that grants write access is written right before a Hub unlock reaches the File Provider.
	func invalidateCachedPermissions(at domain: NSFileProviderDomainIdentifier)
}

private enum PermissionProviderKey: DependencyKey {
	static let liveValue: PermissionProvider = PermissionProviderImpl()
	#if DEBUG
	static let testValue: PermissionProvider = UnimplementedPermissionProvider()
	#endif
}

extension DependencyValues {
	var permissionProvider: PermissionProvider {
		get { self[PermissionProviderKey.self] }
		set { self[PermissionProviderKey.self] = newValue }
	}
}

struct PermissionProviderImpl: PermissionProvider {
	private static let folderCapabilities: NSFileProviderItemCapabilities = [.allowsAddingSubItems, .allowsContentEnumerating, .allowsReading, .allowsDeleting, .allowsRenaming, .allowsReparenting]

	@Dependency(\.fullVersionChecker) private var fullVersionChecker
	@Dependency(\.hubRepository) private var hubRepository
	private let hubWriteAccessCache = OSAllocatedUnfairLock(initialState: HubWriteAccessCache())

	func getPermissions(for item: ItemMetadata, at domain: NSFileProviderDomainIdentifier) -> NSFileProviderItemCapabilities {
		if item.statusCode == .uploadError || item.isGoneFromTheCloud {
			// Reading stays allowed, because after a failed upload the local copy can be all the user has left. For a folder it
			// also allows enumerating, since `.allowsContentEnumerating` is the same bit as `.allowsReading`.
			return [.allowsReading, .allowsDeleting]
		}

		guard hasWriteAccess(at: domain) else {
			return FileProviderItem.readOnlyCapabilities
		}
		if item.type == .folder {
			if item.statusCode == .isUploading {
				// The collision handler can still rename the folder. That would overwrite a rename made here, and a move admitted
				// before it would keep the old source path, which another item holds in the cloud. Adding sub items stays allowed,
				// because that is how the Files app copies a folder tree into the vault.
				// Deleting stays allowed, so a folder whose creation never completes can still be removed by the user.
				return Self.folderCapabilities.subtracting([.allowsRenaming, .allowsReparenting])
			}
			return Self.folderCapabilities
		}
		if item.statusCode == .isUploading {
			return [.allowsReading, .allowsDeleting]
		}
		return [.allowsWriting, .allowsReading, .allowsDeleting, .allowsRenaming, .allowsReparenting]
	}

	func getPermissionsForRootItem(at domain: NSFileProviderDomainIdentifier?) -> NSFileProviderItemCapabilities {
		return hasWriteAccess(at: domain) ? Self.folderCapabilities : FileProviderItem.readOnlyCapabilities
	}

	func invalidateCachedPermissions(at domain: NSFileProviderDomainIdentifier) {
		hubWriteAccessCache.withLock { cache in
			cache.hasWriteAccess[domain.rawValue] = nil
			cache.generations[domain.rawValue, default: 0] += 1
		}
	}

	private func hasWriteAccess(at domain: NSFileProviderDomainIdentifier?) -> Bool {
		if fullVersionChecker.isFullVersion {
			return true
		}
		guard let vaultID = domain?.rawValue else {
			return false
		}
		let (cachedWriteAccess, generation) = hubWriteAccessCache.withLock { cache in
			(cache.hasWriteAccess[vaultID], cache.generations[vaultID, default: 0])
		}
		if let cachedWriteAccess {
			return cachedWriteAccess
		}
		do {
			let hasWriteAccess = try hubRepository.getHubVault(vaultID: vaultID)?.subscriptionState == .active
			// A read that started before an invalidation may have seen the previous subscription state.
			hubWriteAccessCache.withLock { cache in
				if cache.generations[vaultID, default: 0] == generation {
					cache.hasWriteAccess[vaultID] = hasWriteAccess
				}
			}
			return hasWriteAccess
		} catch {
			DDLogError("Retrieving a possible hub vault with id \(vaultID) failed with error: \(error)")
			return false
		}
	}
}

private struct HubWriteAccessCache {
	var hasWriteAccess = [String: Bool]()
	var generations = [String: Int]()
}

#if DEBUG
struct UnimplementedPermissionProvider: PermissionProvider {
	func getPermissions(for item: ItemMetadata, at domain: NSFileProviderDomainIdentifier) -> NSFileProviderItemCapabilities {
		unimplemented("\(Self.self).getPermissions", placeholder: .allowsReading)
	}

	func getPermissionsForRootItem(at domain: NSFileProviderDomainIdentifier?) -> NSFileProviderItemCapabilities {
		unimplemented("\(Self.self).getPermissionsForRootItem", placeholder: .allowsReading)
	}

	func invalidateCachedPermissions(at domain: NSFileProviderDomainIdentifier) {
		unimplemented("\(Self.self).invalidateCachedPermissions", placeholder: ())
	}
}
#endif
