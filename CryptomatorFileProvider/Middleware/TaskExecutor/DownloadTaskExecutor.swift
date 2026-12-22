//
//  DownloadTaskExecutor.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import Foundation
import os

/// Receives the download that kept an edit and the URL of its downloaded file, which the handler has to move away.
typealias KeptEditHandler = @MainActor (_ finishedDownload: FinishedDownload, _ downloadedFileURL: URL) -> Void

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
	private let onEditKept: KeptEditHandler
	@Dependency(\.permissionProvider) private var permissionProvider

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     downloadTaskManager: DownloadTaskManager,
	     cachedFileManager: CachedFileManager,
	     uploadTaskManager: UploadTaskManager,
	     limiter: ConcurrencyLimiter,
	     onEditKept: @escaping KeptEditHandler) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.downloadTaskManager = downloadTaskManager
		self.cachedFileManager = cachedFileManager
		self.uploadTaskManager = uploadTaskManager
		self.limiter = limiter
		self.onEditKept = onEditKept
	}

	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let downloadTask = task as? DownloadTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		let taskRecord = downloadTask.taskRecord
		let downloadDestination = taskRecord.replaceExisting ? taskRecord.localURL.createCollisionURL() : taskRecord.localURL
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
		return try downloadPostProcessing(for: taskRecord, lastModifiedDate: cloudItemMetadata.lastModifiedDate, downloadDestination: downloadDestination)
	}

	/**
	 Post-process the download.

	 Provides a uniform way of post-processing for overwriting and non-overwriting downloads.

	 In the case of a non-overwriting download, the `downloadDestination` is the `localURL` of the `taskRecord`.

	 - Parameter lastModifiedDate: (Optional) The date the downloaded version was last modified in the cloud, as reported by the download.
	 - Parameter downloadDestination: The local URL to which the file was downloaded.
	 - Postcondition: The file at the record's `localURL` is the downloaded one, unless an overwriting download found that it can hold an edit that is not in the cloud. The file then stays, and `onEditKept` received the downloaded one.
	 - Postcondition: If an overwriting download fails, the file at `downloadDestination` is removed, unless removing it fails too.
	 - Returns: A `FileProviderItem` for the item's current row with its cached file info and the error of its upload, if there is one.
	 */
	func downloadPostProcessing(for taskRecord: DownloadTaskRecord, lastModifiedDate: Date?, downloadDestination: URL) throws -> FileProviderItem {
		let finishedDownload: FinishedDownload
		do {
			guard let result = try downloadTaskManager.finishDownload(taskRecord, downloadedFileURL: downloadDestination, lastModifiedDate: lastModifiedDate) else {
				throw NSFileProviderError(.noSuchItem)
			}
			finishedDownload = result
		} catch {
			if taskRecord.replaceExisting {
				try? FileManager.default.removeItem(at: downloadDestination)
			}
			throw error
		}
		if case .keptEdit = finishedDownload.outcome {
			// Before returning, because only this download's path lock holds back an upload already queued for the edit. That upload overwrites the cloud's version, so the downloaded one has to be imported before it.
			onEditKept(finishedDownload, downloadDestination)
		}
		return FileProviderItem.item(from: finishedDownload.itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
	}
}
