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
	let downloadTaskManager: DownloadTaskManager
	let dependencyFactory: WorkflowDependencyFactory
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
	                 downloadTaskManager: DownloadTaskManager,
	                 dependencyFactory: WorkflowDependencyFactory = WorkflowDependencyFactory(),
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
		self.downloadTaskManager = downloadTaskManager
		self.dependencyFactory = dependencyFactory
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

	/// For a new move, has to be created before the admission, and released with `notifyDependents()` if the admission fails.
	func createDependency(forMoveOfItemWithID id: Int64, to targetPlace: ItemPlace, changeKind: ItemChange.Kind) throws -> WorkflowDependency {
		return try dependencyFactory.createDependencies(for: itemMetadataManager.getLockScope(ofItemWithID: id, movingTo: targetPlace), lockType: .write, changeKind: changeKind)
	}

	/// For a new deletion, has to be created before the admission, and released with `notifyDependents()` if the admission fails.
	func createDependency(forDeletionOfItemWithID id: Int64) throws -> WorkflowDependency {
		return try createDependency(forItemWithID: id, lockType: .write, changeKind: .deletion)
	}

	func createWorkflow(for deletionTask: DeletionTask, dependency: WorkflowDependency) -> Workflow<Void> {
		let taskExecutor = DeletionTaskExecutor(provider: provider, itemMetadataManager: itemMetadataManager, deletionTaskManager: deletionTaskManager, reparentTaskManager: reparentTaskManager, uploadTaskManager: uploadTaskManager, moveLeftoverLock: moveLeftoverLock, dependency: dependency, onItemsRemoved: onItemsRemoved)
		let errorMapper = ErrorMapper<Void>(serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: dependency)
		return Workflow(middleware: middleware, task: deletionTask)
	}

	func createWorkflow(for uploadTask: UploadTask) throws -> Workflow<FileProviderItem> {
		let workflowDependency = try createDependency(forItemWithID: uploadTask.itemMetadata.id!, lockType: .write)
		let cloudPositionResolver = CloudPositionResolver<FileProviderItem>(itemMetadataManager: itemMetadataManager) { position in
			let onlineItemNameCollisionHandler = OnlineItemNameCollisionHandler<FileProviderItem>(itemMetadataManager: itemMetadataManager)
			let taskExecutor = UploadTaskExecutor(domainIdentifier: domainIdentifier, provider: makeGuardedProvider(for: uploadTask, at: position), cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, uploadTaskManager: uploadTaskManager, reparentTaskManager: reparentTaskManager, dependency: workflowDependency, scheduledUpload: uploadTask.scheduledUpload, limiter: uploadLimiter, onCloudVersionCopied: onCloudVersionCopied, serverKeyChanged: { [signInStatusManager, domainIdentifier, onServerKeyChanged] in
				if signInStatusManager.markServerKeyChanged(forVaultUID: domainIdentifier.rawValue) {
					onServerKeyChanged?($0)
				}
			})
			onlineItemNameCollisionHandler.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())
			return Workflow(middleware: onlineItemNameCollisionHandler.eraseToAnyWorkflowMiddleware(), task: uploadTask.resolved(at: position))
		}
		let errorMapper = ErrorMapper<FileProviderItem>()

		errorMapper.setNext(cloudPositionResolver.eraseToAnyWorkflowMiddleware())

		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)
		return Workflow(middleware: middleware, task: uploadTask)
	}

	/// - Parameter onFinish: Required, because an edit that the download registered has no upload until the handler schedules it.
	func createWorkflow(for downloadTask: DownloadTask, onFinish: @escaping FinishedDownloadHandler) throws -> Workflow<FileProviderItem> {
		let cloudPositionResolver = CloudPositionResolver<FileProviderItem>(itemMetadataManager: itemMetadataManager) { position in
			let taskExecutor = DownloadTaskExecutor(domainIdentifier: domainIdentifier, provider: makeGuardedProvider(for: downloadTask, at: position), downloadTaskManager: downloadTaskManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, limiter: downloadLimiter, onFinish: onFinish)
			return Workflow(middleware: taskExecutor.eraseToAnyWorkflowMiddleware(), task: downloadTask.resolved(at: position))
		}
		let errorMapper = ErrorMapper<FileProviderItem>(signInRequired: markSignInRequired, serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(cloudPositionResolver.eraseToAnyWorkflowMiddleware())

		let workflowDependency = try createDependency(forItemWithID: downloadTask.itemMetadata.id!, lockType: .read)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)
		return Workflow(middleware: middleware, task: downloadTask)
	}

	/// - Parameter onDeletionsCancelled: Called before the move releases its locks, if its end cancelled deletions. That can also happen if the move itself fails.
	func createWorkflow(for reparentTask: ReparentTask, dependency: WorkflowDependency, onDeletionsCancelled: @escaping @Sendable ([DeletionTaskRecord]) -> Void) -> Workflow<FileProviderItem> {
		let workflow = createWorkflow(forLeftoverMove: reparentTask, heldLocks: dependency, onDeletionsCancelled: onDeletionsCancelled)
		let middleware = wrapIntoDependencyMiddleware(workflow.middleware, workflowDependency: dependency)
		return Workflow(middleware: middleware, task: reparentTask)
	}

	/// - Parameter heldLocks: Those of a move of the item. The workflow neither waits for them nor releases them.
	func createWorkflow(forLeftoverMove reparentTask: ReparentTask, heldLocks: WorkflowDependency, onDeletionsCancelled: @escaping @Sendable ([DeletionTaskRecord]) -> Void) -> Workflow<FileProviderItem> {
		let taskExecutor = ReparentTaskExecutor(domainIdentifier: domainIdentifier, provider: provider, reparentTaskManager: reparentTaskManager, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, moveLeftoverLock: moveLeftoverLock, dependency: heldLocks, onDeletionsCancelled: onDeletionsCancelled)
		let errorMapper = ErrorMapper<FileProviderItem>(serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())

		return Workflow(middleware: errorMapper.eraseToAnyWorkflowMiddleware(), task: reparentTask)
	}

	func createWorkflow(for itemEnumerationTask: ItemEnumerationTask) throws -> Workflow<FileProviderItemList> {
		let cloudPositionResolver = CloudPositionResolver<FileProviderItemList>(itemMetadataManager: itemMetadataManager) { position in
			let taskExecutor = ItemEnumerationTaskExecutor(domainIdentifier: domainIdentifier, provider: provider, itemMetadataManager: itemMetadataManager, cachedFileManager: cachedFileManager, uploadTaskManager: uploadTaskManager, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager, signInStatusManager: signInStatusManager, onItemsRemoved: onItemsRemoved, onListingDeferred: onListingDeferred, onFoldersChanged: onFoldersChanged)
			return Workflow(middleware: taskExecutor.eraseToAnyWorkflowMiddleware(), task: itemEnumerationTask.resolved(at: position))
		}
		// A per-object policy can refuse a single file while the account works, thus a file's metadata check reports that file as unreadable instead of marking.
		let errorMapper = ErrorMapper<FileProviderItemList>(signInRequired: itemEnumerationTask.itemMetadata.type == .folder ? markSignInRequired : nil, serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(cloudPositionResolver.eraseToAnyWorkflowMiddleware())

		let workflowDependency = try createDependency(forItemWithID: itemEnumerationTask.itemMetadata.id!, lockType: .read)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)

		return Workflow(middleware: middleware, task: itemEnumerationTask)
	}

	func createWorkflow(for folderCreationTask: FolderCreationTask) throws -> Workflow<FileProviderItem> {
		let cloudPositionResolver = CloudPositionResolver<FileProviderItem>(itemMetadataManager: itemMetadataManager) { position in
			let onlineItemNameCollisionHandler = OnlineItemNameCollisionHandler<FileProviderItem>(itemMetadataManager: itemMetadataManager)
			let taskExecutor = FolderCreationTaskExecutor(domainIdentifier: domainIdentifier, provider: makeGuardedProvider(for: folderCreationTask, at: position), itemMetadataManager: itemMetadataManager, limiter: folderCreationLimiter)
			onlineItemNameCollisionHandler.setNext(taskExecutor.eraseToAnyWorkflowMiddleware())
			return Workflow(middleware: onlineItemNameCollisionHandler.eraseToAnyWorkflowMiddleware(), task: folderCreationTask.resolved(at: position))
		}
		let errorMapper = ErrorMapper<FileProviderItem>(serverKeyChanged: markServerKeyChanged)

		errorMapper.setNext(cloudPositionResolver.eraseToAnyWorkflowMiddleware())

		let workflowDependency = try createDependency(forItemWithID: folderCreationTask.itemMetadata.id!, lockType: .write)
		let middleware = wrapIntoDependencyMiddleware(errorMapper.eraseToAnyWorkflowMiddleware(), workflowDependency: workflowDependency)

		return Workflow(middleware: middleware, task: folderCreationTask)
	}

	private func createDependency(forItemWithID id: Int64, lockType: LockType, changeKind: ItemChange.Kind? = nil) throws -> WorkflowDependency {
		return try dependencyFactory.createDependencies(for: itemMetadataManager.getLockScope(ofItemWithID: id), lockType: lockType, changeKind: changeKind)
	}

	private func makeGuardedProvider(for task: CloudTask, at position: CloudPosition) -> LostFolderGuard {
		return LostFolderGuard(provider: provider, itemMetadataManager: itemMetadataManager, itemID: task.itemMetadata.id!, position: position)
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
