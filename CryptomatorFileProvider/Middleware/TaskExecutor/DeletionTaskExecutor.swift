//
//  DeletionTaskExecutor.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import Foundation

class DeletionTaskExecutor: WorkflowMiddleware {
	private var next: AnyWorkflowMiddleware<Void>?
	private let provider: CloudProvider
	private let itemMetadataManager: ItemMetadataManager
	private let moveLeftoverLock: VaultMoveLeftoverLock?

	init(provider: CloudProvider, itemMetadataManager: ItemMetadataManager, moveLeftoverLock: VaultMoveLeftoverLock?) {
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.moveLeftoverLock = moveLeftoverLock
	}

	func execute(task: CloudTask) async throws {
		let itemMetadata = task.itemMetadata
		do {
			try await deleteItemInCloud(itemMetadata, at: task.cloudPath)
		} catch CloudProviderError.itemNotFound where itemMetadata.type == .file {
			// Only for a file: a vault provider also throws it for a folder that exists but can't be listed.
			DDLogInfo("Deleted item \(itemMetadata.id ?? -1) was already gone in the cloud")
		}
		try itemMetadataManager.removeItemMetadata(with: itemMetadata.id!)
	}

	private func deleteItemInCloud(_ itemMetadata: ItemMetadata, at cloudPath: CloudPath) async throws {
		switch itemMetadata.type {
		case .file:
			try await provider.deleteFile(at: cloudPath)
		case .folder:
			if moveLeftoverLock?.isLocked() == true {
				throw MoveLeftoverLockError.folderDeletionLocked(name: itemMetadata.name)
			}
			try await provider.deleteFolder(at: cloudPath)
		default:
			throw FileProviderAdapterError.unsupportedItemType
		}
	}

	func setNext(_ next: AnyWorkflowMiddleware<Void>) {
		self.next = next
	}

	func getNext() throws -> AnyWorkflowMiddleware<Void> {
		guard let nextMiddleware = next else {
			throw WorkflowMiddlewareError.missingMiddleware
		}
		return nextMiddleware
	}
}
