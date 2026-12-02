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
			let localFileSize: Int?
			do {
				let attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
				localFileSize = attributes[FileAttributeKey.size] as? Int
			} catch CocoaError.fileReadNoSuchFile {
				throw NSFileProviderError(.noSuchItem)
			}
			let cloudItemMetadata = try await provider.uploadFile(from: localURL,
			                                                      to: uploadTask.cloudPath,
			                                                      replaceExisting: !itemMetadata.isPlaceholderItem,
			                                                      progress: progress,
			                                                      onTaskCreation: uploadTask.onURLSessionTaskCreation)
			return (cloudItemMetadata, localFileSize)
		}
		return try uploadPostProcessing(taskItemMetadata: itemMetadata, cloudItemMetadata: cloudItemMetadata, localURL: localURL, localFileSizeBeforeUpload: localFileSize)
	}

	/**
	 Post-process the upload.

	 Since some cloud providers (including WebDAV) cannot guarantee that the `CloudItemMetadata` supplied is the metadata of the uploaded version of the file, we must use the file size as a heuristic to verify this.

	 Otherwise, the user will be delivered an outdated file from the local cache even though there is a newer version in the cloud.

	 - Precondition: The passed `taskItemMetadata` has already been stored in the database, i.e. it has an `id`.
	 - Postcondition: `itemMetadata.statusCode == .isUploaded && itemMetadata.isPlaceholderItem == false`.
	 - Postcondition: If the file sizes (local & cloud) do not match, there is no more a local file under the `localURL` and no `LocalCachedFileInfo` entry for the `itemMetadata.id`.
	 - Postcondition: If the file sizes (local & cloud) match, the `lastModifiedDate` from the cloud was stored together with the `localURL` as `LocalCachedFileInfo` in the database for the `itemMetadata.id`.
	 */
	func uploadPostProcessing(taskItemMetadata: ItemMetadata, cloudItemMetadata: CloudItemMetadata, localURL: URL, localFileSizeBeforeUpload: Int?) throws -> FileProviderItem {
		taskItemMetadata.statusCode = .isUploaded
		taskItemMetadata.isPlaceholderItem = false
		taskItemMetadata.lastModifiedDate = cloudItemMetadata.lastModifiedDate
		taskItemMetadata.size = cloudItemMetadata.size
		try itemMetadataManager.updateMetadata(taskItemMetadata)
		try uploadTaskManager.removeTaskRecord(for: taskItemMetadata)
		if localFileSizeBeforeUpload == cloudItemMetadata.size {
			DDLogInfo("uploadPostProcessing: received cloudItemMetadata seem to be correct: localSize = \(localFileSizeBeforeUpload ?? -1); cloudItemSize = \(cloudItemMetadata.size ?? -1)")
			try cachedFileManager.cacheLocalFileInfo(for: taskItemMetadata.id!, localURL: localURL, lastModifiedDate: cloudItemMetadata.lastModifiedDate)
			return FileProviderItem(metadata: taskItemMetadata, domainIdentifier: domainIdentifier, newestVersionLocallyCached: true, localURL: localURL)
		} else {
			DDLogInfo("uploadPostProcessing: received cloudItemMetadata do not belong to the version that was uploaded - size differs!")
			try cachedFileManager.removeCachedFile(for: taskItemMetadata.id!)
			return FileProviderItem(metadata: taskItemMetadata, domainIdentifier: domainIdentifier)
		}
	}

	func handleUploadError(_ error: Error, taskItemMetadata: ItemMetadata) throws -> FileProviderItem {
		var convertedError = error.toPresentableError()
		if convertedError.isTransientConnectivityError {
			convertedError = NSFileProviderError(.serverUnreachable)
		}
		try uploadTaskManager.updateTaskRecord(for: taskItemMetadata, with: convertedError as NSError)
		taskItemMetadata.statusCode = .uploadError
		try itemMetadataManager.updateMetadata(taskItemMetadata)
		let localCachedFileInfo: LocalCachedFileInfo?
		do {
			localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: taskItemMetadata)
		} catch {
			DDLogError("Get local cached file info for failed upload failed with error: \(error)")
			localCachedFileInfo = nil
		}
		return FileProviderItem(metadata: taskItemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, error: convertedError)
	}
}
