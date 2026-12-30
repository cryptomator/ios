//
//  WorkflowFactory.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 28.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import Foundation

@MainActor
struct WorkflowFactory {
	let provider: CloudProvider
	let uploadTaskManager: UploadTaskManager
	let cachedFileManager: CachedFileManager
	let itemMetadataManager: ItemMetadataManager
	let reparentTaskManager: ReparentTaskManager
	let deletionTaskManager: DeletionTaskManager
	let itemEnumerationTaskManager: ItemEnumerationTaskManager
	let downloadTaskManager: DownloadTaskManager
	let dependencyFactory = WorkflowDependencyFactory()
	private let uploadLimiter: ConcurrencyLimiter
	private let downloadLimiter: ConcurrencyLimiter
	/// Many sibling folders, as in a package, would otherwise be requested all at once.
	private let folderCreationLimiter = ConcurrencyLimiter(label: "FolderCreation", maxConcurrentOperations: 2)
	let domainIdentifier: NSFileProviderDomainIdentifier
	let moveLeftoverLock: MoveLeftoverLockGeneration?
	let signInStatusManager: CloudAccountSignInStatusManager
	let onItemsRemoved: (@Sendable ([Int64]) -> Void)?
	let onListingDeferred: (@Sendable (Set<Int64>) -> Void)?
	let onFoldersChanged: (@Sendable (Set<Int64>) -> Void)?
	let onCloudVersionCopied: (@Sendable (Int64) -> Void)?
	/// Called with the folder of an upload that is the first to meet another server key.
	let onServerKeyChanged: (@Sendable (Int64) -> Void)?

	nonisolated init(provider: CloudProvider,
	                 uploadTaskManager: UploadTaskManager,
	                 cachedFileManager: CachedFileManager,
	                 itemMetadataManager: ItemMetadataManager,
	                 reparentTaskManager: ReparentTaskManager,
	                 deletionTaskManager: DeletionTaskManager,
	                 itemEnumerationTaskManager: ItemEnumerationTaskManager,
	                 downloadTaskManager: DownloadTaskManager,
	                 maxParallelUploads: Int,
	                 maxParallelDownloads: Int,
	                 domainIdentifier: NSFileProviderDomainIdentifier,
	                 moveLeftoverLock: MoveLeftoverLockGeneration?,
	                 signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	                 onItemsRemoved: (@Sendable ([Int64]) -> Void)? = nil,
	                 onListingDeferred: (@Sendable (Set<Int64>) -> Void)? = nil,
	                 onFoldersChanged: (@Sendable (Set<Int64>) -> Void)? = nil,
	                 onCloudVersionCopied: (@Sendable (Int64) -> Void)? = nil,
	                 onServerKeyChanged: (@Sendable (Int64) -> Void)? = nil) {
		self.provider = provider
		self.uploadTaskManager = uploadTaskManager
		self.cachedFileManager = cachedFileManager
		self.itemMetadataManager = itemMetadataManager
		self.reparentTaskManager = reparentTaskManager
		self.deletionTaskManager = deletionTaskManager
		self.itemEnumerationTaskManager = itemEnumerationTaskManager
		self.downloadTaskManager = downloadTaskManager
		self.uploadLimiter = ConcurrencyLimiter(label: "Upload", maxConcurrentOperations: maxParallelUploads)
		self.downloadLimiter = ConcurrencyLimiter(label: "Download", maxConcurrentOperations: maxParallelDownloads)
		self.domainIdentifier = domainIdentifier
		self.moveLeftoverLock = moveLeftoverLock
		self.signInStatusManager = signInStatusManager
		self.onItemsRemoved = onItemsRemoved
		self.onListingDeferred = onListingDeferred
		self.onFoldersChanged = onFoldersChanged
		self.onCloudVersionCopied = onCloudVersionCopied
		self.onServerKeyChanged = onServerKeyChanged
	}

	func createWorkflow(for deletionTask: DeletionTask) -> Workflow<Void> {
		let taskExecutor = DeletionTaskExecutor(provider: provider, itemMetadataManager: itemMetadataManager, deletionTaskManager: deletionTaskManager, uploadTaskManager: uploadTaskManager, moveLeftoverLock: moveLeftoverLock, onItemsRemoved: onItemsRemoved)
		let errorMapper = ErrorMapper<Void>(serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		let workflowDependency = dependencyFactory.createDependencies(for: deletionTask.cloudPath, lockType: .write)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)
		return Workflow(middleware: middleware, task: deletionTask)
	}

	func createWorkflow(for uploadTask: UploadTask) -> Workflow<FileProviderItem> {
		let onlineItemNameCollisionHandler = OnlineItemNameCollisionHandler<FileProviderItem>(itemMetadataManager: itemMetadataManager)
		let taskExecutor = UploadTaskExecutor(domainIdentifier: domainIdentifier, provider: makeGuardedProvider(for: uploadTask), cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, uploadTaskManager: uploadTaskManager, scheduledUpload: uploadTask.scheduledUpload, limiter: uploadLimiter, onCloudVersionCopied: onCloudVersionCopied, serverKeyChanged: { [signInStatusManager, domainIdentifier, onServerKeyChanged] in
			if signInStatusManager.markServerKeyChanged(forVaultUID: domainIdentifier.rawValue) {
				onServerKeyChanged?($0)
			}
		})
		let errorMapper = ErrorMapper<FileProviderItem>()

		errorMapper.setNext(onlineItemNameCollisionHandler.eraseToAnyWorkflowMiddleware())
		onlineItemNameCollisionHandler.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		let workflowDependency = dependencyFactory.createDependencies(for: uploadTask.cloudPath, lockType: .write)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)
		return Workflow(middleware: middleware, task: uploadTask)
	}

	/// - Parameter onEditKept: Required, because an edit that the download registered has no upload until the handler schedules it.
	func createWorkflow(for downloadTask: DownloadTask, beforeEditRegistration: @escaping EditRegistrationPreparation, onEditKept: @escaping KeptEditHandler) -> Workflow<FileProviderItem> {
		let taskExecutor = DownloadTaskExecutor(domainIdentifier: domainIdentifier, provider: makeGuardedProvider(for: downloadTask), downloadTaskManager: downloadTaskManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, limiter: downloadLimiter, beforeEditRegistration: beforeEditRegistration, onEditKept: onEditKept)
		let errorMapper = ErrorMapper<FileProviderItem>(signInRequired: markSignInRequired, serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		let workflowDependency = dependencyFactory.createDependencies(for: downloadTask.cloudPath, lockType: .read)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)
		return Workflow(middleware: middleware, task: downloadTask)
	}

	func createWorkflow(for reparentTask: ReparentTask) -> Workflow<FileProviderItem> {
		let taskExecutor = ReparentTaskExecutor(domainIdentifier: domainIdentifier, provider: makeGuardedProvider(for: reparentTask), reparentTaskManager: reparentTaskManager, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, moveLeftoverLock: moveLeftoverLock)
		let errorMapper = ErrorMapper<FileProviderItem>(serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		let sourceCloudPath = reparentTask.taskRecord.sourceCloudPath
		let targetCloudPath = reparentTask.taskRecord.targetCloudPath
		let workflowDependency = dependencyFactory.createDependencies(paths: [sourceCloudPath, targetCloudPath], lockType: .write)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)
		return Workflow(middleware: middleware, task: reparentTask)
	}

	func createWorkflow(for itemEnumerationTask: ItemEnumerationTask, beforeEditRegistration: @escaping EditRegistrationPreparation) -> Workflow<FileProviderItemList> {
		let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: domainIdentifier, provider: provider, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: itemEnumerationTaskManager, signInStatusManager: signInStatusManager, onItemsRemoved: onItemsRemoved, onListingDeferred: onListingDeferred, onFoldersChanged: onFoldersChanged, beforeEditRegistration: beforeEditRegistration)
		// A per-object policy can refuse a single file while the account works, thus a file's metadata check reports that file as unreadable instead of marking.
		let errorMapper = ErrorMapper<FileProviderItemList>(signInRequired: itemEnumerationTask.itemMetadata.type == .folder ? markSignInRequired : nil, serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		let workflowDependency = dependencyFactory.createDependencies(for: itemEnumerationTask.cloudPath, lockType: .read)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)

		return Workflow(middleware: middleware, task: itemEnumerationTask)
	}

	func createWorkflow(for folderCreationTask: FolderCreationTask) -> Workflow<FileProviderItem> {
		let onlineItemNameCollisionHandler = OnlineItemNameCollisionHandler<FileProviderItem>(itemMetadataManager: itemMetadataManager)
		let taskExecutor = FolderCreationTaskExecutor(domainIdentifier: domainIdentifier, provider: makeGuardedProvider(for: folderCreationTask), itemMetadataManager: itemMetadataManager, limiter: folderCreationLimiter)
		let errorMapper = ErrorMapper<FileProviderItem>(serverKeyChanged: markServerKeyChanged)
		errorMapper.setNext(onlineItemNameCollisionHandler.eraseToAnyWorkflowMiddleware())
		onlineItemNameCollisionHandler.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		let workflowDependency = dependencyFactory.createDependencies(for: folderCreationTask.cloudPath, lockType: .write)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)

		return Workflow(middleware: middleware, task: folderCreationTask)
	}

	private func makeGuardedProvider(for task: CloudTask) -> LostFolderGuard {
		return LostFolderGuard(provider: provider, itemMetadataManager: itemMetadataManager, itemID: task.itemMetadata.id!)
	}

	private var markSignInRequired: @Sendable () -> Void {
		let signInStatusManager = signInStatusManager
		let vaultUID = domainIdentifier.rawValue
		return { signInStatusManager.markSignInRequired(forVaultUID: vaultUID) }
	}

	private var markServerKeyChanged: @Sendable () -> Void {
		let signInStatusManager = signInStatusManager
		let vaultUID = domainIdentifier.rawValue
		return { signInStatusManager.markServerKeyChanged(forVaultUID: vaultUID) }
	}

	private func wrapIntoDependencyMiddleware<T>(_ middleware: AnyWorkflowMiddleware<T>, workflowDependency: WorkflowDependency) -> AnyWorkflowMiddleware<T> {
		let workflowDependency = WorkflowDependencyMiddleware<T>(dependency: workflowDependency)
		workflowDependency.setNext(middleware)
		return workflowDependency.eraseToAnyWorkflowMiddleware()
	}
}
