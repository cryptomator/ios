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
	private let moveLeftoverLock: MoveLeftoverLockGeneration?

	init(provider: CloudProvider, itemMetadataManager: ItemMetadataManager, moveLeftoverLock: MoveLeftoverLockGeneration?) {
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
			if let moveLeftoverLock = moveLeftoverLock {
				try await moveLeftoverLock.lock.withFolderMutation(token: moveLeftoverLock.token, refusal: .folderDeletionLocked(name: itemMetadata.name)) { _ in
					try await deleteFolderConfirmingAbsence(itemMetadata, at: cloudPath)
				}
			} else {
				try await deleteFolderConfirmingAbsence(itemMetadata, at: cloudPath)
			}
		default:
			throw FileProviderAdapterError.unsupportedItemType
		}
	}

	/// `itemNotFound` counts as deleted, because the folder can be gone already: the cloud never created a folder whose creation failed, and the cleanup that runs before a delete in a locked vault can remove its reference. A metadata read has to confirm it, because `deleteFolder` also throws `itemNotFound` for a folder that exists but can't be listed.
	private func deleteFolderConfirmingAbsence(_ itemMetadata: ItemMetadata, at cloudPath: CloudPath) async throws {
		do {
			try await provider.deleteFolder(at: cloudPath)
		} catch CloudProviderError.itemNotFound {
			do {
				_ = try await provider.fetchItemMetadata(at: cloudPath)
			} catch CloudProviderError.itemNotFound {
				DDLogInfo("Deleted folder \(itemMetadata.id ?? -1) was already gone in the cloud")
				return
			}
			throw CloudProviderError.itemNotFound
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
