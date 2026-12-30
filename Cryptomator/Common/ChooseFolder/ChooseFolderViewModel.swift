//
//  ChooseFolderViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 25.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

protocol ChooseFolderViewModelProtocol: AnyObject {
	var canCreateFolder: Bool { get }
	var cloudPath: CloudPath { get }
	var foundMasterkey: Bool { get }
	/// Whether the server refused the top level of the share. Folders below it can still be open to the user.
	var isTopLevelOffLimits: Bool { get }
	/// `false` if the path leads to no folder, as after a typo, or if the top level is off limits.
	var isFolderUsable: Bool { get }
	var headerTitle: String { get }
	var items: [CloudItemMetadata] { get }
	func startListenForChanges(onError: @escaping (Error) -> Void, onChange: @escaping () -> Void, onVaultDetection: @escaping (VaultDetailItem) -> Void)
	func refreshItems()
	func addItem(_ item: CloudItemMetadata)
}

extension ChooseFolderViewModelProtocol {
	var isTopLevelOffLimits: Bool {
		return false
	}

	var isFolderUsable: Bool {
		return true
	}
}

class ChooseFolderViewModel: ChooseFolderViewModelProtocol {
	var canCreateFolder: Bool
	var cloudPath: CloudPath
	var items = [CloudItemMetadata]()
	var foundMasterkey = false
	private(set) var isTopLevelOffLimits = false
	private var isFolderMissing = false
	var isFolderUsable: Bool {
		return !isTopLevelOffLimits && !isFolderMissing
	}

	var headerTitle: String {
		return cloudPath.path
	}

	private let provider: CloudProvider
	private let accountUID: String
	private let signInStatusManager: CloudAccountSignInStatusManager
	private var errorListener: ((Error) -> Void)?
	private var changeListener: (() -> Void)?
	private var vaultListener: ((VaultDetailItem) -> Void)?

	init(canCreateFolder: Bool, cloudPath: CloudPath, provider: CloudProvider, accountUID: String, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager()) {
		self.canCreateFolder = canCreateFolder
		self.cloudPath = cloudPath
		self.provider = LocalizedCloudProviderDecorator(delegate: provider)
		self.accountUID = accountUID
		self.signInStatusManager = signInStatusManager
	}

	func startListenForChanges(onError: @escaping (Error) -> Void, onChange: @escaping () -> Void, onVaultDetection: @escaping (VaultDetailItem) -> Void) {
		errorListener = onError
		changeListener = onChange
		vaultListener = onVaultDetection
		refreshItems()
	}

	func refreshItems() {
		Task {
			do {
				let itemList = try await provider.fetchItemListExhaustively(forFolderAt: cloudPath)
				isTopLevelOffLimits = false
				isFolderMissing = false
				if let vaultItem = VaultDetector.getVaultItem(items: itemList.items, parentCloudPath: cloudPath) {
					foundMasterkey = true
					vaultListener?(vaultItem)
				} else {
					foundMasterkey = false
					items = itemList.items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
					changeListener?()
				}
			} catch where error.isShareAccessDeniedError && cloudPath == CloudPath("/") {
				DDLogInfo("The top level of the share is off limits")
				isTopLevelOffLimits = true
				changeListener?()
			} catch {
				if error.isServerKeyChangedError {
					signInStatusManager.markServerKeyChanged(forAccountUID: accountUID)
					NotificationCenter.default.post(name: .accountAccessWasDenied, object: accountUID)
				} else if error.isItemNotFoundError || error.isItemTypeMismatchError {
					isFolderMissing = true
					changeListener?()
				}
				errorListener?(error)
			}
		}
	}

	func addItem(_ item: CloudItemMetadata) {
		items.append(item)
		items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
		changeListener?()
	}
}
