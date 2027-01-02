//
//  FileProviderAdapter.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 04.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import CryptomatorCryptoLib
import Dependencies
import FileProvider
import Foundation
import os
import UniformTypeIdentifiers

public protocol FileProviderAdapterType: AnyObject, Sendable {
	var lastUnlockedDate: Date { get }
	func item(for identifier: NSFileProviderItemIdentifier) throws -> NSFileProviderItem
	func enumerateItems(for identifier: NSFileProviderItemIdentifier, withPageToken pageToken: String?) async throws -> FileProviderItemList
	func importDocument(at fileURL: URL, toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void)
	func itemChanged(at url: URL)
	func createDirectory(withName directoryName: String, inParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void)
	func stopProvidingItem(at url: URL)
	func renameItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toName itemName: String, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void)
	func reparentItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, newName: String?, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void)
	func deleteItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (Error?) -> Void)
	func startProvidingItem(at url: URL, kind: FileAccessKind, completionHandler: @escaping @Sendable (_ error: Error?) -> Void)
	func setFavoriteRank(_ favoriteRank: NSNumber?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: (NSFileProviderItem?, Error?) -> Void)
	func setTagData(_ tagData: Data?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: (NSFileProviderItem?, Error?) -> Void)
	func retryUpload(for itemIdentifier: NSFileProviderItemIdentifier)
	func resumeInterruptedWork()
	func continueUploads(_ options: UploadContinuationOptions)
	/// Signals the item unless its deletion is pending or finished, in order with the deletion's admission.
	func signalUpdate(forItemWithIdentifier identifier: NSFileProviderItemIdentifier)
	func getItemIdentifier(for cloudPath: CloudPath) async throws -> NSFileProviderItemIdentifier
}

extension FileProviderAdapterType {
	func importDocument(at fileURL: URL, toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier) async throws -> FileProviderItem? {
		return try await withCheckedThrowingContinuation { continuation in
			importDocument(at: fileURL, toParentItemIdentifier: parentItemIdentifier) { item, error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume(returning: item as? FileProviderItem)
				}
			}
		}
	}
}

@MainActor
public final class FileProviderAdapter: FileProviderAdapterType {
	public let lastUnlockedDate: Date
	private let uploadTaskManager: UploadTaskManager
	private let cachedFileManager: CachedFileManager
	private let itemMetadataManager: ItemMetadataManager
	private let reparentTaskManager: ReparentTaskManager
	private let deletionTaskManager: DeletionTaskManager
	private let itemEnumerationTaskManager: ItemEnumerationTaskManager
	private let downloadTaskManager: DownloadTaskManager
	private let scheduler: WorkflowScheduler
	/// `nil` if the system finishes the vault's uploads without the process.
	private let uploadTimeKeeper: UploadTimeKeeper?
	private nonisolated let isContinuationSubmitted = OSAllocatedUnfairLock(initialState: false)
	private let provider: CloudProvider
	private let localURLProvider: LocalURLProviderType
	private let notificator: FileProviderItemUpdateDelegate?
	@Dependency(\.fullVersionChecker) private var fullVersionChecker
	private let workflowFactory: WorkflowFactory
	private nonisolated let waitingDeletions: WaitingDeletions
	private let domainIdentifier: NSFileProviderDomainIdentifier
	private let fileCoordinatorPurposeIdentifier: String
	private let fileCoordinatorFactory: @Sendable () -> NSFileCoordinator
	private let taskRegistrator: SessionTaskRegistrator
	private let deleteItemHelper: DeleteItemHelper
	private let moveLeftoverLock: MoveLeftoverLockGeneration?
	private let forgetItems: @Sendable ([Int64]) -> Void
	private let deferredListings: DeferredListings
	/// The edits that this adapter registered without a report, by item ID and file name.
	private let recoveredEdits = OSAllocatedUnfairLock(initialState: [Int64: [String: RecoveredEdit]]())
	/// The longest time between a save and the access that the app makes right before it. Measured with Preview on iOS 27.3: the save follows within 0.3 seconds.
	private let saveDelayLimit: TimeInterval
	@Dependency(\.permissionProvider) private var permissionProvider
	private var workflows = [UUID: (identifier: NSFileProviderItemIdentifier?, isDownload: Bool, task: Task<Void, Never>)]()

	nonisolated init(domainIdentifier: NSFileProviderDomainIdentifier,
	                 uploadTaskManager: UploadTaskManager,
	                 cachedFileManager: CachedFileManager,
	                 itemMetadataManager: ItemMetadataManager,
	                 reparentTaskManager: ReparentTaskManager,
	                 deletionTaskManager: DeletionTaskManager,
	                 itemEnumerationTaskManager: ItemEnumerationTaskManager,
	                 downloadTaskManager: DownloadTaskManager,
	                 scheduler: WorkflowScheduler,
	                 uploadTimeKeeper: UploadTimeKeeper? = nil,
	                 dependencyFactory: WorkflowDependencyFactory = WorkflowDependencyFactory(),
	                 maxParallelUploads: Int,
	                 maxParallelDownloads: Int,
	                 provider: CloudProvider,
	                 fileCoordinatorPurposeIdentifier: String,
	                 fileCoordinatorFactory: @escaping @Sendable () -> NSFileCoordinator = { NSFileCoordinator() },
	                 notificator: FileProviderItemUpdateDelegate? = nil,
	                 localURLProvider: LocalURLProviderType,
	                 taskRegistrator: SessionTaskRegistrator,
	                 moveLeftoverLock: MoveLeftoverLockGeneration?,
	                 saveDelayLimit: TimeInterval = 2) {
		self.lastUnlockedDate = Date()
		self.domainIdentifier = domainIdentifier
		self.uploadTaskManager = uploadTaskManager
		self.cachedFileManager = cachedFileManager
		self.itemMetadataManager = itemMetadataManager
		self.reparentTaskManager = reparentTaskManager
		self.deletionTaskManager = deletionTaskManager
		self.itemEnumerationTaskManager = itemEnumerationTaskManager
		self.downloadTaskManager = downloadTaskManager
		self.deleteItemHelper = DeleteItemHelper(cachedFileManager: cachedFileManager)
		// Keeps a reader at an older anchor from bringing back an item that is gone, so every removal of an item that Files may know of calls it.
		let forgetItems: @Sendable ([Int64]) -> Void = { itemIDs in
			notificator?.forgetItems(withIdentifiers: itemIDs.map { NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: $0) })
		}
		self.forgetItems = forgetItems
		let deferredListings = DeferredListings()
		self.deferredListings = deferredListings
		self.workflowFactory = WorkflowFactory(provider: provider,
		                                       uploadTaskManager: uploadTaskManager,
		                                       cachedFileManager: cachedFileManager,
		                                       itemMetadataManager: itemMetadataManager,
		                                       reparentTaskManager: reparentTaskManager,
		                                       deletionTaskManager: deletionTaskManager,
		                                       downloadTaskManager: downloadTaskManager,
		                                       dependencyFactory: dependencyFactory,
		                                       maxParallelUploads: maxParallelUploads,
		                                       maxParallelDownloads: maxParallelDownloads,
		                                       domainIdentifier: domainIdentifier,
		                                       moveLeftoverLock: moveLeftoverLock,
		                                       onItemsRemoved: forgetItems,
		                                       onListingDeferred: { deferredListings.insert($0) },
		                                       onFoldersChanged: { itemIDs in
		                                       	notificator?.requestRelist(of: itemIDs.map { NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: $0) })
		                                       },
		                                       onCloudVersionCopied: { notificator?.requestRelist(of: [NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: $0)]) },
		                                       // The upload reports no reason to Files, but the listing does.
		                                       onServerKeyChanged: { notificator?.requestRelist(of: [NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: $0)]) })
		self.waitingDeletions = dependencyFactory.waitingDeletions
		self.scheduler = scheduler
		self.uploadTimeKeeper = uploadTimeKeeper
		self.provider = provider
		self.notificator = notificator
		self.localURLProvider = localURLProvider
		self.fileCoordinatorPurposeIdentifier = fileCoordinatorPurposeIdentifier
		self.fileCoordinatorFactory = fileCoordinatorFactory
		self.taskRegistrator = taskRegistrator
		self.moveLeftoverLock = moveLeftoverLock
		self.saveDelayLimit = saveDelayLimit
	}

	/**
	 Gets the locally stored metadata for an identifier.

	 - Precondition: The passed `identifier` is a valid `identifier` and the corresponding item is stored in the database.
	 - Postcondition: If there was an upload error for the associated item, it was added to the returned `FileProviderItem`.
	 - Postcondition: If there was information about the associated local file, it was added to the returned `FileProviderItem`.
	 - Returns: `FileProviderItem` with the locally stored metadata for the passed `identifier`.
	 */
	public nonisolated func item(for identifier: NSFileProviderItemIdentifier) throws -> NSFileProviderItem {
		let itemMetadata = try getCachedMetadata(for: identifier)
		let uploadTask = try uploadTaskManager.getTaskRecord(for: itemMetadata)
		let localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: itemMetadata)
		return FileProviderItem(metadata: itemMetadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, uploadTask: uploadTask)
	}

	// MARK: Enumerate Item

	/**
	 Performs an enumeration on the item.

	 On a folder, this contains the items within that folder. If the `CloudProvider` lists it in pages, or its cached list is longer than a page, only one page is returned, with a `nextPageToken` for the next one.

	 If an enumeration is performed on a file, only its metadata is refreshed.

	 An enumeration on the `workingSet` returns the working set stored in the database.

	 - Parameter identifier: The identifier of the item on which the enumeration is to be performed.
	 - Parameter pageToken: (Optional) The page token that was previously returned when this function was called with the same identifier.
	 - Precondition: The `ItemMetadata` associated with the `identifier` exists in the database.
	 - Precondition: The `itemType` of the `ItemMetadata` is either file or folder.
	 - Precondition: An authenticated `VaultDecorator` exists for the vault.
	 - Returns: Depending on the type of item associated with the passed identifier, the following is returned:
	   - If the `identifier` is the `workingSet`: `FileProviderItemList` with the items of the working set.
	   - If the `identifier` belongs to a folder: `FileProviderItemList` with children of the folder and if it was not a complete enumeration, i.e. there are more items in the folder, also a `nextPageToken`.
	   - If the `identifier` belongs to a file: `FileProviderItemList` with exactly one `FileProviderItem`, which corresponds to the `identifier`.
	 */
	@MainActor public func enumerateItems(for identifier: NSFileProviderItemIdentifier, withPageToken pageToken: String?) async throws -> FileProviderItemList {
		if identifier == .workingSet {
			return try enumerateWorkingSet()
		}
		let id = try convertFileProviderItemIdentifierToInt64(identifier)
		guard let cachedItemMetadata = try itemMetadataManager.getVisibleCachedMetadata(for: id) else {
			throw CloudProviderError.itemNotFound
		}
		let enumerationTask = try itemEnumerationTaskManager.createTask(for: cachedItemMetadata, pageToken: pageToken)
		// Removed here rather than by the executor, because a listing whose locks or cloud path can't be read never reaches its executor.
		defer {
			removeTaskRecord(enumerationTask.taskRecord)
		}
		return try await run(workflowFactory.createWorkflow(for: enumerationTask), for: identifier)
	}

	private func removeTaskRecord(_ taskRecord: ItemEnumerationTaskRecord) {
		do {
			try itemEnumerationTaskManager.removeTaskRecord(taskRecord)
		} catch {
			DDLogError("Remove ItemEnumerationTask failed with error: \(error)")
		}
	}

	private func enumerateWorkingSet() throws -> FileProviderItemList {
		let metadataList = try itemMetadataManager.getAllCachedMetadataInsideWorkingSet()
		let items = try FileProviderItem.items(from: metadataList, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
		return FileProviderItemList(items: items, nextPageToken: nil)
	}

	// MARK: UploadFile

	public nonisolated func importDocument(at fileURL: URL, toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		submit {
			autoreleasepool {
				if self.isPackage(at: fileURL) {
					self.importPackage(at: fileURL, toParentItemIdentifier: parentItemIdentifier, completionHandler: completionHandler)
					return
				}
				let localItemImportResult: LocalItemImportResult
				do {
					localItemImportResult = try self.localItemImport(fileURL: fileURL, parentIdentifier: parentItemIdentifier)
				} catch let error as NSError {
					return self.reportLocalImportFailure(error, importing: fileURL, completionHandler: completionHandler)
				}
				completionHandler(localItemImportResult.item, nil)
				self.startUpload(of: localItemImportResult)
				self.continueUploadsAfterSave()
			}
		}
	}

	/// The file name is cleartext, and a failed import hands back no item id to log instead.
	private func reportLocalImportFailure(_ error: NSError, importing fileURL: URL, completionHandler: (NSFileProviderItem?, Error?) -> Void) {
		logRequestFailure(of: "FPExt: local import of an item with extension \(fileURL.pathExtension)", error: error)
		if error.domain == NSFileProviderErrorDomain, error.code == NSFileProviderError.filenameCollision.rawValue {
			return completionHandler(nil, error)
		}
		// Returning the underlying error instead makes the Files app render "Couldn't communicate with a helper
		// application", which says even less than `noSuchItem`.
		completionHandler(nil, NSFileProviderError(.noSuchItem))
	}

	/**
	 Imports a file locally.

	 If any step after creating the placeholder fails, the import is rolled back, since the item has not been reported yet.

	 This import checks for local filename collisions via the CloudPath.
	 - Precondition: A file exists at the `fileURL`
	 - Precondition: There is not yet a local copy of the file located at the `fileURL`, i.e. the file is not yet in our document storage directory.
	 - Postcondition: The file was successfully copied to our document storage.
	 - Postcondition: A new `UploadTask` was created for the imported item.
	 - Postcondition: A `LocalCachedFileInfo` with the url of the copied file exists in the database and has as `correspondingItem` the `id` of the newly created `ItemMetadata` entry.
	 */
	func localItemImport(fileURL: URL, parentIdentifier: NSFileProviderItemIdentifier) throws -> LocalItemImportResult {
		let stopAccess = fileURL.startAccessingSecurityScopedResource()
		defer {
			if stopAccess {
				fileURL.stopAccessingSecurityScopedResource()
			}
		}
		let placeholderMetadata = try createPlaceholderItemForFile(for: fileURL, in: parentIdentifier)
		let itemIdentifier = convertIDToItemIdentifier(placeholderMetadata.id!)
		do {
			guard let localURL = localURLProvider.urlForItem(withPersistentIdentifier: itemIdentifier, itemName: placeholderMetadata.name) else {
				throw NSFileProviderError(.noSuchItem)
			}
			try copyItem(from: fileURL, to: localURL)
			try cacheCopiedFile(at: localURL, for: placeholderMetadata)
			// An imported item has only this file, so its save never waits.
			guard let uploadTaskRecord = try registerFileInUploadQueueWithoutRecordingFailure(with: localURL, itemMetadata: placeholderMetadata) else {
				throw NSFileProviderError(.noSuchItem)
			}
			let uploadWorkflow = try createUploadWorkflow(taskRecord: uploadTaskRecord, itemIdentifier: itemIdentifier)
			let item = FileProviderItem(metadata: placeholderMetadata, domainIdentifier: domainIdentifier, newestVersionLocallyCached: true, localURL: localURL)
			return LocalItemImportResult(item: item, uploadTaskRecord: uploadTaskRecord, uploadWorkflow: uploadWorkflow)
		} catch {
			rollBackLocalImport(of: placeholderMetadata)
			throw error
		}
	}

	private func startUpload(of localItemImportResult: LocalItemImportResult) {
		startUpload(localItemImportResult.uploadWorkflow, taskRecord: localItemImportResult.uploadTaskRecord, itemIdentifier: localItemImportResult.item.itemIdentifier)
	}

	func copyItem(from sourceURL: URL, to targetURL: URL) throws {
		var fileManagerError: NSError?
		var fileCoordinatorError: NSError?
		makeFileCoordinator().coordinate(readingItemAt: sourceURL, options: .withoutChanges, error: &fileCoordinatorError) { _ in
			do {
				try targetURL.createItemFolder()
				try FileManager.default.copyItem(at: sourceURL, to: targetURL)
			} catch let error as NSError {
				fileManagerError = error as NSError
			}
		}
		if let error = fileManagerError ?? fileCoordinatorError {
			throw error
		}
	}

	// MARK: Import Package

	/// Reading the resource value is access to the item, so it needs the security scope just like the import itself does.
	func isPackage(at url: URL) -> Bool {
		let stopAccess = url.startAccessingSecurityScopedResource()
		defer {
			if stopAccess {
				url.stopAccessingSecurityScopedResource()
			}
		}
		if let isPackage = try? url.resourceValues(forKeys: [.isPackageKey]).isPackage {
			return isPackage
		}
		// `UTType(filenameExtension:conformingTo:)` synthesizes a dynamic type when nothing declared matches, and an extension
		// cannot tell a package directory from a flat document carrying the same extension, which iWork formats do.
		guard let type = UTType(filenameExtension: url.pathExtension, conformingTo: .package), type.isDeclared else {
			return false
		}
		return (try? itemType(at: url)) == FileAttributeType.typeDirectory
	}

	/**
	 Imports a package by recursively importing its contents as an ordinary encrypted folder.

	 The package keeps its name, including the extension, so copying it back out to a regular file system reconstitutes a
	 working package.
	 */
	func importPackage(at fileURL: URL, toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		let result: LocalPackageImportResult
		do {
			result = try localPackageImport(fileURL: fileURL, parentIdentifier: parentItemIdentifier)
		} catch let error as NSError {
			reportLocalImportFailure(error, importing: fileURL, completionHandler: completionHandler)
			return
		}
		completionHandler(result.item, nil)
		let rootFolder = result.rootFolder
		// Created before the run starts, so the root registers its dependencies ahead of anything submitted after this import.
		let workflow: Workflow<FileProviderItem>
		do {
			workflow = try createPackageFolderWorkflow(for: rootFolder, isRoot: true)
		} catch {
			// The item exists in the vault by now, so log its id rather than its cleartext name.
			DDLogError("importPackage failed for item \(rootFolder.itemMetadata.id ?? -1) with error: \(error)")
			return
		}
		start(for: result.item.itemIdentifier) {
			do {
				try await self.runPackageFolder(workflow, for: rootFolder)
			} catch {
				DDLogError("importPackage failed for item \(rootFolder.itemMetadata.id ?? -1) with error: \(error)")
			}
		}
		continueUploadsAfterSave()
	}

	/**
	 Imports a package locally, depth-first.

	 - Precondition: A package exists at the `fileURL`.
	 - Postcondition: No `UploadTaskRecord` was created, so a stuck upload recovery cannot upload into a package root that does not exist yet.
	 - Postcondition: If anything failed, the whole subtree was removed again, because the completion handler has not reported success yet.
	 */
	func localPackageImport(fileURL: URL, parentIdentifier: NSFileProviderItemIdentifier) throws -> LocalPackageImportResult {
		// Held across the whole walk, not just a single copy, because every descendant is read through this scope.
		let stopAccess = fileURL.startAccessingSecurityScopedResource()
		defer {
			if stopAccess {
				fileURL.stopAccessingSecurityScopedResource()
			}
		}
		let rootItem = try createPlaceholderItemForFolder(withName: fileURL.lastPathComponent, in: parentIdentifier)
		do {
			let rootIdentifier = convertIDToItemIdentifier(rootItem.metadata.id!)
			let children = try coordinatedPackageContents(of: fileURL, into: rootIdentifier)
			let rootFolder = ImportedPackageFolder(itemMetadata: rootItem.metadata, children: children)
			return LocalPackageImportResult(item: rootItem, rootFolder: rootFolder)
		} catch {
			rollBackLocalImport(of: rootItem.metadata)
			throw error
		}
	}

	/**
	 Walks the package inside a single coordinated read.

	 File coordination treats a package as one unit, so reserving each interior file separately would let a writer commit
	 between two of them and leave a copy whose files come from different revisions of the package.
	 */
	private func coordinatedPackageContents(of packageURL: URL, into parentIdentifier: NSFileProviderItemIdentifier) throws -> [ImportedPackageNode] {
		var children: [ImportedPackageNode]?
		var walkError: Error?
		var fileCoordinatorError: NSError?
		makeFileCoordinator().coordinate(readingItemAt: packageURL, options: .withoutChanges, error: &fileCoordinatorError) { url in
			do {
				try rejectSymbolicLink(itemType(at: url))
				children = try importPackageContents(of: url, into: parentIdentifier)
			} catch {
				walkError = error
			}
		}
		if let error = walkError ?? fileCoordinatorError {
			throw error
		}
		guard let children = children else {
			throw NSFileProviderError(.noSuchItem)
		}
		return children
	}

	/// Does not traverse links, so a symbolic link reports its own type here rather than its target's.
	private func itemType(at url: URL) throws -> FileAttributeType? {
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
		return attributes[FileAttributeKey.type] as? FileAttributeType
	}

	/**
	 Rejects a symbolic link before it is walked or copied.

	 A relative link copied into an isolated item directory has no valid target, and a directory link can escape the package or
	 form a cycle. Every directory needs this immediately before its own read, root included, because `contentsOfDirectory`
	 resolves a link and would otherwise walk whatever it points at.
	 */
	private func rejectSymbolicLink(_ type: FileAttributeType?) throws {
		if type == FileAttributeType.typeSymbolicLink {
			throw FileProviderAdapterError.symbolicLinkNotSupported
		}
	}

	private func importPackageContents(of directoryURL: URL, into parentIdentifier: NSFileProviderItemIdentifier) throws -> [ImportedPackageNode] {
		// Does not report AppleDouble sidecars (`._name`), so a package that carries them loses them on import.
		let names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
		return try names.sorted().map { name in
			let childURL = directoryURL.appendingPathComponent(name)
			let childType = try itemType(at: childURL)
			try rejectSymbolicLink(childType)
			switch childType {
			case FileAttributeType.typeDirectory:
				let folderItem = try createPlaceholderItemForFolder(withName: name, in: parentIdentifier)
				let children = try importPackageContents(of: childURL, into: convertIDToItemIdentifier(folderItem.metadata.id!))
				return .folder(ImportedPackageFolder(itemMetadata: folderItem.metadata, children: children))
			default:
				let fileMetadata = try createPlaceholderItemForFile(for: childURL, in: parentIdentifier)
				let localURL = try copyPackageFile(from: childURL, itemMetadata: fileMetadata)
				return .file(fileMetadata, localURL: localURL)
			}
		}
	}

	private func copyPackageFile(from sourceURL: URL, itemMetadata: ItemMetadata) throws -> URL {
		let itemIdentifier = convertIDToItemIdentifier(itemMetadata.id!)
		guard let localURL = localURLProvider.urlForItem(withPersistentIdentifier: itemIdentifier, itemName: itemMetadata.name) else {
			throw NSFileProviderError(.noSuchItem)
		}
		// Uncoordinated on purpose: the whole walk already runs inside one coordinated read of the package root, and taking a
		// second reservation per file is what would let a writer tear the copy apart.
		try localURL.createItemFolder()
		try FileManager.default.copyItem(at: sourceURL, to: localURL)
		try cacheCopiedFile(at: localURL, for: itemMetadata)
		return localURL
	}

	/// Deletes the copy itself when it cannot record it, because the rollback finds copied bytes only through their `LocalCachedFileInfo`.
	private func cacheCopiedFile(at localURL: URL, for itemMetadata: ItemMetadata) throws {
		replaceFutureModificationDate(ofFileAt: localURL, for: itemMetadata)
		do {
			try cachedFileManager.cacheLocalFileInfo(for: itemMetadata.id!, localURL: localURL, lastModifiedDate: nil)
		} catch {
			do {
				try localURL.removeWithImmutableFiles()
			} catch let removalError {
				DDLogError("Local import: cleartext left behind for item \(itemMetadata.id ?? -1), removal failed with \(removalError)")
			}
			throw error
		}
	}

	/// A copy keeps the date of its source. On a volume without generation identifiers, a date in the future would make it count as edited, so it could be neither rolled back nor evicted. The item's date never lies in the future.
	private func replaceFutureModificationDate(ofFileAt localURL: URL, for itemMetadata: ItemMetadata) {
		do {
			guard let itemDate = itemMetadata.lastModifiedDate, let modificationDate = try FileManager.default.attributesOfItem(atPath: localURL.path)[.modificationDate] as? Date, modificationDate > Date() else {
				return
			}
			try FileManager.default.setAttributes([.modificationDate: itemDate], ofItemAtPath: localURL.path)
		} catch {
			DDLogError("Local import: replacing a modification date in the future failed with \(error)")
		}
	}

	/**
	 Attempts to remove an imported item that has not been reported yet, a folder together with its whole subtree. Failures are only logged.

	 Only correct before the completion handler reported success. Afterwards the local copies may be all the user has left,
	 because the Files app removes the source of a move as soon as the import returns.
	 */
	private func rollBackLocalImport(of itemMetadata: ItemMetadata) {
		do {
			// Removed first, because a cached file with an upload task record counts as unsynced and is refused removal.
			try uploadTaskManager.removeTaskRecord(for: itemMetadata)
			try deleteItemHelper.removeItemFromCache(itemMetadata)
		} catch {
			DDLogError("Local import: removing the task record or cached files during rollback failed with \(error)")
		}
		do {
			// Descendants go with it, because `itemMetadata.parentID` cascades. Attempted even when the cache removal failed,
			// though it can only succeed once every `cachedFiles` row is gone — that table has no cascade rule.
			try itemMetadataManager.removeItemMetadata(with: itemMetadata.id!)
		} catch {
			DDLogError("Local import: removing metadata during rollback failed with error: \(error)")
		}
	}

	func schedulePackageFolder(_ folder: ImportedPackageFolder, isRoot: Bool) async throws {
		try await runPackageFolder(createPackageFolderWorkflow(for: folder, isRoot: isRoot), for: folder)
	}

	private func createPackageFolderWorkflow(for folder: ImportedPackageFolder, isRoot: Bool) throws -> Workflow<FileProviderItem> {
		do {
			// A user can delete a package subfolder while its parent folder is being created.
			guard mayScheduleWork(onItemWithID: folder.itemMetadata.id!) else {
				throw NSFileProviderError(.noSuchItem)
			}
			let cloudPath = try itemMetadataManager.getCloudPath(for: folder.itemMetadata.id!)
			let task = FolderCreationTask(itemMetadata: folder.itemMetadata, cloudPath: cloudPath, onlineCollisionDisposition: isRoot ? .renameAndRetry : .fail)
			return try workflowFactory.createWorkflow(for: task)
		} catch {
			DDLogError("Package import: building the task for folder \(folder.itemMetadata.id ?? -1) failed with error: \(error)")
			markPackageSubtreeAsUploadError(folder, error: error)
			throw error
		}
	}

	/**
	 Creates a package folder in the cloud and only then constructs and schedules everything below it.

	 The dependency graph alone would not hold them back, because it releases dependents even when the parent failed.
	 */
	private func runPackageFolder(_ workflow: Workflow<FileProviderItem>, for folder: ImportedPackageFolder) async throws {
		let item: FileProviderItem
		do {
			item = try await run(workflow, for: convertIDToItemIdentifier(folder.itemMetadata.id!))
		} catch {
			DDLogError("Package import: creating folder \(folder.itemMetadata.id ?? -1) failed with error: \(error)")
			markPackageSubtreeAsUploadError(folder, error: error)
			throw error
		}
		// A pending or finished deletion already removed the package from Files. Its children are marked, so that a refused deletion shows them as failed rather than as placeholders that nothing uploads.
		if isHiddenOrGone(item.metadata) {
			markPackageChildrenAsUploadError(of: folder, error: NSFileProviderError(.noSuchItem))
			return
		}
		signalUpdateUnlessDeletionIsPending(for: item)
		await schedulePackageChildren(of: folder)
	}

	/// Sibling subtrees are independent, so one failing child neither cancels nor fails the others.
	private func schedulePackageChildren(of folder: ImportedPackageFolder) async {
		let scheduledChildren = folder.children.map { child in
			Task { @MainActor in
				switch child {
				case let .file(itemMetadata, localURL):
					await self.schedulePackageFileUpload(itemMetadata, localURL: localURL)
				case let .folder(childFolder):
					try? await self.schedulePackageFolder(childFolder, isRoot: false)
				}
			}
		}
		for scheduledChild in scheduledChildren {
			await scheduledChild.value
		}
	}

	/// Marks the descendants too, because nothing schedules them once their folder failed.
	private func markPackageSubtreeAsUploadError(_ folder: ImportedPackageFolder, error: Error) {
		markFolderAsUploadError(folderWithID: folder.itemMetadata.id!, error: error)
		markPackageChildrenAsUploadError(of: folder, error: error)
	}

	private func markPackageChildrenAsUploadError(of folder: ImportedPackageFolder, error: Error) {
		for child in folder.children {
			switch child {
			case let .file(itemMetadata, _):
				recordUploadFailure(ofItemWithID: itemMetadata.id!)
			case let .folder(childFolder):
				markPackageSubtreeAsUploadError(childFolder, error: error)
			}
		}
	}

	/// `recordUploadFailure(ofItemWithID:)` cannot be used, because it creates an `UploadTaskRecord`, which only a file may have.
	private func markFolderAsUploadError(folderWithID id: Int64, error: Error) {
		do {
			let itemMetadata = try itemMetadataManager.setStatusCode(to: .uploadError, forItemWithID: id)
			let item = FileProviderItem(metadata: itemMetadata, domainIdentifier: domainIdentifier, error: error)
			signalUpdateUnlessDeletionIsPending(for: item)
		} catch DBManagerError.missingItemMetadata {
			// A folder whose deletion already finished has no row left to mark.
		} catch {
			DDLogError("Marking folder \(id) as failed itself failed with error: \(error)")
		}
	}

	private func schedulePackageFileUpload(_ itemMetadata: ItemMetadata, localURL: URL) async {
		let itemIdentifier = convertIDToItemIdentifier(itemMetadata.id!)
		guard mayScheduleWork(onItemWithID: itemMetadata.id!) else {
			recordUploadFailure(ofItemWithID: itemMetadata.id!)
			return
		}
		// Registration logs and records its own failure.
		guard let taskRecord = try? registerFileInUploadQueue(with: localURL, itemMetadata: itemMetadata) else {
			return
		}
		let item: FileProviderItem
		var workflow: Workflow<FileProviderItem>?
		do {
			let uploadWorkflow = try createUploadWorkflow(taskRecord: taskRecord, itemIdentifier: itemIdentifier)
			workflow = uploadWorkflow
			item = try await run(uploadWorkflow, for: itemIdentifier)
		} catch {
			// The upload executor returns an item for every failure it handled, so a thrown error is one nothing has recorded.
			DDLogError("Package import: uploading item \(itemMetadata.id ?? -1) failed with \(error)")
			recordUploadFailure(of: taskRecord, scheduledUpload: workflow?.scheduledUpload)
			return
		}
		handleFinishedUpload(of: item)
	}

	/**
	 Tells the File Provider adapter that a document has changed.

	 Registers the edit even while the item's deletion is pending, because an editor can still save through a URL it got before. `uploadFile(taskRecord:itemIdentifier:)` then records the upload as failed, so that a refused deletion shows the edit with Retry.
	 */
	public nonisolated func itemChanged(at url: URL) {
		// First, because a wait for the database must not make the save look later than it was.
		let savedAt = url.getSaveDate() ?? Date()
		guard let itemIdentifier = localURLProvider.persistentIdentifierForItem(at: url) else {
			DDLogError("itemChanged - no persistentIdentifier for item")
			return
		}
		let uploadTaskRecord: UploadTaskRecord
		do {
			// Earlier versions could turn a file into a folder while an editor still had it open.
			guard let itemMetadata = try itemMetadataManager.getCachedMetadata(for: convertFileProviderItemIdentifierToInt64(itemIdentifier)), itemMetadata.type == .file else {
				throw NSFileProviderError(.noSuchItem)
			}
			// The recovery at the unlock has usually registered the save that unlocked the vault, and that save's upload can even be finished by now.
			if holdsRecoveredEdit(itemMetadata, at: url) {
				DDLogInfo("itemChanged - the save of identifier: \(itemIdentifier) is already registered")
				return
			}
			// From now on, this report's save is the last one of the file.
			recoveredEdits.withLock { [id = itemMetadata.id!] in _ = $0[id]?.removeValue(forKey: url.lastPathComponent) }
			recordReportedSave(of: itemMetadata.id!, at: url, savedAt: savedAt)
			guard let registeredTaskRecord = try registerFileInUploadQueue(with: url, itemMetadata: itemMetadata) else {
				DDLogInfo("itemChanged - the save of identifier: \(itemIdentifier) waits for the upload of an earlier one under another name")
				try restartFailedUpload(ofItemWithID: itemMetadata.id!)
				continueUploadsAfterSave()
				return
			}
			uploadTaskRecord = registeredTaskRecord
			// An earlier save under another name can have gone first, and its report can still arrive.
			rememberRecoveredEdit(ofItemWithID: itemMetadata.id!, besides: url)
		} catch {
			DDLogError("itemChanged - register file in upload queue for identifier: \(itemIdentifier) failed with error: \(error)")
			return
		}
		submit {
			self.uploadFile(taskRecord: uploadTaskRecord, itemIdentifier: itemIdentifier)
		}
		continueUploadsAfterSave()
	}

	/// If this fails, the registration judges the save like one that was never reported.
	private nonisolated func recordReportedSave(of id: Int64, at url: URL, savedAt: Date) {
		do {
			try cachedFileManager.recordReportedSave(of: id, at: url, savedAt: savedAt)
		} catch {
			DDLogError("Recording the time of a save of item \(id) failed with \(error)")
		}
	}

	private nonisolated func restartFailedUpload(ofItemWithID id: Int64) throws {
		guard let taskRecord = try uploadTaskManager.getTaskRecord(for: id), let error = taskRecord.failedWithError, error as? UploadPauseError != .needsOpenApp else {
			return
		}
		rescheduleUpload(for: taskRecord)
	}

	/// Whether this adapter registered the save without its report and the file still holds it. The file's modification date can't tell, because an app can give a later save the date of the earlier one.
	private nonisolated func holdsRecoveredEdit(_ itemMetadata: ItemMetadata, at url: URL) -> Bool {
		// Checked besides the contents, because a later save can have the same ones.
		guard let itemID = itemMetadata.id, let recoveredEdit = recoveredEdits.withLock({ $0[itemID]?[url.lastPathComponent] }), recoveredEdit.describesFile(at: url) else {
			return false
		}
		// The entry of a mapped file knows the sent contents only once the upload finished. Until then, the report starts another upload.
		return (try? cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.holdsUnreportedEdit(at: url)) == false
	}

	/// Call it after the registration, because only that decides which of the item's files is sent. Without an entry in `recoveredEdits`, the save's report uploads it once more, also over a later save under another name.
	///
	/// - Parameter url: A file whose save is left out, because it was reported.
	private nonisolated func rememberRecoveredEdit(ofItemWithID id: Int64, besides url: URL? = nil) {
		guard let cachedFile = try? cachedFileManager.getLocalCachedFileInfo(for: id), url.map({ !cachedFile.describesFile(at: $0) }) ?? true, let recoveredEdit = RecoveredEdit(registeredAs: cachedFile) else {
			return
		}
		recoveredEdits.withLock { $0[id, default: [:]][cachedFile.localURL.lastPathComponent] = recoveredEdit }
	}

	public nonisolated func retryUpload(for itemIdentifier: NSFileProviderItemIdentifier) {
		let upload: RegisteredUpload
		do {
			let itemID = try getCachedMetadata(for: itemIdentifier).id!
			guard let restartedUpload = try uploadTaskManager.restartUpload(forItemWithID: itemID) else {
				DDLogInfo("retryUpload - nothing to upload for identifier: \(itemIdentifier)")
				return
			}
			upload = restartedUpload
			// The restart can have registered a save whose report is still to come.
			rememberRecoveredEdit(ofItemWithID: itemID)
		} catch {
			// Records nothing, because a failed restart leaves the item as it was, with its Retry.
			DDLogError("retryUpload - failed for identifier: \(itemIdentifier) with \(error)")
			return
		}
		let item = FileProviderItem.item(from: upload.itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
		submit {
			self.signalUpdateUnlessDeletionIsPending(for: item)
			self.uploadFile(taskRecord: upload.taskRecord, itemIdentifier: itemIdentifier)
		}
	}

	/// Moves come first, because uploads and confirmations need the places that they settle. Uploads come before confirmations, because their recovery skips every item that a deletion record still hides. The confirmation then resumes the uploads of the items it restores, so no upload is started by both.
	public nonisolated func resumeInterruptedWork() {
		resumeInterruptedMoves()
		recoverStuckUploads()
		confirmInterruptedDeletions()
	}

	nonisolated func recoverStuckUploads() {
		trackFilesOnDisk()
		// Before `failInterruptedCreations()`, because an interrupted import can no longer be told apart once that gave it a record.
		registerUnreportedEdits()
		failInterruptedCreations()
		recoverActiveUploads()
		retryFailedUploads()
	}

	/// Every recovery that is already submitted goes first, so that its uploads don't count as abandoned.
	public nonisolated func continueUploads(_ options: UploadContinuationOptions) {
		submit {
			self.startWaitingUploads(options)
		}
	}

	/// Submits none of the uploads, because another call in between would count them as abandoned.
	private func startWaitingUploads(_ options: UploadContinuationOptions) {
		let taskRecords: [UploadTaskRecord]
		do {
			var waitingTaskRecords = try getTaskRecords(for: options)
			if options.contains(.abandoned), let uploadTimeKeeper {
				waitingTaskRecords += try uploadTimeKeeper.getAttemptsWithoutScheduledUpload(among: uploadTaskManager.getActiveUploadTaskRecords(), in: domainIdentifier)
			}
			taskRecords = waitingTaskRecords
		} catch {
			DDLogError("continueUploads - failed to get upload task records: \(error)")
			return
		}
		for taskRecord in taskRecords where !isHiddenOrUnknown(itemWithID: taskRecord.correspondingItem) {
			let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: taskRecord.correspondingItem)
			if let restartedTaskRecord = restartUpload(of: taskRecord) {
				uploadRecoveredEdit(restartedTaskRecord, itemIdentifier: itemIdentifier)
			}
			// Files can show the folder already, with the item's error.
			signalUpdate(forItemWithIdentifier: itemIdentifier)
		}
	}

	/// Leaves out `abandoned`, which only `UploadTimeKeeper` can tell.
	private nonisolated func getTaskRecords(for options: UploadContinuationOptions) throws -> [UploadTaskRecord] {
		var pauses = [UploadPauseError]()
		if options.contains(.outOfTime) {
			pauses.append(.outOfTime)
		}
		if options.contains(.needsOpenApp) {
			pauses.append(.needsOpenApp)
		}
		var taskRecords = try uploadTaskManager.getPausedUploadTaskRecords(with: pauses)
		if options.contains(.lostConnection) {
			taskRecords += try uploadTaskManager.getRetryableUploadTaskRecords()
		}
		return taskRecords
	}

	/// The save gives the process new time, which the uploads that ran out of it can use as well. One look is enough for all saves that arrive before it.
	private nonisolated func continueUploadsAfterSave() {
		guard uploadTimeKeeper != nil, !isContinuationSubmitted.withLock({ isSubmitted in
			defer { isSubmitted = true }
			return isSubmitted
		}) else {
			return
		}
		submit {
			self.isContinuationSubmitted.withLock { $0 = false }
			self.startWaitingUploads([.outOfTime, .lostConnection, .abandoned])
		}
	}

	/// Finds the files that nothing in the database describes. A failure hides their edits only until the next unlock.
	private nonisolated func trackFilesOnDisk() {
		do {
			try cachedFileManager.trackFilesOnDisk()
		} catch {
			DDLogError("trackFilesOnDisk - failed with \(error)")
		}
	}

	/// Finds the saves that were made while the vault was locked. Schedules nothing, because their items then have an active upload that `recoverActiveUploads()` picks up. If an item's upload needs the open app, its saves are only judged.
	private nonisolated func registerUnreportedEdits() {
		let itemIDs: [Int64]
		let idsNeedingOpenApp: Set<Int64>
		do {
			idsNeedingOpenApp = try Set(uploadTaskManager.getPausedUploadTaskRecords(with: [.needsOpenApp]).map(\.correspondingItem))
			itemIDs = try uploadTaskManager.getIDsOfItemsWithUnreportedEdits()
		} catch {
			DDLogError("registerUnreportedEdits - failed to get the items with unreported edits with \(error)")
			return
		}
		for itemID in itemIDs {
			do {
				// A file that an app has mapped for writing counts as edited until it was sent, so every unlock would start its upload again. Leaving it out loses no edit, because the upload reads the file only once it starts.
				guard !idsNeedingOpenApp.contains(itemID) else {
					try cachedFileManager.judgeUnreportedEdits(ofItemWithID: itemID)
					continue
				}
				guard try uploadTaskManager.restartUpload(forItemWithID: itemID) != nil else {
					continue
				}
				rememberRecoveredEdit(ofItemWithID: itemID)
				DDLogInfo("registerUnreportedEdits - registered an edit of item \(itemID)")
			} catch {
				// The edit still counts as unreported, so the next unlock finds it.
				DDLogError("registerUnreportedEdits - failed for item \(itemID) with \(error)")
			}
		}
	}

	/**
	 A folder creation, or a package file that was never registered for upload, has nothing that resumes it. While it counts as running, a listing leaves the cloud item of the same name out, so it is marked as failed instead.

	 - Parameter itemID: Limits the marking to the item and its descendants.
	 */
	private nonisolated func failInterruptedCreations(inside itemID: Int64? = nil) {
		var placeholders: [ItemMetadata]
		do {
			placeholders = try itemMetadataManager.getUnfinishedPlaceholdersWithoutUploadTask()
			if let itemID = itemID, !placeholders.isEmpty {
				let subtreeIDs = try Set(getIDsOfItemAndDescendants(ofItemWithID: itemID))
				placeholders = placeholders.filter { subtreeIDs.contains($0.id!) }
			}
		} catch {
			DDLogError("failInterruptedCreations - failed to get unfinished placeholders: \(error)")
			return
		}
		// An item that a pending deletion still hides is left to that deletion's restore.
		for itemMetadata in placeholders where !isHiddenOrUnknown(itemWithID: itemMetadata.id!) {
			DDLogInfo("failInterruptedCreations - marking the creation of item \(itemMetadata.id!) as failed")
			if itemMetadata.type == .folder {
				let folderID = itemMetadata.id!
				submit {
					self.markFolderAsUploadError(folderWithID: folderID, error: NSFileProviderError(.noSuchItem))
				}
			} else {
				recordUploadFailure(ofItemWithID: itemMetadata.id!)
			}
		}
	}

	private nonisolated func recoverActiveUploads() {
		let activeTaskRecords: [UploadTaskRecord]
		do {
			activeTaskRecords = try uploadTaskManager.getActiveUploadTaskRecords()
		} catch {
			DDLogError("recoverActiveUploads - failed to get active upload task records: \(error)")
			return
		}
		guard !activeTaskRecords.isEmpty else {
			return
		}
		DDLogInfo("recoverActiveUploads - found \(activeTaskRecords.count) stuck upload(s), attempting recovery")
		// An item whose deletion is pending keeps its record as it is, because the deletion's confirmation either removes the item or, when it restores it, reschedules the upload.
		for taskRecord in activeTaskRecords where !isHiddenOrUnknown(itemWithID: taskRecord.correspondingItem) {
			rescheduleUpload(for: taskRecord)
		}
	}

	/// Leaves out those that need the open app or another try by the user.
	private nonisolated func retryFailedUploads() {
		let retryableTaskRecords: [UploadTaskRecord]
		do {
			retryableTaskRecords = try getTaskRecords(for: [.outOfTime, .lostConnection])
		} catch {
			DDLogError("retryFailedUploads - failed to get retryable upload task records: \(error)")
			return
		}
		guard !retryableTaskRecords.isEmpty else {
			return
		}
		DDLogInfo("retryFailedUploads - found \(retryableTaskRecords.count) upload(s) that lost the connection or ran out of time, retrying")
		for taskRecord in retryableTaskRecords where !isHiddenOrUnknown(itemWithID: taskRecord.correspondingItem) {
			rescheduleUpload(for: taskRecord)
		}
	}

	private nonisolated func rescheduleUpload(for taskRecord: UploadTaskRecord) {
		if let restartedTaskRecord = restartUpload(of: taskRecord) {
			submitUpload(restartedTaskRecord)
		}
	}

	/// Changes nothing when the record is no longer the item's current one, because another adapter's upload can finish, or a save can replace it, at any time.
	///
	/// - Returns: The record of the upload to start.
	private nonisolated func restartUpload(of taskRecord: UploadTaskRecord) -> UploadTaskRecord? {
		let itemID = taskRecord.correspondingItem
		do {
			guard try itemMetadataManager.getCachedMetadata(for: itemID) != nil else {
				DDLogInfo("rescheduleUpload - no metadata for item \(itemID), removing orphaned task record")
				try uploadTaskManager.removeTaskRecord(for: itemID)
				return nil
			}
			// Refuses while the file that the record stands for exists.
			if let waitingUpload = try uploadTaskManager.registerWaitingEdit(forItemWithID: itemID) {
				DDLogInfo("rescheduleUpload - scheduling an edit of item \(itemID) that waited behind the upload")
				return waitingUpload.taskRecord
			}
			guard let localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: itemID) else {
				DDLogInfo("rescheduleUpload - no local cached file for item \(itemID), marking as error")
				recordUploadFailure(of: taskRecord)
				return nil
			}
			guard FileManager.default.fileExists(atPath: localCachedFileInfo.localURL.path) else {
				DDLogInfo("rescheduleUpload - local file missing for item \(itemID), marking as error")
				recordUploadFailure(of: taskRecord)
				return nil
			}
			guard let newTaskRecord = try uploadTaskManager.restartUpload(of: taskRecord)?.taskRecord else {
				DDLogInfo("rescheduleUpload - the upload of item \(itemID) finished or was replaced")
				return nil
			}
			DDLogInfo("rescheduleUpload - re-scheduling upload for item \(itemID)")
			return newTaskRecord
		} catch {
			DDLogError("rescheduleUpload - failed for item \(itemID) with \(error)")
			// A record with an error keeps it, because the next recovery looks for connectivity errors and pauses.
			recordUploadFailure(of: taskRecord, error: taskRecord.failedWithError ?? NSFileProviderError(.noSuchItem))
			return nil
		}
	}

	private nonisolated func submitUpload(_ taskRecord: UploadTaskRecord) {
		// Not only once the upload starts, because the report of the edit can arrive before that.
		rememberRecoveredEdit(ofItemWithID: taskRecord.correspondingItem)
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: taskRecord.correspondingItem)
		submit {
			self.uploadFile(taskRecord: taskRecord, itemIdentifier: itemIdentifier)
		}
	}

	/**
	 For a failure that belongs to no attempt. Creates the task record if the upload failed before it existed, because re-enumeration rebuilds the error from the record alone.

	 Without an error code, a task record counts as a running upload. It refuses the maintenance mode while the vault is unlocked. Once the vault is locked, it refuses a rename or move of the vault until the next unlock.

	 - Returns: `false` if the failure could not be recorded.
	 */
	@discardableResult
	private nonisolated func recordUploadFailure(ofItemWithID id: Int64, savedFileURL: URL? = nil) -> Bool {
		do {
			// Without metadata there is no task record left to mark, because deleting the item cascades to it.
			if let itemMetadata = try uploadTaskManager.recordFailure(forItemWithID: id, savedFileURL: savedFileURL, error: NSFileProviderError(.noSuchItem) as NSError) {
				signalUploadFailure(of: itemMetadata)
			}
			return true
		} catch {
			DDLogError("Marking the upload of item \(id) as failed itself failed with error: \(error)")
			return false
		}
	}

	/// Leaves the record of a later attempt alone, because this failure says nothing about that attempt.
	private nonisolated func recordUploadFailure(of taskRecord: UploadTaskRecord, error: Error = NSFileProviderError(.noSuchItem)) {
		do {
			guard let itemMetadata = try uploadTaskManager.recordFailure(of: taskRecord, error: error as NSError, finishedTransfer: nil) else {
				return
			}
			signalUploadFailure(of: itemMetadata)
		} catch {
			DDLogError("Marking the upload of item \(taskRecord.correspondingItem) as failed itself failed with error: \(error)")
		}
	}

	/// For an upload that ended with an error. One that `UploadTimeKeeper` cancelled is paused rather than failed.
	private func recordUploadFailure(of taskRecord: UploadTaskRecord, scheduledUpload: ScheduledUpload?) {
		guard let scheduledUpload, let pause = scheduledUpload.pause else {
			recordUploadFailure(of: taskRecord)
			return
		}
		if !scheduledUpload.isContinuedByAnotherUpload {
			recordUploadFailure(of: scheduledUpload.taskRecord, error: pause)
		}
	}

	private nonisolated func signalUploadFailure(of itemMetadata: ItemMetadata) {
		let item = FileProviderItem.item(from: itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
		submit {
			self.signalUpdateUnlessDeletionIsPending(for: item)
		}
	}

	/// Runs on the main actor in order with the admission of a deletion, so an upload of an item that a deletion hides by now is recorded as failed instead. A refused deletion then shows the item with Retry.
	func uploadFile(taskRecord: UploadTaskRecord, itemIdentifier: NSFileProviderItemIdentifier) {
		guard mayScheduleWork(onItemWithID: taskRecord.correspondingItem) else {
			recordUploadFailure(of: taskRecord)
			return
		}
		let workflow: Workflow<FileProviderItem>
		do {
			workflow = try createUploadWorkflow(taskRecord: taskRecord, itemIdentifier: itemIdentifier)
		} catch {
			DDLogError("Creating the upload for item \(taskRecord.correspondingItem) failed with error: \(error)")
			recordUploadFailure(of: taskRecord)
			return
		}
		startUpload(workflow, taskRecord: taskRecord, itemIdentifier: itemIdentifier)
	}

	/// Starts the upload of an edit that was registered without its report.
	private func uploadRecoveredEdit(_ taskRecord: UploadTaskRecord, itemIdentifier: NSFileProviderItemIdentifier) {
		rememberRecoveredEdit(ofItemWithID: taskRecord.correspondingItem)
		uploadFile(taskRecord: taskRecord, itemIdentifier: itemIdentifier)
	}

	private func startUpload(_ workflow: Workflow<FileProviderItem>, taskRecord: UploadTaskRecord, itemIdentifier: NSFileProviderItemIdentifier) {
		startWorkflow(workflow, for: itemIdentifier, onSuccess: { item in
			self.handleFinishedUpload(of: item)
		}, onFailure: { _ in
			self.recordUploadFailure(of: taskRecord, scheduledUpload: workflow.scheduledUpload)
		})
	}

	/// Also called for an upload whose failure is recorded. Its record then lets no edit under another name go first, unless its own file is gone.
	private func handleFinishedUpload(of item: FileProviderItem) {
		signalUpdateUnlessDeletionIsPending(for: item)
		let itemID = item.metadata.id!
		do {
			guard let upload = try uploadTaskManager.registerWaitingEdit(forItemWithID: itemID) else {
				return
			}
			DDLogInfo("Uploading an edit of item \(itemID) that waited for the upload of another file")
			signalUpdateUnlessDeletionIsPending(for: FileProviderItem.item(from: upload.itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager))
			uploadRecoveredEdit(upload.taskRecord, itemIdentifier: item.itemIdentifier)
		} catch {
			// The edit still waits, so the next unlock finds it.
			DDLogError("Registering an edit of item \(itemID) that waited for the upload of another file failed with \(error)")
		}
	}

	private func createUploadWorkflow(taskRecord: UploadTaskRecord, itemIdentifier: NSFileProviderItemIdentifier) throws -> Workflow<FileProviderItem> {
		var task = try uploadTaskManager.getTask(for: taskRecord, onURLSessionTaskCreation: makeTaskRegistrationHook(for: itemIdentifier, taskName: "URLSessionUploadTask"))
		if let uploadTimeKeeper {
			let vault = ScheduledUpload.Vault(domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, signalPause: signalUploadFailure(of:))
			task.scheduledUpload = ScheduledUpload(taskRecord: taskRecord, vault: vault, timeKeeper: uploadTimeKeeper)
		}
		return try workflowFactory.createWorkflow(for: task)
	}

	/// Returns `nil` when the save has to wait and the edit that goes first already has its record. A returned record can also belong to an earlier edit under another name.
	nonisolated func registerFileInUploadQueue(with localURL: URL, itemMetadata: ItemMetadata) throws -> UploadTaskRecord? {
		do {
			return try registerFileInUploadQueueWithoutRecordingFailure(with: localURL, itemMetadata: itemMetadata)
		} catch {
			keepRetry(ofItemWithID: itemMetadata.id!, savedFileURL: localURL)
			throw error
		}
	}

	/// For an item without a record, the maintenance mode refuses both the registration and the record of its failure. Such an item is marked as uploading instead, which offers Retry as well. An item with a record keeps the status that belongs to it.
	private nonisolated func keepRetry(ofItemWithID id: Int64, savedFileURL: URL) {
		guard !recordUploadFailure(ofItemWithID: id, savedFileURL: savedFileURL) else {
			return
		}
		do {
			guard try uploadTaskManager.getTaskRecord(for: id) == nil else {
				return
			}
			try itemMetadataManager.setStatusCode(to: .isUploading, forItemWithID: id)
		} catch {
			DDLogError("Marking item \(id) as uploading failed with error: \(error)")
		}
	}

	/// A failure leaves the item's record and status as they were, so the caller has to record it or remove the item.
	private nonisolated func registerFileInUploadQueueWithoutRecordingFailure(with localURL: URL, itemMetadata: ItemMetadata) throws -> UploadTaskRecord? {
		precondition(localURL.isFileURL)
		precondition(itemMetadata.type == .file)

		do {
			let lastModifiedDate = try lastModifiedDateOfItem(at: localURL)
			return try uploadTaskManager.registerUpload(forItemWithID: itemMetadata.id!, localURL: localURL, lastModifiedDate: lastModifiedDate)?.taskRecord
		} catch {
			DDLogError("Register file in upload queue for item \(itemMetadata.id ?? -1) failed with \(error)")
			throw NSFileProviderError(.noSuchItem)
		}
	}

	private nonisolated func lastModifiedDateOfItem(at url: URL) throws -> Date? {
		var fileManagerError: NSError?
		var fileCoordinatorError: NSError?
		var lastModifiedDate: Date?
		makeFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &fileCoordinatorError) { _ in
			do {
				let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
				lastModifiedDate = attributes[FileAttributeKey.modificationDate] as? Date
			} catch let error as NSError {
				fileManagerError = error as NSError
			}
		}
		if let error = fileManagerError ?? fileCoordinatorError {
			throw error
		}
		return lastModifiedDate
	}

	// MARK: Create Directory

	public nonisolated func createDirectory(withName directoryName: String, inParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		submit {
			let placeholderItem: FileProviderItem
			do {
				placeholderItem = try self.createPlaceholderItemForFolder(withName: directoryName, in: parentItemIdentifier)
			} catch {
				return completionHandler(nil, error)
			}

			let workflow: Workflow<FileProviderItem>
			do {
				let cloudPath = try self.itemMetadataManager.getCloudPath(for: placeholderItem.metadata.id!)
				let task = FolderCreationTask(itemMetadata: placeholderItem.metadata, cloudPath: cloudPath)
				workflow = try self.workflowFactory.createWorkflow(for: task)
			} catch {
				self.rollBackLocalImport(of: placeholderItem.metadata)
				return completionHandler(nil, error)
			}
			completionHandler(placeholderItem, nil)
			let folderID = placeholderItem.metadata.id!
			self.startWorkflow(workflow, for: placeholderItem.itemIdentifier, onFailure: { error in
				self.markFolderAsUploadError(folderWithID: folderID, error: error)
			})
		}
	}

	// MARK: Move Item

	public nonisolated func renameItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toName itemName: String, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		submit {
			self.moveItem(withIdentifier: itemIdentifier, toParentItemWithIdentifier: nil, newName: itemName, completionHandler: completionHandler)
		}
	}

	public nonisolated func reparentItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, newName: String?, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		submit {
			self.moveItem(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: newName, completionHandler: completionHandler)
		}
	}

	private func moveItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier?, newName: String?, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		let refuse = { (error: Error) in
			self.refuseWaitingDeletions(ofFoldersAboveItemWithIdentifier: itemIdentifier, movedTo: parentItemIdentifier)
			completionHandler(nil, error)
		}
		do {
			// Before the admission, because the move that this one waits for can still need the leftover lock.
			if try hasUnsettledMove(ofItemWithIdentifier: itemIdentifier) {
				try startWaitingMove(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: newName, completionHandler: completionHandler)
				return
			}
		} catch {
			return refuse(error)
		}
		runAdmittedFolderOperation(forItemWithIdentifier: itemIdentifier, lockError: MoveLeftoverLockError.folderMoveLocked(name:), onError: refuse, operation: {
			// Another move of the folder can have waited for its admission ahead of this one.
			if try self.hasUnsettledMove(ofItemWithIdentifier: itemIdentifier) {
				try self.startWaitingMove(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: newName, completionHandler: completionHandler)
			} else {
				try self.moveItemAndStartWorkflow(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: newName, completionHandler: completionHandler)
			}
		})
	}

	/// For a move that was refused before it got its locks. No recorded deletion waits for such a move, but a deletion that still waits for its own admission can have been requested after the move.
	private func refuseWaitingDeletions(ofFoldersAboveItemWithIdentifier itemIdentifier: NSFileProviderItemIdentifier, movedTo parentItemIdentifier: NSFileProviderItemIdentifier?) {
		do {
			let itemID = try convertFileProviderItemIdentifierToInt64(itemIdentifier)
			guard let parentItemIdentifier = parentItemIdentifier, let itemMetadata = try itemMetadataManager.getCachedMetadata(for: itemID), try itemMetadata.parentID != convertFileProviderItemIdentifierToInt64(parentItemIdentifier) else {
				return
			}
			try waitingDeletions.refuse(ofItemsWithIDs: itemMetadataManager.getLockScope(ofItemWithID: itemID).folderIDs)
		} catch {
			DDLogError("Refusing the waiting deletions of the folders above item \(itemIdentifier) failed with \(error)")
		}
	}

	/// Whether a move of the item is running or waits for its turn, or whether one left its record behind.
	private func hasUnsettledMove(ofItemWithIdentifier itemIdentifier: NSFileProviderItemIdentifier) throws -> Bool {
		let id = try convertFileProviderItemIdentifierToInt64(itemIdentifier)
		return try workflowFactory.dependencyFactory.hasMove(ofItemWithID: id) || reparentTaskManager.getTaskRecord(for: id) != nil
	}

	/// Reports to `completionHandler` only on success, so that its caller reports a thrown error.
	private func moveItemAndStartWorkflow(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier?, newName: String?, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void) throws {
		let itemMetadata = try getCachedMetadata(for: itemIdentifier)
		let targetPlace = try getTargetPlace(of: itemMetadata, movedToParentItemWithIdentifier: parentItemIdentifier, newName: newName)
		// Before the admission, so that nothing can fail once the move is recorded.
		let workflowDependency = try workflowFactory.createDependency(forMoveOfItemWithID: itemMetadata.id!, to: targetPlace, changeKind: .move)
		let result: MoveItemLocallyResult
		do {
			result = try moveItemLocally(itemMetadata, to: targetPlace)
		} catch {
			workflowDependency.notifyDependents()
			throw error
		}
		startWorkflow(of: result, dependency: workflowDependency, completionHandler: completionHandler)
	}

	/**
	 Takes the move's place in the lock graph at once, and admits the move once every earlier move of the item has ended.

	 The target is fixed now, but where the move starts depends on how the earlier ones end. A target that is visibly taken is refused at once, unless the item itself shows there, because an earlier move can still fail or get another name.

	 Reports to `completionHandler` only once the wait is over, so that its caller reports a thrown error.
	 */
	private func startWaitingMove(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier?, newName: String?, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) throws {
		let itemMetadata = try getCachedMetadata(for: itemIdentifier)
		let itemID = itemMetadata.id!
		let targetPlace = try getTargetPlace(of: itemMetadata, movedToParentItemWithIdentifier: parentItemIdentifier, newName: newName)
		if itemMetadata.place != targetPlace {
			_ = try getCheckedCloudPaths(of: itemMetadata, movedTo: targetPlace)
		}
		let workflowDependency = try workflowFactory.createDependency(forMoveOfItemWithID: itemID, to: targetPlace, changeKind: .moveWithoutOwnRecord)
		DDLogInfo("Lock \(workflowDependency.lockNumber) (another move of item \(itemID)) waits for \(workflowDependency.predecessorDescription) before its admission")
		start(for: itemIdentifier) {
			do {
				try await workflowDependency.awaitPreconditions()
				try await self.settleLeftoverMove(ofItemWithID: itemID, heldLocks: workflowDependency)
				try await self.admitWaitingMove(ofItemWithID: itemID, to: targetPlace, dependency: workflowDependency, completionHandler: completionHandler)
			} catch {
				self.cancelDeletions(ofFoldersAboveItemWithID: itemID, movedTo: targetPlace.parentID)
				DDLogInfo("Lock \(workflowDependency.lockNumber) released, because the move was refused")
				workflowDependency.notifyDependents()
				completionHandler(nil, error)
			}
		}
	}

	/// Keeps an item that a refused move was to take out of a folder whose deletion waits for that move.
	private func cancelDeletions(ofFoldersAboveItemWithID itemID: Int64, movedTo targetFolderID: Int64) {
		do {
			guard let itemMetadata = try itemMetadataManager.getCachedMetadata(for: itemID), try deletionTaskManager.getTaskRecord(for: itemID) == nil else {
				return
			}
			let keptItems = try reparentTaskManager.cancelDeletions(ofFolderWithID: itemMetadata.parentID, leftFor: targetFolderID)
			waitingDeletions.refuse(ofItemsWithIDs: keptItems.ids)
			showItems(ofCancelledDeletions: keptItems.cancelledDeletions)
		} catch {
			DDLogError("Canceling the deletions of the folders above item \(itemID) failed with \(error)")
		}
	}

	/// A record that is still there once the item's locks are held belongs to no running move. Another move would overwrite it, and with it the place where the cloud holds the item.
	private func settleLeftoverMove(ofItemWithID itemID: Int64, heldLocks: WorkflowDependency) async throws {
		guard let taskRecord = try reparentTaskManager.getTaskRecord(for: itemID), let itemMetadata = try itemMetadataManager.getCachedMetadata(for: itemID) else {
			return
		}
		let reparentTask = ReparentTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: taskRecord.sourceCloudPath, isInterrupted: true)
		do {
			let item = try await scheduler.schedule(workflowFactory.createWorkflow(forLeftoverMove: reparentTask, heldLocks: heldLocks, onDeletionsCancelled: showItems(ofCancelledDeletions:)))
			signalMoveOutcome(item, of: taskRecord)
		} catch {
			DDLogError("Settling the leftover move of item \(itemID) failed with \(error)")
			requestRelistOfFolders(of: taskRecord)
			guard try reparentTaskManager.getTaskRecord(for: itemID) == nil else {
				throw error
			}
		}
	}

	/// Waits for the admission of the leftover lock only now, because the earlier moves of the item needed that lock. Reports to `completionHandler` and hands the locks on or releases them, unless it throws.
	private func admitWaitingMove(ofItemWithID itemID: Int64, to targetPlace: ItemPlace, dependency: WorkflowDependency, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) async throws {
		let admit = {
			let itemMetadata = try self.getMetadataOfUndeletedItem(withID: itemID)
			guard itemMetadata.place != targetPlace else {
				DDLogInfo("Lock \(dependency.lockNumber) released, because item \(itemID) already is where the move takes it")
				dependency.notifyDependents()
				completionHandler(self.makeItem(from: itemMetadata), nil)
				return
			}
			try self.startWorkflow(of: self.moveItemLocally(itemMetadata, to: targetPlace), dependency: dependency, completionHandler: completionHandler)
		}
		if let admission = try reserveMoveLeftoverAdmission(for: getMetadataOfUndeletedItem(withID: itemID)) {
			try await run(admit, with: admission, lockError: MoveLeftoverLockError.folderMoveLocked(name:))
		} else {
			try admit()
		}
	}

	/// Unlike `getCachedMetadata(for:)`, finds an item that only the deletion of a folder above it hides. Such a deletion waits for the move that this lookup is for, so the item can still leave the folder.
	private func getMetadataOfUndeletedItem(withID id: Int64) throws -> ItemMetadata {
		guard let itemMetadata = try itemMetadataManager.getCachedMetadata(for: id), try deletionTaskManager.getTaskRecord(for: id) == nil else {
			throw NSFileProviderError(.noSuchItem)
		}
		return itemMetadata
	}

	private func startWorkflow(of move: MoveItemLocallyResult, dependency: WorkflowDependency, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void) {
		completionHandler(move.item, nil)
		startWorkflow(of: move.reparentTask, dependency: dependency)
	}

	private func startWorkflow(of reparentTask: ReparentTask, dependency: WorkflowDependency, onEnd: (@MainActor () -> Void)? = nil) {
		let taskRecord = reparentTask.taskRecord
		let workflow = workflowFactory.createWorkflow(for: reparentTask, dependency: dependency, onDeletionsCancelled: showItems(ofCancelledDeletions:))
		startWorkflow(workflow, for: convertIDToItemIdentifier(taskRecord.correspondingItem), onSuccess: { item in
			self.signalMoveOutcome(item, of: taskRecord)
			onEnd?()
		}, onFailure: { _ in
			self.requestRelistOfFolders(of: taskRecord)
			onEnd?()
		})
	}

	/**
	 Shows the items again whose deletion the end of a move canceled, and resumes the uploads in them.

	 A deletion or confirmation that waits for the move finds its record gone and restores its item itself. Nothing else restores the item of a record whose confirmation hasn't started.
	 */
	private nonisolated func showItems(ofCancelledDeletions taskRecords: [DeletionTaskRecord]) {
		// Submitted before the move releases its locks, so a deletion that waits for them is still registered.
		submit {
			for taskRecord in taskRecords where !self.workflowFactory.dependencyFactory.hasDeletion(ofItemWithID: taskRecord.correspondingItem) {
				self.restoreItem(withIdentifier: self.convertIDToItemIdentifier(taskRecord.correspondingItem), afterInterruptedDeletion: taskRecord)
			}
		}
	}

	/**
	 A move across folders also tells the source, because a download that finished right before the move was admitted can still signal the item there. When the item isn't where the move was asked to take it, both folders are listed again, because a listing during the move counted on its success.

	 While a deletion of the item or an ancestor is pending or has finished, the item itself is not signalled, because the deletion already removed it from Files. The source is still listed again. When a refused move put the item back there, the deletion fails and shows it again.
	 */
	private func signalMoveOutcome(_ item: FileProviderItem, of taskRecord: ReparentTaskRecord) {
		let isHiddenOrGone = isHiddenOrGone(item.metadata)
		if !isHiddenOrGone {
			if item.metadata.parentID != taskRecord.oldParentID {
				notificator?.signalUpdate(for: item, alsoNotifying: [convertIDToItemIdentifier(taskRecord.oldParentID)])
			} else {
				notificator?.signalUpdate(for: item)
			}
		}
		if item.metadata.place != taskRecord.targetPlace {
			requestRelistOfFolders(of: taskRecord)
		} else if isHiddenOrGone {
			notificator?.requestRelist(of: [convertIDToItemIdentifier(taskRecord.oldParentID)])
		}
	}

	/// Lets the cloud decide where the item shows after a move that didn't end as requested.
	private func requestRelistOfFolders(of taskRecord: ReparentTaskRecord) {
		notificator?.requestRelist(of: [convertIDToItemIdentifier(taskRecord.oldParentID), convertIDToItemIdentifier(taskRecord.newParentID)])
	}

	/**
	 Settles the moves that an earlier process or adapter left behind, in the order in which they were admitted.

	 Each waits for the work that an evicted adapter still does on its item, also for the move itself, and does nothing if that one has ended the record. A record that can't be read or locked stays, and the next move of its item or the next unlock settles it.
	 */
	nonisolated func resumeInterruptedMoves() {
		let taskRecords: [ReparentTaskRecord]
		do {
			taskRecords = try reparentTaskManager.getInterruptedMoves()
		} catch {
			DDLogError("resumeInterruptedMoves - failed to get reparent task records: \(error)")
			return
		}
		guard !taskRecords.isEmpty else {
			return
		}
		DDLogInfo("resumeInterruptedMoves - found \(taskRecords.count) interrupted move(s)")
		// The recovery of the uploads skips what a deletion hides, and the move can put the item back into a folder that isn't being deleted.
		let skippedItemIDs = Set(taskRecords.map(\.correspondingItem).filter(isHiddenOrUnknown(itemWithID:)))
		submit {
			for taskRecord in taskRecords {
				let itemID = taskRecord.correspondingItem
				self.resumeMove(taskRecord, onEnd: {
					if skippedItemIDs.contains(itemID) {
						self.recoverInterruptedWork(inside: itemID)
					}
				})
			}
		}
	}

	/// - Parameter onEnd: Called whatever became of the move, because an evicted adapter or the end of another move can have put the item back. Not called if the item has no row, because nothing is left to recover then.
	private func resumeMove(_ taskRecord: ReparentTaskRecord, onEnd: @escaping @MainActor () -> Void) {
		do {
			guard let itemMetadata = try itemMetadataManager.getCachedMetadata(for: taskRecord.correspondingItem) else {
				return
			}
			let reparentTask = ReparentTask(taskRecord: taskRecord, itemMetadata: itemMetadata, cloudPath: taskRecord.sourceCloudPath, isInterrupted: true)
			let workflowDependency = try workflowFactory.createDependency(forMoveOfItemWithID: taskRecord.correspondingItem, to: taskRecord.targetPlace, changeKind: .moveWithoutOwnRecord)
			startWorkflow(of: reparentTask, dependency: workflowDependency, onEnd: onEnd)
		} catch {
			DDLogError("Settling the interrupted move of item \(taskRecord.correspondingItem) failed with \(error)")
			onEnd()
		}
	}

	/**
	 Moves the item only locally.

	 The move only takes place in the database and the file is not moved or renamed on the local file system.

	 This ensures that previously triggered uploads, that are currently pending, do not use the wrong local URL.

	 In addition, the exact name of the item via the local URL is not further relevant (for us), since we determine the names of the items via the database.

	 - Precondition: The item is stored in the database and not lost.
	 - Postcondition: The `ItemMetadata` entry in the database has the name and the parent of `targetPlace`.
	 - Postcondition: A `ReparentTask` was created for the item in the same write that moved its row, and nothing that can fail runs after that write.
	 */
	func moveItemLocally(_ itemMetadata: ItemMetadata, to targetPlace: ItemPlace) throws -> MoveItemLocallyResult {
		let cloudPaths = try getCheckedCloudPaths(of: itemMetadata, movedTo: targetPlace)
		let reparentTask = try reparentTaskManager.admitMove(itemMetadata, sourceCloudPath: cloudPaths.source, targetCloudPath: cloudPaths.target, newParentID: targetPlace.parentID, newName: targetPlace.name)
		return MoveItemLocallyResult(item: makeItem(from: reparentTask.itemMetadata), reparentTask: reparentTask)
	}

	/// Throws what refuses the move before it is admitted.
	private func getCheckedCloudPaths(of itemMetadata: ItemMetadata, movedTo targetPlace: ItemPlace) throws -> (source: CloudPath, target: CloudPath) {
		guard try !itemMetadataManager.isLost(itemWithID: itemMetadata.id!) else {
			// `noSuchItem` could make Files drop the folder that holds the unsent edit.
			throw CocoaError(.fileWriteNoPermission)
		}
		let sourceCloudPath = try itemMetadataManager.getCloudPath(for: itemMetadata.id!)
		let targetCloudPath = try getCloudPathForPlaceholderItem(withName: targetPlace.name, in: targetPlace.parentID)
		if itemMetadata.type == .folder, targetCloudPath.deletingLastPathComponent().contains(sourceCloudPath) {
			throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: LocalizedString.getValue("fileProvider.error.moveIntoOwnSubfolder"), NSLocalizedFailureReasonErrorKey: ""])
		}
		if try !collidesOnlyWithItself(itemMetadata, renamedTo: targetPlace.name, in: targetPlace.parentID) {
			try checkLocalItemCollision(for: targetCloudPath)
		}
		return (sourceCloudPath, targetCloudPath)
	}

	private func makeItem(from itemMetadata: ItemMetadata) -> FileProviderItem {
		return FileProviderItem.item(from: itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
	}

	/// What the request leaves out stays as the row has it.
	func getTargetPlace(of itemMetadata: ItemMetadata, movedToParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier?, newName: String?) throws -> ItemPlace {
		let parentID = try parentItemIdentifier.map(convertFileProviderItemIdentifierToInt64) ?? itemMetadata.parentID
		guard let newName = newName else {
			return ItemPlace(parentID: parentID, name: itemMetadata.name)
		}
		try validateItemName(newName)
		// Normalize to NFC — iOS URLs use NFD, and SQLite compares bytes, not Unicode equivalence.
		return ItemPlace(parentID: parentID, name: newName.nfcNormalized())
	}

	/// The collision check also matches by case, so it finds the item itself when only the case of its name changes. Another item that shares the name by case is still a collision.
	private func collidesOnlyWithItself(_ itemMetadata: ItemMetadata, renamedTo name: String, in parentID: Int64) throws -> Bool {
		guard parentID == itemMetadata.parentID, name != itemMetadata.name, name.lowercased() == itemMetadata.name.lowercased() else {
			return false
		}
		return try itemMetadataManager.getCachedMetadata(withParentID: parentID, matching: [name]).allSatisfy { $0.id == itemMetadata.id }
	}

	func validateItemName(_ name: String) throws {
		do {
			try ItemNameValidator.validateName(name)
		} catch let error as ItemNameValidatorError {
			throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSLocalizedDescriptionKey: error.localizedDescription, NSLocalizedFailureReasonErrorKey: ""])
		}
	}

	// MARK: Delete Item

	public nonisolated func deleteItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (Error?) -> Void) {
		// Both before the submission, because a listing can bring a lost folder back, and a failed move an item of the folder, while the deletion waits for the main actor or its admission.
		let wasLostWhenRequested = Result { try itemMetadataManager.isLost(itemWithID: convertFileProviderItemIdentifierToInt64(itemIdentifier)) }
		let waitingDeletionID = (try? convertFileProviderItemIdentifierToInt64(itemIdentifier)).map(waitingDeletions.add(ofItemWithID:))
		submit {
			self.runAdmittedFolderOperation(forItemWithIdentifier: itemIdentifier, lockError: MoveLeftoverLockError.folderDeletionLocked(name:), onError: { error in
				if let waitingDeletionID = waitingDeletionID {
					self.waitingDeletions.remove(waitingDeletionID)
				}
				self.reportDeletionFailure(error, completionHandler: completionHandler)
			}, operation: {
				try self.checkThatDeletionWasNotRefused(waitingDeletionID, ofItemWithIdentifier: itemIdentifier)
				try self.deleteItemAndStartWorkflow(withIdentifier: itemIdentifier, wasLostWhenRequested: wasLostWhenRequested.get(), completionHandler: completionHandler)
			})
		}
	}

	/// A deletion without a record can't be canceled the way an admitted one is.
	private func checkThatDeletionWasNotRefused(_ waitingDeletionID: UUID?, ofItemWithIdentifier itemIdentifier: NSFileProviderItemIdentifier) throws {
		guard let waitingDeletionID = waitingDeletionID, waitingDeletions.remove(waitingDeletionID) else {
			return
		}
		DDLogInfo("Refused to delete item \(itemIdentifier), because a move out of it failed while the deletion waited")
		// For an error outside the Cocoa and File Provider domains, Files on iOS 27.3 claims that it couldn't communicate with a helper application. It shows a text only if the failure reason isn't empty.
		throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: LocalizedString.getValue("fileProvider.error.deletionRefused.title"), NSLocalizedFailureReasonErrorKey: LocalizedString.getValue("fileProvider.error.deletionRefused.message")])
	}

	/// Reports to `completionHandler` only on success, so that its caller reports a thrown error.
	private func deleteItemAndStartWorkflow(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, wasLostWhenRequested: Bool, completionHandler: @Sendable (Error?) -> Void) throws {
		// Before the admission, so that nothing can fail once the deletion is recorded.
		let workflowDependency = try workflowFactory.createDependency(forDeletionOfItemWithID: convertFileProviderItemIdentifierToInt64(itemIdentifier))
		let result: DeleteItemLocallyResult
		do {
			result = try deleteItemLocally(withIdentifier: itemIdentifier, wasLostWhenRequested: wasLostWhenRequested)
		} catch {
			workflowDependency.notifyDependents()
			throw error
		}
		let taskRecord = result.deletionTask.taskRecord
		let workflow = workflowFactory.createWorkflow(for: result.deletionTask, dependency: workflowDependency)
		// Files drops the item and everything below it. The finished deletion forgets the rows it removes, which can include a child that a refused move put back meanwhile.
		// Only now, because Files keeps a refused item and may still need its pending updates.
		forgetItems([taskRecord.correspondingItem] + result.descendantIDs)
		completionHandler(nil)
		start(for: itemIdentifier) {
			do {
				try await self.scheduler.schedule(workflow)
				DDLogVerbose("DeleteItem success")
				if wasLostWhenRequested {
					// The folder can be back with an item of that name, which a listing leaves out while the deletion is pending.
					self.notificator?.requestRelist(of: [self.convertIDToItemIdentifier(taskRecord.parentID)])
				}
			} catch {
				DDLogError("DeleteItem failed with \(error)")
				self.restoreItem(withIdentifier: itemIdentifier, afterFailedDeletion: taskRecord)
			}
			InFlightDeletions.shared.release(itemID: taskRecord.correspondingItem, in: self.domainIdentifier)
		}
	}

	private func reportDeletionFailure(_ error: Error, completionHandler: @Sendable (Error?) -> Void) {
		let error = error as NSError
		if error.domain == NSFileProviderErrorDomain, error.code == NSFileProviderError.noSuchItem.rawValue {
			DDLogInfo("Delete Item called for nonexistent item")
			completionHandler(nil)
			return
		}
		completionHandler(error)
	}

	/**
	 Deletion tasks are never retried, and a pending record hides the item and everything below it until the next adapter creation confirms the deletion. Restoring it now shows the item again at once, with its rows and cached files untouched, because those are removed only after the cloud delete succeeded.

	 When the item left the position it was deleted at, the record also hid the other item that holds that position, so its folder is listed again once the record is gone. A folder is listed again too, because Files dropped its contents together with it.

	 Also fails the interrupted creations and resumes the uploads in and below the item that were interrupted, lost the connection or ran out of time, because stuck upload recovery skips them while the item is hidden.
	 */
	private func restoreItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, afterFailedDeletion taskRecord: DeletionTaskRecord) {
		do {
			try deletionTaskManager.removeTaskRecord(taskRecord)
			let itemMetadata = try getCachedMetadata(for: itemIdentifier)
			// Before the row update, so that the folders are listed again even when that update or rebuilding the item throws.
			if !taskRecord.matchesPosition(of: itemMetadata) {
				notificator?.requestRelist(of: [convertIDToItemIdentifier(taskRecord.parentID)])
			}
			if itemMetadata.type == .folder {
				notificator?.requestRelist(of: [itemIdentifier])
			}
			// A listing during the deletion flagged the row as maybe outdated, so its cleanup would remove the restored item.
			try itemMetadataManager.clearMaybeOutdatedFlag(forItemWithID: taskRecord.correspondingItem)
			try notificator?.signalUpdate(for: item(for: itemIdentifier))
		} catch {
			DDLogError("Restoring item \(itemIdentifier) after its failed deletion failed with error: \(error)")
		}
		recoverInterruptedWork(inside: taskRecord.correspondingItem)
	}

	/**
	 Admits the deletion of the item by recording it, which hides the item and everything below it.

	 Removes nothing: the rows and cached files of the item and its descendants stay until its `DeletionTask` has run, so that a failed deletion brings everything back as it was.

	 - Postcondition: A `DeletionTask` was created for the passed `itemIdentifier`, and nothing that can fail runs after it.
	 - Postcondition: The deletion holds a claim in `InFlightDeletions`, which the caller releases once the deletion's workflow ends.
	 - Returns: The task and the ids of the item's descendants as they were at admission.
	 */
	func deleteItemLocally(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, wasLostWhenRequested: Bool) throws -> DeleteItemLocallyResult {
		let itemMetadata = try getCachedMetadata(for: itemIdentifier)
		let itemID = itemMetadata.id!
		let cloudPath = try itemMetadataManager.getCloudPath(for: itemID)
		let descendantIDs = try itemMetadata.type == .folder ? itemMetadataManager.getIDsOfDescendants(ofFolderWithID: itemID) : []
		// Before the record, so that an adapter created meanwhile never finds a record that is not registered. A claim held elsewhere belongs to a deletion or confirmation still running for the item, and Files has to keep the item, which `noSuchItem` would make it drop.
		guard InFlightDeletions.shared.claim(itemID: itemID, in: domainIdentifier) else {
			throw FileProviderAdapterError.deletionInProgress
		}
		do {
			var deletionTask = try deletionTaskManager.createTask(for: itemMetadata, cloudPath: cloudPath)
			deletionTask.wasLostWhenRequested = wasLostWhenRequested
			return DeleteItemLocallyResult(deletionTask: deletionTask, descendantIDs: descendantIDs)
		} catch {
			InFlightDeletions.shared.release(itemID: itemID, in: domainIdentifier)
			throw error
		}
	}

	/**
	 Checks the deletion records that an earlier process or adapter left behind against the cloud.

	 Reads the records before any request can reach the adapter, so that none of them comes from a deletion admitted on this adapter. A record whose workflow still runs in this process, behind a force lock for example, is left to that workflow. The item stays hidden until its check ends. An item the cloud no longer holds is removed locally, and one it still holds, or one that cannot be checked, is restored and its folder listed again.
	 */
	nonisolated func confirmInterruptedDeletions() {
		let taskRecords: [DeletionTaskRecord]
		do {
			taskRecords = try deletionTaskManager.getAllTaskRecords()
		} catch {
			DDLogError("confirmInterruptedDeletions - failed to get deletion task records: \(error)")
			return
		}
		for taskRecord in taskRecords where InFlightDeletions.shared.claim(itemID: taskRecord.correspondingItem, in: domainIdentifier) {
			submit {
				self.startConfirmation(of: taskRecord)
			}
		}
	}

	private func startConfirmation(of taskRecord: DeletionTaskRecord) {
		let itemIdentifier = convertIDToItemIdentifier(taskRecord.correspondingItem)
		let workflow: Workflow<Void>
		do {
			// The snapshot was read before the claim, so an older adapter's workflow can have restored the item and released it in between. The end of a move can have canceled the deletion as well, see `showItems(ofCancelledDeletions:)`.
			guard let confirmationTask = try deletionTaskManager.getConfirmationTask(for: taskRecord) else {
				InFlightDeletions.shared.release(itemID: taskRecord.correspondingItem, in: domainIdentifier)
				return
			}
			let workflowDependency = try workflowFactory.createDependency(forDeletionOfItemWithID: taskRecord.correspondingItem)
			workflow = workflowFactory.createWorkflow(for: confirmationTask, dependency: workflowDependency)
		} catch {
			DDLogError("Confirming the deletion of item \(taskRecord.correspondingItem) failed with error: \(error)")
			restoreItem(withIdentifier: itemIdentifier, afterInterruptedDeletion: taskRecord)
			InFlightDeletions.shared.release(itemID: taskRecord.correspondingItem, in: domainIdentifier)
			return
		}
		start(for: itemIdentifier) {
			do {
				try await self.scheduler.schedule(workflow)
			} catch {
				DDLogError("Deletion of item \(taskRecord.correspondingItem) was not confirmed: \(error)")
				self.restoreItem(withIdentifier: itemIdentifier, afterInterruptedDeletion: taskRecord)
			}
			InFlightDeletions.shared.release(itemID: taskRecord.correspondingItem, in: self.domainIdentifier)
		}
	}

	/// Lists the folder again, because Files removed the item in an earlier run.
	private func restoreItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, afterInterruptedDeletion taskRecord: DeletionTaskRecord) {
		restoreItem(withIdentifier: itemIdentifier, afterFailedDeletion: taskRecord)
		notificator?.requestRelist(of: [convertIDToItemIdentifier(taskRecord.parentID)])
	}

	/// For an item that a deletion hid from the recovery at the unlock. Skips what a deletion still hides.
	private nonisolated func recoverInterruptedWork(inside itemID: Int64) {
		failInterruptedCreations(inside: itemID)
		rescheduleInterruptedUploads(inside: itemID)
	}

	private nonisolated func rescheduleInterruptedUploads(inside itemID: Int64) {
		do {
			let subtreeIDs = try Set(getIDsOfItemAndDescendants(ofItemWithID: itemID))
			guard !subtreeIDs.isEmpty else {
				return
			}
			// Matched in memory rather than looked up per item, because a subtree can hold more items than SQLite binds parameters in one statement.
			let taskRecords = try (uploadTaskManager.getActiveUploadTaskRecords() + getTaskRecords(for: [.outOfTime, .lostConnection])).filter { subtreeIDs.contains($0.correspondingItem) }
			// An item that another pending deletion still hides is left to that deletion's restore.
			for taskRecord in taskRecords where !isHiddenOrUnknown(itemWithID: taskRecord.correspondingItem) {
				rescheduleUpload(for: taskRecord)
			}
		} catch {
			DDLogError("Rescheduling the uploads inside restored item \(itemID) failed with error: \(error)")
		}
	}

	private nonisolated func getIDsOfItemAndDescendants(ofItemWithID itemID: Int64) throws -> [Int64] {
		guard let itemMetadata = try itemMetadataManager.getCachedMetadata(for: itemID) else {
			return []
		}
		let descendantIDs = try itemMetadata.type == .folder ? itemMetadataManager.getIDsOfDescendants(ofFolderWithID: itemID) : []
		return [itemID] + descendantIDs
	}

	// MARK: Move Leftover Lock

	private struct MoveLeftoverAdmission {
		let lock: VaultMoveLeftoverLock
		let ticket: VaultMoveLeftoverLock.AdmissionTicket
		let itemID: Int64
		let itemName: String
	}

	/// Reserves the admission synchronously in submission order, so that later folder operations in the vault wait behind it. A file operation never waits.
	private func reserveMoveLeftoverAdmission(for itemMetadata: ItemMetadata) -> MoveLeftoverAdmission? {
		guard let moveLeftoverLock = moveLeftoverLock, itemMetadata.type == .folder, moveLeftoverLock.lock.requiresAdmission() else {
			return nil
		}
		let ticket = moveLeftoverLock.lock.reserveAdmission(token: moveLeftoverLock.token)
		return MoveLeftoverAdmission(lock: moveLeftoverLock.lock, ticket: ticket, itemID: itemMetadata.id ?? -1, itemName: itemMetadata.name)
	}

	/// Runs the operation at once, or once its admission is granted, and refuses it otherwise.
	private func runAdmittedFolderOperation(forItemWithIdentifier itemIdentifier: NSFileProviderItemIdentifier, lockError: @escaping (String) -> MoveLeftoverLockError, onError: @escaping (Error) -> Void, operation: @escaping () throws -> Void) {
		let admission: MoveLeftoverAdmission?
		do {
			admission = try reserveMoveLeftoverAdmission(for: getCachedMetadata(for: itemIdentifier))
		} catch {
			return onError(error)
		}
		guard let admission = admission else {
			do {
				try operation()
			} catch {
				onError(error)
			}
			return
		}
		start(for: itemIdentifier) {
			do {
				try await self.run(operation, with: admission, lockError: lockError)
			} catch {
				onError(error)
			}
		}
	}

	private func run(_ operation: () throws -> Void, with admission: MoveLeftoverAdmission, lockError: (String) -> MoveLeftoverLockError) async throws {
		try await admission.lock.withAdmission(admission.ticket) { isGranted in
			guard isGranted else {
				throw self.refusal(lockError(admission.itemName), forItemWithID: admission.itemID)
			}
			try operation()
		}
	}

	private func refusal(_ lockError: MoveLeftoverLockError, forItemWithID itemID: Int64) -> CocoaError {
		DDLogInfo("Refused to change folder \(itemID), because a move may have left leftovers in this vault")
		// fileproviderd drops errors outside the Cocoa and File Provider domains. For a refused delete, Files on iOS 27 shows no error, so its text only reaches fileproviderd's log.
		return CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: lockError.localizedDescription, NSLocalizedFailureReasonErrorKey: ""])
	}

	// MARK: Start Providing Item

	/**
	 Ensures that the actual file is at the position specified by `URLForItemWithPersistentIdentifier:`.

	 The file is immutable unless the full version of Cryptomator has been unlocked. Otherwise, it would still be possible to edit the file locally with a third-party app.

	 A folder succeeds without anything being created there.
	 */
	public nonisolated func startProvidingItem(at url: URL, kind: FileAccessKind, completionHandler: @escaping @Sendable (_ error: Error?) -> Void) {
		submit {
			guard let identifier = self.localURLProvider.persistentIdentifierForItem(at: url) else {
				completionHandler(NSFileProviderError(.noSuchItem))
				return
			}
			let preparationReplacedAnotherVersion: Bool
			let download: Download?
			do {
				let itemMetadata = try self.getCachedMetadata(for: identifier)
				if itemMetadata.type == .folder {
					if identifier != .rootContainer {
						self.removeFromWorkingSetUnlessMarked(itemMetadata, with: identifier)
					}
					// Files lists the folder's contents instead, and an empty directory at the URL could pass for an empty folder in another app.
					completionHandler(nil)
					return
				}
				try self.cachedFileManager.recordStartOfAccess(toFileOf: self.convertFileProviderItemIdentifierToInt64(identifier), at: url)
				preparationReplacedAnotherVersion = try self.prepareFile(with: identifier, at: url)
				// Created before the run starts, so the download registers its locks ahead of anything submitted after it.
				download = FileManager.default.fileExists(atPath: url.path) ? nil : try self.createDownload(of: itemMetadata, with: identifier, to: url)
			} catch {
				self.recordFailedAccess(toFileOf: identifier, at: url)
				completionHandler(error)
				return
			}
			self.start(for: identifier, isDownload: download != nil) {
				do {
					var replacedAnotherVersion = preparationReplacedAnotherVersion
					if let download = download {
						replacedAnotherVersion = try await self.runDownload(download, for: identifier) || replacedAnotherVersion
					} else if try await !self.localFileIsCurrent(with: identifier, at: url) {
						replacedAnotherVersion = try await self.downloadFile(with: identifier, to: url) || replacedAnotherVersion
					}
					replacedAnotherVersion = try self.prepareFile(with: identifier, at: url) || replacedAnotherVersion
					guard FileManager.default.fileExists(atPath: url.path) else {
						throw NSFileProviderError(.noSuchItem)
					}
					try self.postProcessStartProvidingItem(at: url)
					self.recordAccess(kind, toFileOf: identifier, at: url, hasReplacedAnotherVersion: replacedAnotherVersion)
					completionHandler(nil)
				} catch {
					self.recordFailedAccess(toFileOf: identifier, at: url)
					self.requestRelistOfParent(ofItemWith: identifier, ifRefusedWith: error)
					completionHandler(error is CancellationError ? CocoaError(.userCancelled) : error)
				}
			}
		}
	}

	private func recordAccess(_ kind: FileAccessKind, toFileOf identifier: NSFileProviderItemIdentifier, at url: URL, hasReplacedAnotherVersion: Bool) {
		do {
			try cachedFileManager.recordAccess(kind, toFileOf: convertFileProviderItemIdentifierToInt64(identifier), at: url, hasReplacedAnotherVersion: hasReplacedAnotherVersion, saveDelayLimit: saveDelayLimit)
		} catch {
			// The app gets the file all the same, so its save has to be protected like one after a failed access.
			DDLogError("startProvidingItem - recording the access to identifier: \(identifier) failed with \(error)")
			recordFailedAccess(toFileOf: identifier, at: url)
		}
	}

	private func recordFailedAccess(toFileOf identifier: NSFileProviderItemIdentifier, at url: URL) {
		do {
			try cachedFileManager.recordFailedAccess(toFileOf: convertFileProviderItemIdentifierToInt64(identifier), at: url)
		} catch {
			DDLogError("startProvidingItem - recording the failed access to identifier: \(identifier) failed with \(error)")
		}
	}

	/// Files offers no way to authenticate when providing an item fails. If the cloud refuses the folder's listing too, Files offers it there. The refused check of a local file fails with `fileReadNoPermission`.
	private func requestRelistOfParent(ofItemWith identifier: NSFileProviderItemIdentifier, ifRefusedWith error: Error) {
		guard (error as? NSFileProviderError)?.code == .notAuthenticated || (error as? CocoaError)?.code == .fileReadNoPermission, let itemMetadata = try? getCachedMetadata(for: identifier) else {
			return
		}
		notificator?.requestRelist(of: [convertIDToItemIdentifier(itemMetadata.parentID)])
	}

	/**
	 Lets the URL hold the item's latest version on this device, and starts the upload of an edit that this registered.

	 An open calls it before it looks at the file, and once more before it completes, because another app can save the file under another name in between.

	 - Returns: Whether the file at the URL is a new clone that took the place of another version.
	 */
	private func prepareFile(with identifier: NSFileProviderItemIdentifier, at url: URL) throws -> Bool {
		let itemID = try convertFileProviderItemIdentifierToInt64(identifier)
		let preparation = try cachedFileManager.prepareFile(for: itemID, at: url)
		if let registeredUpload = preparation.registeredUpload {
			uploadRecoveredEdit(registeredUpload, itemIdentifier: identifier)
		}
		return preparation.replacedAnotherVersion
	}

	/**
	 Checks if the local file is the item's latest version on this device and still up-to-date compared to the file in the cloud.

	 For performance reasons, it should be ensured, before the call, that the local file exists for which this check is performed.

	 Only the change of the `lastModifiedDate` in the cloud is checked.

	 If a cloud shows inconsistency here (e.g., change of the file without change of the `lastModifiedDate`), this is not taken into account, although it might be possible with an additional comparison of the file size.

	 - Returns:
	   - `true` if the item is a placeholder, because nothing in the cloud can stand in for its file.
	   - `true` for the latest local version if the cloud still holds the version that the file's cached file info describes, if the item's status says that an upload or a move is pending or that an upload failed, or if we have no internet connection.
	   - `false` if the item had a later local version than this file, the file in the cloud is a newer version, the cloud did not return a `lastModifiedDate`, there is no `localCachedFileInfo` for the file, or it is marked as outdated after an upload.
	 */
	func localFileIsCurrent(with identifier: NSFileProviderItemIdentifier, at url: URL) async throws -> Bool {
		let itemMetadata = try getCachedMetadata(for: identifier)
		guard !itemMetadata.isPlaceholderItem else {
			return true
		}
		let itemID = try convertFileProviderItemIdentifierToInt64(identifier)
		guard try cachedFileManager.isLatestLocalVersion(for: itemID, at: url) else {
			// Without a connection, the download then fails, so that no app takes the older version for the current one.
			return false
		}
		if itemMetadata.statusCode == .isUploading || itemMetadata.statusCode == .uploadError {
			return true
		}
		do {
			let itemList = try await enumerateItems(for: identifier, withPageToken: nil)
			guard let item = itemList.items.first else {
				throw NSFileProviderError(.noSuchItem)
			}
			guard let lastModifiedDateInCloud = item.metadata.lastModifiedDate else {
				return false
			}
			return try cachedFileManager.getLocalCachedFileInfo(for: itemID, at: url)?.isCurrentVersion(lastModifiedDateInCloud: lastModifiedDateInCloud) ?? false
		} catch {
			guard error.isNoInternetConnectionError else {
				throw error
			}
			return true
		}
	}

	/// - Returns: Whether the downloaded file took the place of another version.
	@discardableResult
	func downloadFile(with identifier: NSFileProviderItemIdentifier, to localURL: URL) async throws -> Bool {
		return try await runDownload(createDownload(of: getCachedMetadata(for: identifier), with: identifier, to: localURL), for: identifier)
	}

	private struct Download {
		let workflow: Workflow<FileProviderItem>
		let taskRecord: DownloadTaskRecord
		/// Tells only what this download did, because another access can download the file at the same time.
		let replacedAnotherVersion: OSAllocatedUnfairLock<Bool>
	}

	private func createDownload(of itemMetadata: ItemMetadata, with identifier: NSFileProviderItemIdentifier, to localURL: URL) throws -> Download {
		// Until an upload confirms it, what the cloud holds at a placeholder's path can be another item's.
		guard !itemMetadata.isPlaceholderItem else {
			throw NSFileProviderError(.noSuchItem)
		}
		let task = try downloadTaskManager.createTask(for: itemMetadata, localURL: localURL, onURLSessionTaskCreation: makeTaskRegistrationHook(for: identifier, taskName: "URLSessionTask"))
		let replacedAnotherVersion = OSAllocatedUnfairLock(initialState: false)
		let workflow: Workflow<FileProviderItem>
		do {
			workflow = try workflowFactory.createWorkflow(for: task, onFinish: { outcome in
				switch outcome {
				case let .published(hasReplacedAnotherVersion):
					replacedAnotherVersion.withLock { $0 = hasReplacedAnotherVersion }
				case let .keptEdit(registeredUpload):
					if let registeredUpload = registeredUpload {
						self.uploadRecoveredEdit(registeredUpload, itemIdentifier: identifier)
					}
				}
			})
		} catch {
			removeTaskRecord(task.taskRecord)
			throw error
		}
		return Download(workflow: workflow, taskRecord: task.taskRecord, replacedAnotherVersion: replacedAnotherVersion)
	}

	/// - Returns: Whether the downloaded file took the place of another version.
	private func runDownload(_ download: Download, for identifier: NSFileProviderItemIdentifier) async throws -> Bool {
		// Removed here rather than by the executor, because a download that is cancelled while it waits, or whose cloud path can't be read, never reaches its executor.
		defer {
			removeTaskRecord(download.taskRecord)
		}
		let item = try await run(download.workflow, for: identifier)
		signalUpdateUnlessDeletionIsPending(for: item)
		return download.replacedAnotherVersion.withLock { $0 }
	}

	private func removeTaskRecord(_ taskRecord: DownloadTaskRecord) {
		do {
			try downloadTaskManager.removeTaskRecord(taskRecord)
		} catch {
			DDLogError("Remove DownloadTask failed with error: \(error)")
		}
	}

	/**
	 Post-processes a `startProvidingItem(at:)` call for a file.

	 The file located at `url` is immutable unless the full version of Cryptomator has been unlocked. Otherwise, it would still be possible to edit the file locally with a third-party app.
	 */
	func postProcessStartProvidingItem(at url: URL) throws {
		let shouldBeImmutable = !fullVersionChecker.isFullVersion
		// Setting the attribute moves the file's status change date even if the value stays the same. That date tells whether a save came right after an access, whether a registered save is reported late, and which of several edits was saved first.
		if try FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool != shouldBeImmutable {
			try FileManager.default.setAttributes([.immutable: shouldBeImmutable], ofItemAtPath: url.path)
		}
		guard let identifier = localURLProvider.persistentIdentifierForItem(at: url) else {
			throw NSFileProviderError(.noSuchItem)
		}
		try removeFromWorkingSetUnlessMarked(getCachedMetadata(for: identifier), with: identifier)
	}

	/// Files adds an item to the working set when it calls `startProvidingItem(at:)`. An item that is marked as favorite or has tag data belongs there and stays.
	private func removeFromWorkingSetUnlessMarked(_ itemMetadata: ItemMetadata, with identifier: NSFileProviderItemIdentifier) {
		if itemMetadata.favoriteRank == nil, itemMetadata.tagData == nil {
			notificator?.removeItemFromWorkingSet(with: identifier)
		}
	}

	// MARK: Stop Providing Item

	/// Cancels only the item's download, because an edit to the item can still be uploading when the system stops providing it.
	public nonisolated func stopProvidingItem(at url: URL) {
		submit {
			guard let identifier = self.localURLProvider.persistentIdentifierForItem(at: url) else {
				return
			}
			for entry in self.workflows.values where entry.isDownload && entry.identifier == identifier {
				entry.task.cancel()
			}
		}
	}

	// MARK: Placeholder

	/**
	 Creates a placeholder item for a file.

	 - Precondition: A file exists at the passed `localURL`.
	 - Precondition: The database does not yet contain an `ItemMetadata` entry for this file.
	 - Postcondition: An `ItemMetadata` entry exists in the database with the attributes of the local file, `isPlaceholderItem == true` and `statusCode == .isUploading`. A modification date in the future is replaced by the current date.
	 - Postcondition: A `LocalCachedFileInfo` with the `localURL` exists in the database and has as `correspondingItem` the `id` of the newly created `ItemMetadata` entry.
	 - Postcondition: The returned `FileProviderItem` has `newestVersionLocallyCached == true` and the passed `localURL` of the file.
	 */
	func createPlaceholderItemForFile(for localURL: URL, in parentIdentifier: NSFileProviderItemIdentifier) throws -> ItemMetadata {
		let parentID = try convertFileProviderItemIdentifierToInt64(parentIdentifier)
		let attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
		let size = attributes[FileAttributeKey.size] as? Int
		let typeFile = attributes[FileAttributeKey.type] as? FileAttributeType
		let lastModifiedDate = (attributes[FileAttributeKey.modificationDate] as? Date).map { min($0, Date()) }
		if typeFile == FileAttributeType.typeDirectory {
			throw FileProviderAdapterError.folderUploadNotSupported
		}
		// NFC, so that the collision check matches cloud-fetched entries in the DB.
		let name = localURL.nfcFileName
		let cloudPath = try getCloudPathForPlaceholderItem(withName: name, in: parentID)
		try checkLocalItemCollision(for: cloudPath)
		let placeholderMetadata = ItemMetadata(name: name, type: .file, size: size, parentID: parentID, lastModifiedDate: lastModifiedDate, statusCode: .isUploading, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(placeholderMetadata)
		return placeholderMetadata
	}

	/**
	 Creates a placeholder item for a folder.

	 - Precondition: The database does not yet contain an `ItemMetadata` entry for this folder.
	 - Postcondition: An `ItemMetadata` entry exists in the database with `isPlaceholderItem == true` and `statusCode == .isUploading`.
	 - Postcondition: The returned `FileProviderItem` has `newestVersionLocallyCached == true`.
	 */
	func createPlaceholderItemForFolder(withName name: String, in parentIdentifier: NSFileProviderItemIdentifier) throws -> FileProviderItem {
		let parentID = try convertFileProviderItemIdentifierToInt64(parentIdentifier)
		// Normalize to NFC so the collision check matches cloud-fetched (NFC) entries in the DB.
		// iOS file URLs use NFD, and SQLite compares bytes — without this, non-ASCII names bypass the collision check.
		let normalizedName = name.nfcNormalized()
		let cloudPath = try getCloudPathForPlaceholderItem(withName: normalizedName, in: parentID)
		try checkLocalItemCollision(for: cloudPath)
		let placeholderMetadata = ItemMetadata(name: normalizedName, type: .folder, size: nil, parentID: parentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true)
		try itemMetadataManager.cacheMetadata(placeholderMetadata)
		return FileProviderItem(metadata: placeholderMetadata, domainIdentifier: domainIdentifier, newestVersionLocallyCached: true)
	}

	/**
	 - Precondition: The passed `parentID` must belong to an item with the type `.folder`, which no pending deletion hides and which is not lost.
	 */
	func getCloudPathForPlaceholderItem(withName name: String, in parentID: Int64) throws -> CloudPath {
		guard let parentItemMetadata = try itemMetadataManager.getVisibleCachedMetadata(for: parentID), parentItemMetadata.type == .folder, try !itemMetadataManager.isLost(itemWithID: parentID) else {
			throw FileProviderAdapterError.parentFolderNotFound
		}
		let parentCloudPath = try itemMetadataManager.getCloudPath(for: parentID)
		return parentCloudPath.appendingPathComponent(name)
	}

	/**
	 Checks if there is a local item collision.

	 A local item collision occurs if there is already an item in the DB that has the passed `path` as path. An item whose deletion is pending does not count, because the path lookup skips it. The new item gets a row of its own, and if the deletion is refused, the new item's cloud creation resolves the name collision.
	 */
	func checkLocalItemCollision(for path: CloudPath) throws {
		guard let existingItemMetadata = try itemMetadataManager.getCachedMetadata(for: path) else {
			return
		}
		throw NSError.fileProviderErrorForCollision(with: makeItem(from: existingItemMetadata))
	}

	/**
	 An accepted deletion already removed the item from Files, but its row stays until the deletion finishes. A signal would show it again.

	 A listing that left a cloud item out while this placeholder was being created gets the folder listed again, because the signal carries the placeholder alone. That happens even for a hidden item, whose row no longer keeps the cloud item out.
	 */
	private func signalUpdateUnlessDeletionIsPending(for item: FileProviderItem) {
		if deferredListings.remove(item.metadata.id!) {
			notificator?.requestRelist(of: [item.parentItemIdentifier])
		}
		if isHiddenOrGone(item.metadata) {
			return
		}
		notificator?.signalUpdate(for: item)
	}

	/**
	 Whether a deletion of the item or of an ancestor is pending, or the item's row is gone, which a finished deletion leaves.

	 A failed lookup counts as neither, because a wrongly shown item is less harmful than a stale one.
	 */
	private func isHiddenOrGone(_ itemMetadata: ItemMetadata) -> Bool {
		do {
			return try itemMetadataManager.getVisibleCachedMetadata(for: itemMetadata.id!) == nil
		} catch {
			DDLogError("Looking up the pending deletion of item \(itemMetadata.id ?? -1) failed with error: \(error)")
			return false
		}
	}

	/// Unlike `isHiddenOrGone(_:)`, a failed lookup refuses the work, because cloud work scheduled into a pending deletion runs against an item that may be gone.
	private nonisolated func mayScheduleWork(onItemWithID id: Int64) -> Bool {
		do {
			return try itemMetadataManager.getVisibleCachedMetadata(for: id) != nil
		} catch {
			DDLogError("Looking up item \(id) failed with error: \(error)")
			return false
		}
	}

	/// A missing row is neither, so that its caller can clean up after it.
	private nonisolated func isHiddenOrUnknown(itemWithID id: Int64) -> Bool {
		do {
			return try deletionTaskManager.hasPendingDeletion(onItemOrAncestorOf: id)
		} catch {
			DDLogError("Looking up the pending deletion of item \(id) failed with error: \(error)")
			return true
		}
	}

	public nonisolated func signalUpdate(forItemWithIdentifier identifier: NSFileProviderItemIdentifier) {
		submit {
			guard let item = try? self.item(for: identifier) else {
				return
			}
			self.notificator?.signalUpdate(for: item)
		}
	}

	// MARK: Favorite Rank

	public nonisolated func setFavoriteRank(_ favoriteRank: NSNumber?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: (NSFileProviderItem?, Error?) -> Void) {
		let fileProviderItem: NSFileProviderItem
		do {
			let id = try convertFileProviderItemIdentifierToInt64(itemIdentifier)
			try itemMetadataManager.setFavoriteRank(to: favoriteRank?.int64Value, forItemWithID: id)
			fileProviderItem = try item(for: itemIdentifier)
		} catch {
			completionHandler(nil, error)
			return
		}
		completionHandler(fileProviderItem, nil)
	}

	// MARK: Tag Data

	public nonisolated func setTagData(_ tagData: Data?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: (NSFileProviderItem?, Error?) -> Void) {
		let fileProviderItem: NSFileProviderItem
		do {
			let id = try convertFileProviderItemIdentifierToInt64(itemIdentifier)

			try itemMetadataManager.setTagData(to: cleanTagData(tagData), forItemWithID: id)
			fileProviderItem = try item(for: itemIdentifier)
		} catch {
			completionHandler(nil, error)
			return
		}
		completionHandler(fileProviderItem, nil)
	}

	/// Isolated explicitly, because a witness of the nonisolated protocol is otherwise inferred nonisolated, as is `enumerateItems`.
	@MainActor public func getItemIdentifier(for cloudPath: CloudPath) async throws -> NSFileProviderItemIdentifier {
		if cloudPath == CloudPath("/") {
			return .rootContainer
		}
		// The lookup goes up the parents until it reaches the root, which a relative path or one that leads above the root never does.
		guard cloudPath.isAbsolute, !cloudPath.pathComponents.contains("..") else {
			throw NSFileProviderError(.noSuchItem)
		}
		let parentCloudPath = cloudPath.deletingLastPathComponent()
		let parentItemIdentifier: NSFileProviderItemIdentifier
		// A file cached under the parent's path doesn't count, because a folder can have taken its name in the cloud.
		if let parentItemMetadata = try itemMetadataManager.getCachedFolderMetadata(for: parentCloudPath) {
			parentItemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: parentItemMetadata.id!)
		} else {
			parentItemIdentifier = try await getItemIdentifier(for: parentCloudPath)
		}
		try await enumerateItemsExtensively(for: parentItemIdentifier)
		guard let metadata = try itemMetadataManager.getCachedFolderMetadata(for: cloudPath) ?? itemMetadataManager.getCachedMetadata(for: cloudPath) else {
			throw NSFileProviderError(.noSuchItem)
		}
		return NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: metadata.id!)
	}

	/// Caches every page of the folder's listing, so that a lookup by cloud path finds an item on any page.
	func enumerateItemsExtensively(for identifier: NSFileProviderItemIdentifier) async throws {
		var pageToken: String?
		repeat {
			let itemList = try await enumerateItems(for: identifier, withPageToken: pageToken)
			pageToken = itemList.nextPageToken
		} while pageToken != nil
	}

	// MARK: Internal

	/**
	 Clean the tagData.

	 Helper function for `setTagData(_: forItemIdentifier:, completionHandler:)`.
	 Sets `tagData` to nil as according to the documentation the Files app should pass`nil` as tagData argument for `setTagData(_: forItemIdentifier:, completionHandler:)` if the tag gets removed, but actually passes empty data.
	 */
	nonisolated func cleanTagData(_ tagData: Data?) -> Data? {
		var maybeTagData = tagData
		if let tagData = tagData, tagData.isEmpty {
			maybeTagData = nil
		}
		return maybeTagData
	}

	/// An item whose deletion is pending on it or on an ancestor counts as missing, so that Files can neither see nor change it.
	nonisolated func getCachedMetadata(for identifier: NSFileProviderItemIdentifier) throws -> ItemMetadata {
		let id = try convertFileProviderItemIdentifierToInt64(identifier)
		guard let itemMetadata = try itemMetadataManager.getVisibleCachedMetadata(for: id) else {
			throw NSFileProviderError(.noSuchItem)
		}
		return itemMetadata
	}

	nonisolated func convertFileProviderItemIdentifierToInt64(_ identifier: NSFileProviderItemIdentifier) throws -> Int64 {
		guard let id = identifier.databaseValue else {
			throw FileProviderAdapterError.unsupportedItemIdentifier
		}
		return id
	}

	func convertIDToItemIdentifier(_ id: Int64) -> NSFileProviderItemIdentifier {
		if id == NSFileProviderItemIdentifier.rootContainerDatabaseValue {
			return .rootContainer
		}
		return NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: id)
	}

	private nonisolated func makeFileCoordinator() -> NSFileCoordinator {
		let fileCoordinator = fileCoordinatorFactory()
		fileCoordinator.purposeIdentifier = fileCoordinatorPurposeIdentifier
		return fileCoordinator
	}

	/// The provider awaits the returned hook before it resumes the task, which is what makes registration precede the transfer.
	private nonisolated func makeTaskRegistrationHook<T: URLSessionTask>(for identifier: NSFileProviderItemIdentifier, taskName: String) -> @concurrent @Sendable (T) async -> Void {
		let taskRegistrator = taskRegistrator
		return { urlSessionTask in
			do {
				try await taskRegistrator.register(urlSessionTask, forItemWithIdentifier: identifier)
				DDLogInfo("Successfully registered \(taskName) for identifier: \(identifier)")
			} catch {
				DDLogError("Register \(taskName) for identifier: \(identifier) failed with error: \(error)")
			}
		}
	}

	// MARK: Workflow Registry

	/// Runs `operation` on the main actor in submission order, which independent `Task`s would not guarantee.
	private nonisolated func submit(_ operation: @escaping @MainActor @Sendable () -> Void) {
		DispatchQueue.main.async {
			operation()
		}
	}

	/// Registers the task in the same synchronous stretch that creates it, so its cleanup cannot run before it is registered.
	@discardableResult
	private func start(for identifier: NSFileProviderItemIdentifier?, isDownload: Bool = false, scheduledUpload: ScheduledUpload? = nil, _ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
		let id = UUID()
		let task = Task { @MainActor in
			defer {
				workflows[id] = nil
				if let scheduledUpload {
					uploadTimeKeeper?.didEnd(scheduledUpload)
				}
			}
			await body()
		}
		workflows[id] = (identifier: identifier, isDownload: isDownload, task: task)
		if let scheduledUpload {
			uploadTimeKeeper?.didStart(scheduledUpload, in: task)
		}
		return task
	}

	private func run<T: Sendable>(_ workflow: Workflow<T>, for identifier: NSFileProviderItemIdentifier?) async throws -> T {
		return try await withCheckedThrowingContinuation { continuation in
			let task = start(for: identifier, isDownload: workflow.task is DownloadTask, scheduledUpload: workflow.scheduledUpload) {
				do {
					let value = try await self.scheduler.schedule(workflow)
					continuation.resume(returning: value)
				} catch {
					continuation.resume(throwing: error)
				}
			}
			// The new task doesn't inherit the caller's cancellation, which can arrive before the task is registered for `stopProvidingItem(at:)` to find.
			if Task.isCancelled {
				task.cancel()
			}
		}
	}

	/// Signals the resulting item unless `onSuccess` takes it.
	private func startWorkflow(_ workflow: Workflow<FileProviderItem>, for identifier: NSFileProviderItemIdentifier, onSuccess: (@MainActor (FileProviderItem) -> Void)? = nil, onFailure: (@MainActor (Error) -> Void)? = nil) {
		start(for: identifier, scheduledUpload: workflow.scheduledUpload) {
			do {
				let item = try await self.scheduler.schedule(workflow)
				if let onSuccess = onSuccess {
					onSuccess(item)
				} else {
					self.signalUpdateUnlessDeletionIsPending(for: item)
				}
			} catch {
				DDLogError("Workflow for identifier: \(identifier) failed with \(error)")
				onFailure?(error)
			}
		}
	}

	/// Lets pending submissions run first, then waits until no workflow is registered anymore.
	func awaitWorkflows() async {
		await withCheckedContinuation { continuation in
			DispatchQueue.main.async {
				continuation.resume()
			}
		}
		while let entry = workflows.first?.value {
			await entry.task.value
		}
	}

	/// The placeholders that a listing waited for. A signal of the placeholder after its creation ended releases it, and one that comes earlier only costs a listing that waits again.
	private final class DeferredListings: Sendable {
		private let placeholderIDs = OSAllocatedUnfairLock(initialState: Set<Int64>())

		func insert(_ ids: Set<Int64>) {
			placeholderIDs.withLock { $0.formUnion(ids) }
		}

		func remove(_ id: Int64) -> Bool {
			placeholderIDs.withLock { $0.remove(id) != nil }
		}
	}

	struct LocalItemImportResult {
		let item: FileProviderItem
		let uploadTaskRecord: UploadTaskRecord
		let uploadWorkflow: Workflow<FileProviderItem>
	}

	struct LocalPackageImportResult {
		let item: FileProviderItem
		let rootFolder: ImportedPackageFolder
	}

	/// Nested rather than flattened, because a child's workflow is created only after its parent folder was created in the cloud.
	struct ImportedPackageFolder {
		let itemMetadata: ItemMetadata
		let children: [ImportedPackageNode]
	}

	enum ImportedPackageNode {
		case file(ItemMetadata, localURL: URL)
		case folder(ImportedPackageFolder)
	}

	struct MoveItemLocallyResult {
		let item: FileProviderItem
		let reparentTask: ReparentTask
	}

	struct DeleteItemLocallyResult {
		let deletionTask: DeletionTask
		let descendantIDs: [Int64]
	}
}

private extension Workflow {
	var scheduledUpload: ScheduledUpload? {
		return (task as? UploadTask)?.scheduledUpload
	}
}

/// What tells a file with a recovered edit from the same file after a later save, even if both have the same contents.
private enum RecoveredEdit {
	case identified(statusChangeDate: Date)
	/// The file had no generation identifier at the registration, see `LocalCachedFileInfo.mappedEdit`. The status change date can't tell, because the end of the mapping moves it.
	case mapped(fileNumber: Int, modificationDate: Date)

	init?(registeredAs cachedFile: LocalCachedFileInfo) {
		let url = cachedFile.localURL
		if cachedFile.generationIdentifier == LocalCachedFileInfo.mappedEdit {
			guard let (fileNumber, modificationDate) = Self.getFileNumberAndModificationDate(ofFileAt: url) else {
				return nil
			}
			self = .mapped(fileNumber: fileNumber, modificationDate: modificationDate)
			return
		}
		// The date first, so that a save between the two reads doesn't count as recovered.
		guard let statusChangeDate = url.getStatusChangeDate(), let registeredGeneration = cachedFile.generationIdentifier, (try? url.generationIdentifier()) == registeredGeneration else {
			return nil
		}
		self = .identified(statusChangeDate: statusChangeDate)
	}

	/// A write through a mapping can leave everything as it is that this compares.
	func describesFile(at url: URL) -> Bool {
		switch self {
		case let .identified(statusChangeDate):
			return url.getStatusChangeDate() == statusChangeDate
		case let .mapped(fileNumber, modificationDate):
			return Self.getFileNumberAndModificationDate(ofFileAt: url).map { $0 == (fileNumber, modificationDate) } ?? false
		}
	}

	private static func getFileNumberAndModificationDate(ofFileAt url: URL) -> (Int, Date)? {
		guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path), let fileNumber = attributes[.systemFileNumber] as? Int, let modificationDate = attributes[.modificationDate] as? Date else {
			return nil
		}
		return (fileNumber, modificationDate)
	}
}
