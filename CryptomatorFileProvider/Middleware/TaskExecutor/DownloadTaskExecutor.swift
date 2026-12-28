//
//  DownloadTaskExecutor.swift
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
import os

/// Called right before a workflow looks for edits, which it can register without their report. The registration fixes what an edit is based on, so anything that changes this has to happen in the handler.
typealias EditRegistrationPreparation = @MainActor () -> Void

/// Receives the record of an edit that the download registered. Nothing has scheduled its upload yet.
typealias KeptEditHandler = @MainActor (_ registeredUpload: UploadTaskRecord) -> Void

class DownloadTaskExecutor: WorkflowMiddleware {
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

	private let downloadTaskManager: DownloadTaskManager
	private let cachedFileManager: CachedFileManager
	private let uploadTaskManager: UploadTaskManager
	private let provider: CloudProvider
	private let domainIdentifier: NSFileProviderDomainIdentifier
	private let limiter: ConcurrencyLimiter
	private let beforeEditRegistration: EditRegistrationPreparation
	private let onEditKept: KeptEditHandler
	@Dependency(\.permissionProvider) private var permissionProvider

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     downloadTaskManager: DownloadTaskManager,
	     cachedFileManager: CachedFileManager,
	     uploadTaskManager: UploadTaskManager,
	     limiter: ConcurrencyLimiter,
	     beforeEditRegistration: @escaping EditRegistrationPreparation,
	     onEditKept: @escaping KeptEditHandler) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.downloadTaskManager = downloadTaskManager
		self.cachedFileManager = cachedFileManager
		self.uploadTaskManager = uploadTaskManager
		self.limiter = limiter
		self.beforeEditRegistration = beforeEditRegistration
		self.onEditKept = onEditKept
	}

	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let downloadTask = task as? DownloadTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		let taskRecord = downloadTask.taskRecord
		let scratchFolder = try AppTemporaryDirectory.makeScratchFolder()
		defer { AppTemporaryDirectory.removeScratchFolder(scratchFolder) }
		let downloadDestination = scratchFolder.appendingPathComponent(taskRecord.localURL.lastPathComponent)
		let cloudPath = task.cloudPath
		let onURLSessionTaskCreation = downloadTask.onURLSessionTaskCreation
		let createdURLSessionTask = OSAllocatedUnfairLock<URLSessionDownloadTask?>(initialState: nil)
		let cloudItemMetadata = try await limiter.withPermit {
			// A provider cancels a request whose caller is cancelled before the request resumes, but not a running one. Only the first attempt's task reaches `onTaskCreation`, so a retried request still runs to completion.
			try await withTaskCancellationHandler {
				try await provider.downloadFile(from: cloudPath, to: downloadDestination, progress: nil, onTaskCreation: { urlSessionTask in
					createdURLSessionTask.withLock { $0 = urlSessionTask }
					await onURLSessionTaskCreation?(urlSessionTask)
				})
			} onCancel: {
				createdURLSessionTask.withLock { $0 }?.cancel()
			}
		}
		let contentHash = await getContentHash(ofFileAt: downloadDestination, for: taskRecord)
		return try downloadPostProcessing(for: taskRecord, lastModifiedDate: cloudItemMetadata.lastModifiedDate, contentHash: contentHash, downloadDestination: downloadDestination)
	}

	/// Doesn't throw, because without a hash the next save can only cost an unneeded copy.
	private func getContentHash(ofFileAt url: URL, for taskRecord: DownloadTaskRecord) async -> String? {
		do {
			return try await url.contentHash()
		} catch {
			DDLogError("Download: hashing the file of item \(taskRecord.correspondingItem) failed with \(error)")
			return nil
		}
	}

	/**
	 - Postcondition: The file at the record's `localURL` is the downloaded one, unless the item has an edit that is not in the cloud. The item's files then stay as they are, and `onEditKept` received the edit's record if this download registered it.
	 - Returns: A `FileProviderItem` for the item's current row with its cached file info and the error of its upload, if there is one.
	 */
	private func downloadPostProcessing(for taskRecord: DownloadTaskRecord, lastModifiedDate: Date?, contentHash: String?, downloadDestination: URL) throws -> FileProviderItem {
		beforeEditRegistration()
		guard let finishedDownload = try downloadTaskManager.finishDownload(taskRecord, downloadedFileURL: downloadDestination, lastModifiedDate: lastModifiedDate, contentHash: contentHash) else {
			throw NSFileProviderError(.noSuchItem)
		}
		// The downloaded file isn't handed over, because the cloud's version can change until the edit's upload, which downloads it itself.
		if case let .keptEdit(registeredUpload?) = finishedDownload.outcome {
			onEditKept(registeredUpload)
		}
		return FileProviderItem.item(from: finishedDownload.itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
	}
}
