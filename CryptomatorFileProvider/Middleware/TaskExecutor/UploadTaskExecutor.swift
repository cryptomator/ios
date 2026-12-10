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

	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let uploadTask = task as? UploadTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		do {
			return try await upload(uploadTask)
		} catch {
			return try handleUploadError(error, taskItemMetadata: task.itemMetadata)
		}
	}

	private func upload(_ uploadTask: UploadTask) async throws -> FileProviderItem {
		let itemMetadata = uploadTask.itemMetadata
		let localCachedFile = try cachedFileManager.getLocalCachedFileInfo(for: itemMetadata)
		guard let localURL = localCachedFile?.localURL else {
			throw NSFileProviderError(.noSuchItem)
		}

		let progress = Progress(totalUnitCount: 1)
		if let itemID = itemMetadata.id {
			progressManager.saveProgress(progress, for: NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: itemID))
		}
		let (cloudItemMetadata, localFileSize) = try await limiter.withPermit {
			try self.clearEarlierUploadError(of: itemMetadata)
			let localFileSize: Int?
			do {
				let attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
				localFileSize = attributes[FileAttributeKey.size] as? Int
			} catch CocoaError.fileReadNoSuchFile {
				throw NSFileProviderError(.noSuchItem)
			}
			let replaceExisting = try self.mayReplaceExisting(itemMetadata)
			let cloudItemMetadata = try await provider.uploadFile(from: localURL,
			                                                      to: uploadTask.cloudPath,
			                                                      replaceExisting: replaceExisting,
			                                                      progress: progress,
			                                                      onTaskCreation: uploadTask.onURLSessionTaskCreation)
			return (cloudItemMetadata, localFileSize)
		}
		return try uploadPostProcessing(taskItemMetadata: itemMetadata, cloudItemMetadata: cloudItemMetadata, localURL: localURL, localFileSizeBeforeUpload: localFileSize)
	}

	/// Runs once the upload holds its permit, right before it reads the file. It sends the bytes the file holds then, which include those of any save that failed earlier, so an error recorded until then no longer applies. The status goes back to uploading as well, because readers take it to mirror the record: a listing treats a placeholder with an upload-error status as a failed creation and would give the cloud item this upload creates a second row.
	private func clearEarlierUploadError(of itemMetadata: ItemMetadata) throws {
		if try uploadTaskManager.getTaskRecord(for: itemMetadata)?.failedWithError != nil {
			_ = try uploadTaskManager.createNewTaskRecord(for: itemMetadata)
			try itemMetadataManager.setStatusCode(to: .isUploading, forItemWithID: itemMetadata.id!)
		}
	}

	/// Reads the row as it stands once the upload holds its permit, because an earlier upload of the item that finished meanwhile cleared the placeholder flag after the task's copy was taken. Falls back to that copy when the row is gone.
	private func mayReplaceExisting(_ itemMetadata: ItemMetadata) throws -> Bool {
		let currentMetadata = try itemMetadataManager.getCachedMetadata(for: itemMetadata.id!) ?? itemMetadata
		return !currentMetadata.isPlaceholderItem
	}

	/**
	 Post-process the upload.

	 Since some cloud providers (including WebDAV) cannot guarantee that the `CloudItemMetadata` supplied is the metadata of the uploaded version of the file, we must use the file size as a heuristic to verify this.

	 Otherwise, the user will be delivered an outdated file from the local cache even though there is a newer version in the cloud.

	 - Precondition: The passed `taskItemMetadata` has already been stored in the database, i.e. it has an `id`.
	 - Postcondition: `itemMetadata.isPlaceholderItem == false`.
	 - Postcondition: When the task record carries an error, a save registered during the upload failed. The record and the cached file stay, and the item is reported as `.uploadError` with that error, so Retry uploads the newer bytes. The postconditions below do not apply then.
	 - Postcondition: `itemMetadata.statusCode == .isUploaded`.
	 - Postcondition: The task record of the upload was removed.
	 - Postcondition: If the file sizes (local & cloud) do not match, there is no more a local file under the `localURL` and no `LocalCachedFileInfo` entry for the `itemMetadata.id`, unless removing them failed.
	 - Postcondition: If the file sizes (local & cloud) match, the `lastModifiedDate` from the cloud was stored together with the `localURL` as `LocalCachedFileInfo` in the database for the `itemMetadata.id`, unless storing it failed.
	 - Postcondition: Once the metadata and the task record removal are saved, nothing throws: a failed cache step is only logged.
	 */
	func uploadPostProcessing(taskItemMetadata: ItemMetadata, cloudItemMetadata: CloudItemMetadata, localURL: URL, localFileSizeBeforeUpload: Int?) throws -> FileProviderItem {
		taskItemMetadata.isPlaceholderItem = false
		taskItemMetadata.lastModifiedDate = cloudItemMetadata.lastModifiedDate
		taskItemMetadata.size = cloudItemMetadata.size
		if let newerSaveError = try uploadTaskManager.getTaskRecord(for: taskItemMetadata)?.failedWithError {
			taskItemMetadata.statusCode = .uploadError
			try itemMetadataManager.updateMetadata(taskItemMetadata)
			return makeUploadErrorItem(newerSaveError, itemMetadata: taskItemMetadata)
		}
		taskItemMetadata.statusCode = .isUploaded
		// If either of the next two steps fails, the task record is still in place, so `handleUploadError` records the failure as a retryable upload error.
		try itemMetadataManager.updateMetadata(taskItemMetadata)
		try uploadTaskManager.removeTaskRecord(for: taskItemMetadata)
		if localFileSizeBeforeUpload == cloudItemMetadata.size {
			DDLogInfo("uploadPostProcessing: received cloudItemMetadata seem to be correct: localSize = \(localFileSizeBeforeUpload ?? -1); cloudItemSize = \(cloudItemMetadata.size ?? -1)")
			do {
				try cachedFileManager.cacheLocalFileInfo(for: taskItemMetadata.id!, localURL: localURL, lastModifiedDate: cloudItemMetadata.lastModifiedDate)
				return FileProviderItem(metadata: taskItemMetadata, domainIdentifier: domainIdentifier, newestVersionLocallyCached: true, localURL: localURL)
			} catch let error as NSError {
				// Keeps the cached file, because an edit registered during the upload may own those bytes, and no task record protects them anymore. The next open checks it against the cloud.
				DDLogError("uploadPostProcessing: caching the local file info of item \(taskItemMetadata.id ?? -1) failed with \(error.domain) \(error.code)")
				return FileProviderItem(metadata: taskItemMetadata, domainIdentifier: domainIdentifier)
			}
		} else {
			DDLogInfo("uploadPostProcessing: received cloudItemMetadata do not belong to the version that was uploaded - size differs!")
			do {
				try cachedFileManager.removeCachedFile(for: taskItemMetadata.id!)
			} catch let error as NSError {
				DDLogError("uploadPostProcessing: removing the outdated cached file of item \(taskItemMetadata.id ?? -1) failed with \(error.domain) \(error.code)")
			}
			return FileProviderItem(metadata: taskItemMetadata, domainIdentifier: domainIdentifier)
		}
	}

	func handleUploadError(_ error: Error, taskItemMetadata: ItemMetadata) throws -> FileProviderItem {
		var convertedError = error.toPresentableError()
		if convertedError.isTransientConnectivityError {
			convertedError = NSFileProviderError(.serverUnreachable)
		}
		try uploadTaskManager.updateTaskRecord(for: taskItemMetadata, with: convertedError as NSError)
		// Writes single columns rather than the task's copy, because the copy can still carry the placeholder flag that an earlier upload of the item cleared while this one waited. A copy without the flag means the cloud holds the file, so the row drops the flag too when post-processing failed to write it.
		let currentMetadata = try itemMetadataManager.setStatusCode(to: .uploadError, forItemWithID: taskItemMetadata.id!, clearingPlaceholderFlag: !taskItemMetadata.isPlaceholderItem)
		return makeUploadErrorItem(convertedError, itemMetadata: currentMetadata)
	}

	private func makeUploadErrorItem(_ uploadError: Error, itemMetadata: ItemMetadata) -> FileProviderItem {
		let localCachedFileInfo: LocalCachedFileInfo?
		do {
			localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: itemMetadata)
		} catch {
			DDLogError("Get local cached file info for failed upload failed with error: \(error)")
			localCachedFileInfo = nil
		}
		return FileProviderItem(metadata: itemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, error: uploadError)
	}
}
