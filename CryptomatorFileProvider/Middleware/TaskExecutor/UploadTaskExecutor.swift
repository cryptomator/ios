//
//  UploadTaskExecutor.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation

class UploadTaskExecutor: WorkflowMiddleware {
	private var next: AnyWorkflowMiddleware<FileProviderItem>?

	func setNext(_ next: AnyWorkflowMiddleware<FileProviderItem>) {
		self.next = next
	}

	func getNext() throws -> AnyWorkflowMiddleware<FileProviderItem> {
		guard let nextMiddleware = next else {
			throw WorkflowMiddlewareError.missingMiddleware
		}
		return nextMiddleware
	}

	let provider: CloudProvider
	let cachedFileManager: CachedFileManager
	let itemMetadataManager: ItemMetadataManager
	let uploadTaskManager: UploadTaskManager
	let domainIdentifier: NSFileProviderDomainIdentifier
	let progressManager: ProgressManagerType
	private let limiter: ConcurrencyLimiter
	@Dependency(\.permissionProvider) private var permissionProvider

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     cachedFileManager: CachedFileManager,
	     itemMetadataManager: ItemMetadataManager,
	     uploadTaskManager: UploadTaskManager,
	     limiter: ConcurrencyLimiter,
	     progressManager: ProgressManagerType = InMemoryProgressManager.shared) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.cachedFileManager = cachedFileManager
		self.itemMetadataManager = itemMetadataManager
		self.uploadTaskManager = uploadTaskManager
		self.limiter = limiter
		self.progressManager = progressManager
	}

	/**
	 Uploads the item's cached file as the attempt that is current once the upload holds its permit.

	 A save that registers during the upload keeps its record, its cached file and its status, whatever this upload's outcome.

	 Sends nothing when there is nothing to claim, and returns the item as its row stands.
	 */
	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let uploadTask = task as? UploadTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		let itemID = uploadTask.taskRecord.correspondingItem
		let progress = Progress(totalUnitCount: 1)
		progressManager.saveProgress(progress, for: NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: itemID))
		// A failure before the claim belongs to the attempt that this upload was scheduled for.
		var taskRecord = uploadTask.taskRecord
		var upload: FinishedTransfer?
		do {
			upload = try await limiter.withPermit { () -> FinishedTransfer? in
				guard let claim = try self.uploadTaskManager.claimUpload(for: uploadTask.taskRecord) else {
					return nil
				}
				taskRecord = claim.taskRecord
				return try await self.transfer(claim, for: uploadTask, progress: progress)
			}
			if let upload = upload {
				return try makeItem(for: uploadTaskManager.finishUpload(of: taskRecord, cloudItemMetadata: upload.cloudItemMetadata, uploadedSize: upload.uploadedSize))
			}
		} catch {
			return try recordFailure(error, of: taskRecord, cloudItemMetadata: upload?.cloudItemMetadata)
		}
		DDLogInfo("Upload of item \(itemID) had nothing to send")
		// The upload progress alert waits for the saved progress to finish.
		progress.completedUnitCount = progress.totalUnitCount
		return try makeItem(for: itemMetadataManager.getCachedMetadata(for: itemID))
	}

	private struct FinishedTransfer {
		let cloudItemMetadata: CloudItemMetadata
		let uploadedSize: Int?
	}

	/// Reads the file's size only now, because the file can change while the upload waits for its permit. The claimed row tells whether an earlier upload of the item created the cloud file meanwhile.
	private func transfer(_ claim: RegisteredUpload, for uploadTask: UploadTask, progress: Progress) async throws -> FinishedTransfer {
		guard let localURL = try cachedFileManager.getLocalCachedFileInfo(for: claim.itemMetadata)?.localURL else {
			throw NSFileProviderError(.noSuchItem)
		}
		let uploadedSize: Int?
		do {
			let attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
			uploadedSize = attributes[FileAttributeKey.size] as? Int
		} catch CocoaError.fileReadNoSuchFile {
			throw NSFileProviderError(.noSuchItem)
		}
		let cloudItemMetadata = try await provider.uploadFile(from: localURL,
		                                                      to: uploadTask.cloudPath,
		                                                      replaceExisting: !claim.itemMetadata.isPlaceholderItem,
		                                                      progress: progress,
		                                                      onTaskCreation: uploadTask.onURLSessionTaskCreation)
		if uploadedSize != cloudItemMetadata.size {
			// Some cloud providers (including WebDAV) cannot guarantee that the metadata belongs to the uploaded version.
			DDLogInfo("Upload of item \(uploadTask.taskRecord.correspondingItem) received metadata of a different size: localSize = \(uploadedSize ?? -1); cloudItemSize = \(cloudItemMetadata.size ?? -1)")
		}
		return FinishedTransfer(cloudItemMetadata: cloudItemMetadata, uploadedSize: uploadedSize)
	}

	/// - Parameter cloudItemMetadata: The metadata of the uploaded file when only the bookkeeping after the transfer failed.
	private func recordFailure(_ error: Error, of taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata?) throws -> FileProviderItem {
		var convertedError = error.toPresentableError()
		if convertedError.isTransientConnectivityError {
			convertedError = NSFileProviderError(.serverUnreachable)
		}
		return try makeItem(for: uploadTaskManager.recordFailure(of: taskRecord, error: convertedError as NSError, cloudItemMetadata: cloudItemMetadata))
	}

	/// - Parameter itemMetadata: The item's current row, or `nil` when the item is gone.
	private func makeItem(for itemMetadata: ItemMetadata?) throws -> FileProviderItem {
		guard let itemMetadata = itemMetadata else {
			throw NSFileProviderError(.noSuchItem)
		}
		return FileProviderItem.item(from: itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
	}
}
