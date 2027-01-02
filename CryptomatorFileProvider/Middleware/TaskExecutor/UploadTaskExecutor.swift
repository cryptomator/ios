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
import CryptomatorCryptoLib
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

	let provider: LostFolderGuard
	let cachedFileManager: CachedFileManager
	let itemMetadataManager: ItemMetadataManager
	let uploadTaskManager: UploadTaskManager
	private let reparentTaskManager: ReparentTaskManager
	private let dependency: WorkflowDependency
	let domainIdentifier: NSFileProviderDomainIdentifier
	let progressManager: ProgressManagerType
	/// `nil` if the system finishes the upload without the process.
	private let scheduledUpload: ScheduledUpload?
	private let limiter: ConcurrencyLimiter
	private let onCloudVersionCopied: (@Sendable (Int64) -> Void)?
	private let serverKeyChanged: (@Sendable (_ parentID: Int64) -> Void)?
	@Dependency(\.permissionProvider) private var permissionProvider

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: LostFolderGuard,
	     cachedFileManager: CachedFileManager,
	     itemMetadataManager: ItemMetadataManager,
	     uploadTaskManager: UploadTaskManager,
	     reparentTaskManager: ReparentTaskManager,
	     dependency: WorkflowDependency,
	     scheduledUpload: ScheduledUpload? = nil,
	     limiter: ConcurrencyLimiter,
	     progressManager: ProgressManagerType = InMemoryProgressManager.shared,
	     onCloudVersionCopied: (@Sendable (Int64) -> Void)? = nil,
	     serverKeyChanged: (@Sendable (_ parentID: Int64) -> Void)? = nil) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.cachedFileManager = cachedFileManager
		self.itemMetadataManager = itemMetadataManager
		self.uploadTaskManager = uploadTaskManager
		self.reparentTaskManager = reparentTaskManager
		self.dependency = dependency
		self.scheduledUpload = scheduledUpload
		self.limiter = limiter
		self.progressManager = progressManager
		self.onCloudVersionCopied = onCloudVersionCopied
		self.serverKeyChanged = serverKeyChanged
	}

	/**
	 Uploads the item's cached file as the attempt that is current once the upload holds its permit.

	 A save that registers during the upload keeps its record, its cached file and its status, whatever this upload's outcome.

	 Leaves the item's cloud file alone when there is nothing to claim, or when the attempt was replaced or finished elsewhere while it was compared with the cloud, and returns the item as its row stands. A copy of the cloud version can already be stored by then.
	 */
	func execute(task: CloudTask) async throws -> FileProviderItem {
		guard let uploadTask = task as? UploadTask else {
			throw WorkflowMiddlewareError.incompatibleCloudTask
		}
		let itemID = uploadTask.taskRecord.correspondingItem
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: itemID)
		let progress = Progress(totalUnitCount: 1)
		progressManager.saveProgress(progress, for: itemIdentifier)
		defer {
			finishSavedProgress(progress, for: itemIdentifier)
		}
		// A failure before the claim belongs to the attempt that this upload was scheduled for.
		var taskRecord = uploadTask.taskRecord
		var upload: FinishedTransfer?
		do {
			upload = try await limiter.withPermit { () -> FinishedTransfer? in
				guard let claim = try self.uploadTaskManager.claimUpload(forItemWithID: itemID) else {
					return nil
				}
				taskRecord = claim.taskRecord
				scheduledUpload?.didClaim(taskRecord, progress: progress)
				let transfer = try await self.transfer(claim, for: uploadTask, progress: progress)
				// Thrown before `upload` is set, so that the recorded failure doesn't count the version in the lost folder as the item's own.
				if transfer != nil {
					try self.provider.refuseFinishedTransfer()
				}
				return transfer
			}
			if let upload = upload {
				return try makeItem(for: uploadTaskManager.finishUpload(of: taskRecord, transfer: upload))
			}
		} catch {
			if error.isServerKeyChangedError {
				serverKeyChanged?(uploadTask.itemMetadata.parentID)
			}
			return try recordFailure(error, of: taskRecord, finishedTransfer: upload)
		}
		DDLogInfo("Upload of item \(itemID) had nothing to send")
		return try makeItem(for: itemMetadataManager.getCachedMetadata(for: itemID))
	}

	/// The upload progress alert waits for the saved progress to finish, also when the upload failed or sent nothing. A finished progress takes the place of an unfinished one, because only the provider may set the units of the progress that it got. If a later upload of the item has already saved its own, that one stays.
	private func finishSavedProgress(_ progress: Progress, for itemIdentifier: NSFileProviderItemIdentifier) {
		guard !progress.isFinished, progressManager.getProgress(for: itemIdentifier) === progress else {
			return
		}
		let finishedProgress = Progress(totalUnitCount: 1)
		finishedProgress.completedUnitCount = 1
		progressManager.saveProgress(finishedProgress, for: itemIdentifier)
	}

	/// A copy of the cached file, so that the upload hashes, compares and sends the same bytes. The cached file can change at any time, and the provider opens its file only once the upload starts.
	private struct Snapshot {
		let url: URL
		let size: Int?
		let contentHash: String
		/// The cached file's name.
		let fileName: String
	}

	/// The claimed row tells whether an earlier upload of the item created the cloud file meanwhile.
	private func transfer(_ claim: RegisteredUpload, for uploadTask: UploadTask, progress: Progress) async throws -> FinishedTransfer? {
		// The row can already show the target of a move that waits for this upload and then carries the file along.
		let position = try itemMetadataManager.getCloudPosition(ofItemWithID: claim.taskRecord.correspondingItem)
		guard position.cloudPath == uploadTask.cloudPath else {
			throw heldBackError(for: claim.taskRecord, reason: "the item has another place in the cloud now")
		}
		guard try dependency.provesMoveSources(ofItemsWithIDs: position.itemIDs, recordedIn: reparentTaskManager) else {
			throw heldBackError(for: claim.taskRecord, reason: "a move of the item or of a folder above it isn't settled")
		}
		guard let cachedFile = try cachedFileManager.getLocalCachedFileInfo(for: claim.itemMetadata) else {
			throw NSFileProviderError(.noSuchItem)
		}
		return try await withScratchFolder { scratchFolder in
			let snapshot = try await Self.makeSnapshot(ofFileAt: cachedFile.localURL, in: scratchFolder)
			var finishedTransfer = if claim.itemMetadata.isPlaceholderItem {
				try await self.uploadNewFile(snapshot, of: claim, for: uploadTask, progress: progress)
			} else {
				try await self.uploadEdit(snapshot, of: claim, for: uploadTask, progress: progress)
			}
			// The record of an edit ends the protection, so an attempt for a protected file sends none.
			finishedTransfer?.canBeBaseOfLaterEdits = cachedFile.protection == .none
			return finishedTransfer
		}
	}

	@concurrent
	private nonisolated static func makeSnapshot(ofFileAt localURL: URL, in scratchFolder: URL) async throws -> Snapshot {
		let url = scratchFolder.appendingPathComponent("LocalVersion")
		do {
			try FileManager.default.copyItem(at: localURL, to: url)
		} catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
			throw NSFileProviderError(.noSuchItem)
		}
		let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
		return try await Snapshot(url: url, size: size, contentHash: url.contentHash(), fileName: localURL.lastPathComponent)
	}

	private func uploadEdit(_ snapshot: Snapshot, of claim: RegisteredUpload, for uploadTask: UploadTask, progress: Progress) async throws -> FinishedTransfer? {
		let mode: CloudUploadMode
		switch try await compareWithCloud(snapshot, of: claim, for: uploadTask) {
		case let .mayReplaceCloudVersion(version):
			mode = .replacing(version)
		case .isGoneInTheCloud:
			mode = .createOnly
		case let .isAlreadyInTheCloud(cloudItemMetadata):
			DDLogInfo("Upload of item \(claim.taskRecord.correspondingItem) found its contents in the cloud")
			return makeFinishedTransfer(of: snapshot, cloudItemMetadata: cloudItemMetadata)
		case .attemptIsNoLongerCurrent:
			return nil
		}
		guard try isStillCurrent(claim.taskRecord) else {
			return nil
		}
		return try await sendEdit(snapshot, of: claim, for: uploadTask, mode: mode, progress: progress)
	}

	private func sendEdit(_ snapshot: Snapshot, of claim: RegisteredUpload, for uploadTask: UploadTask, mode: CloudUploadMode, progress: Progress) async throws -> FinishedTransfer {
		do {
			return try await send(snapshot, for: uploadTask, mode: mode, progress: progress)
		} catch CloudProviderError.itemAlreadyExists {
			forgetBaseCloudDate(of: claim.taskRecord)
			if let cloudItemMetadata = await fetchArrivedFile(of: snapshot, for: uploadTask) {
				DDLogInfo("Upload of item \(claim.taskRecord.correspondingItem) was refused, because its file had already arrived in the cloud")
				return makeFinishedTransfer(of: snapshot, cloudItemMetadata: cloudItemMetadata)
			}
			// The next attempt has to compare with what is there now. A name collision would make the item a placeholder, but the cloud usually holds another version of the item's own file. Even a folder doesn't prove that the file is gone, because vault format 6 allows one of the same name beside it.
			throw heldBackError(for: claim.taskRecord, reason: "the cloud refused to replace or create the file")
		}
	}

	/// Otherwise, a version that was saved within the same second as the edit's base would pass the next comparison unseen.
	private func forgetBaseCloudDate(of taskRecord: UploadTaskRecord) {
		do {
			try uploadTaskManager.forgetBaseCloudDate(forItemWithID: taskRecord.correspondingItem)
		} catch {
			DDLogError("Forgetting the base date of item \(taskRecord.correspondingItem) after its refused upload failed with \(error)")
		}
	}

	/// The cloud also refuses a request that is repeated after its answer was lost, although the first one stored the file. Returns `nil` unless the cloud holds that file. A look that fails is only logged, because the refused edit has to wait either way.
	private func fetchArrivedFile(of snapshot: Snapshot, for uploadTask: UploadTask) async -> CloudItemMetadata? {
		do {
			return try await fetchFile(at: uploadTask.cloudPath, withContentHash: snapshot.contentHash, size: snapshot.size, for: uploadTask.taskRecord)
		} catch CloudProviderError.itemAlreadyExists {
			return nil
		} catch {
			DDLogError("Looking for the file of item \(uploadTask.taskRecord.correspondingItem) after its refused upload failed with \(error)")
			return nil
		}
	}

	private func send(_ snapshot: Snapshot, for uploadTask: UploadTask, mode: CloudUploadMode, progress: Progress) async throws -> FinishedTransfer {
		let cloudItemMetadata = try await provider.uploadFile(from: snapshot.url,
		                                                      to: uploadTask.cloudPath,
		                                                      mode: mode,
		                                                      progress: progress,
		                                                      onTaskCreation: uploadTask.onURLSessionTaskCreation)
		if snapshot.size != cloudItemMetadata.size {
			// Some cloud providers (including WebDAV) cannot guarantee that the metadata belongs to the uploaded version.
			DDLogInfo("Upload of item \(uploadTask.taskRecord.correspondingItem) received metadata of a different size: localSize = \(snapshot.size ?? -1); cloudItemSize = \(cloudItemMetadata.size ?? -1)")
		}
		return makeFinishedTransfer(of: snapshot, cloudItemMetadata: cloudItemMetadata)
	}

	private func makeFinishedTransfer(of snapshot: Snapshot, cloudItemMetadata: CloudItemMetadata) -> FinishedTransfer {
		return FinishedTransfer(cloudItemMetadata: cloudItemMetadata, uploadedSize: snapshot.size, contentHash: snapshot.contentHash, fileName: snapshot.fileName)
	}

	private func withScratchFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
		let scratchFolder = try AppTemporaryDirectory.makeScratchFolder()
		defer { AppTemporaryDirectory.removeScratchFolder(scratchFolder) }
		return try await body(scratchFolder)
	}

	private func isStillCurrent(_ taskRecord: UploadTaskRecord) throws -> Bool {
		return try uploadTaskManager.getTaskRecord(for: taskRecord.correspondingItem)?.isSameAttempt(as: taskRecord) ?? false
	}

	// MARK: - Comparison with the Cloud

	private enum CloudComparison {
		/// With the version that was compared, or `nil` if the provider can't make an upload depend on it.
		case mayReplaceCloudVersion(CloudItemVersion?)
		case isGoneInTheCloud
		case isAlreadyInTheCloud(CloudItemMetadata)
		case attemptIsNoLongerCurrent
	}

	/**
	 Looks for a cloud version that the edit isn't based on, and stores it in the cloud as a copy next to the item before the edit may replace it.

	 An equal date counts as the same version, so one that another device saved within the same second as the edit's base is overwritten.

	 A change after this check is overwritten if the provider reports no version. Otherwise, it depends on the provider how reliably the change is noticed, see `CloudUploadMode.replaceVersion(_:)`.
	 */
	private func compareWithCloud(_ snapshot: Snapshot, of claim: RegisteredUpload, for uploadTask: UploadTask) async throws -> CloudComparison {
		do {
			let cloudItemMetadata = try await provider.fetchItemMetadata(at: uploadTask.cloudPath)
			guard cloudItemMetadata.itemType == .file else {
				throw CloudProviderError.itemAlreadyExists
			}
			if cloudItemMetadata.lastModifiedDate.isSameCloudVersion(as: claim.taskRecord.baseCloudDate) {
				return .mayReplaceCloudVersion(cloudItemMetadata.version)
			}
			return try await keepCloudVersion(reportedAs: cloudItemMetadata, besides: snapshot, of: claim, for: uploadTask)
		} catch CloudProviderError.itemNotFound {
			// The upload then refuses to replace a file, in case it is there after all.
			return .isGoneInTheCloud
		}
	}

	private func keepCloudVersion(reportedAs cloudItemMetadata: CloudItemMetadata, besides snapshot: Snapshot, of claim: RegisteredUpload, for uploadTask: UploadTask) async throws -> CloudComparison {
		let cloudPath = uploadTask.cloudPath
		return try await withScratchFolder { scratchFolder in
			let cloudVersionURL = scratchFolder.appendingPathComponent("CloudVersion")
			guard let cloudVersion = try await self.downloadCloudVersion(reportedAs: cloudItemMetadata, at: cloudPath, to: cloudVersionURL, for: claim.taskRecord) else {
				return .mayReplaceCloudVersion(cloudItemMetadata.version)
			}
			if cloudVersion.contentHash == snapshot.contentHash {
				return .isAlreadyInTheCloud(cloudVersion.metadata)
			}
			// The date can differ although nobody else wrote the file, because some servers report none or change it after the upload.
			if cloudVersion.contentHash == claim.taskRecord.baseContentHash {
				return .mayReplaceCloudVersion(cloudVersion.metadata.version)
			}
			guard try await self.storeCopy(ofFileAt: cloudVersionURL, size: cloudVersion.metadata.size, contentHash: cloudVersion.contentHash, nextTo: cloudPath, for: claim.taskRecord) else {
				return .attemptIsNoLongerCurrent
			}
			DDLogInfo("Upload of item \(claim.taskRecord.correspondingItem) kept a newer cloud version as a copy")
			self.onCloudVersionCopied?(uploadTask.itemMetadata.parentID)
			let currentDate = try await self.provider.fetchItemMetadata(at: cloudPath).lastModifiedDate
			if cloudVersion.metadata.lastModifiedDate != nil, !currentDate.isSameCloudVersion(as: cloudVersion.metadata.lastModifiedDate) {
				throw self.heldBackError(for: claim.taskRecord, reason: "the cloud version changed again")
			}
			// Not the version of the later lookup, because its contents were never compared.
			return .mayReplaceCloudVersion(cloudVersion.metadata.version)
		}
	}

	private struct CloudVersion {
		let metadata: CloudItemMetadata
		let contentHash: String
	}

	/**
	 Returns `nil` for the empty file that an upload which broke off can leave, because it holds nothing to keep. An intact file has a header even if its contents are empty.

	 pCloud can keep serving the contents of a file from before its last replacement. Its provider leaves out the version then. Such contents prove nothing about the version in the cloud, so the function throws.
	 */
	private func downloadCloudVersion(reportedAs cloudItemMetadata: CloudItemMetadata, at cloudPath: CloudPath, to localURL: URL, for taskRecord: UploadTaskRecord) async throws -> CloudVersion? {
		do {
			let metadata = try await provider.downloadFile(from: cloudPath, to: localURL, progress: scheduledUpload?.makeProgress(for: .download), onTaskCreation: nil)
			guard metadata.version != nil || cloudItemMetadata.version == nil else {
				throw heldBackError(for: taskRecord, reason: "the downloaded contents can be outdated")
			}
			return try await CloudVersion(metadata: metadata, contentHash: localURL.contentHash())
		} catch CryptoError.unauthenticCiphertext where cloudItemMetadata.size == 0 {
			return nil
		}
	}

	/**
	 Names the copy after its contents, so that a repeated attempt finds the copy that an earlier one stored.

	 Returns `false` when the attempt was replaced or finished elsewhere before the copy was stored.
	 */
	private func storeCopy(ofFileAt cloudVersionURL: URL, size: Int?, contentHash: String, nextTo cloudPath: CloudPath, for taskRecord: UploadTaskRecord) async throws -> Bool {
		let suffixLength = 5
		var remainingHash = Substring(contentHash)
		while remainingHash.count >= suffixLength {
			let copyCloudPath = cloudPath.createCollisionCloudPath(conflictResolvingAddition: String(remainingHash.prefix(suffixLength)))
			remainingHash = remainingHash.dropFirst(suffixLength)
			guard try isStillCurrent(taskRecord) else {
				return false
			}
			do {
				let copy = try await provider.uploadFile(from: cloudVersionURL, to: copyCloudPath, mode: .createOnly, progress: scheduledUpload?.makeProgress(for: .upload), onTaskCreation: nil)
				guard copy.size == size else {
					throw heldBackError(for: taskRecord, reason: "the stored copy has another size")
				}
				return true
			} catch CloudProviderError.itemNotFound {
				// Passed on, it would count as the original being gone.
				throw heldBackError(for: taskRecord, reason: "the copy is missing after its upload")
			} catch CloudProviderError.itemAlreadyExists {
				if try await isFile(at: copyCloudPath, withContentHash: contentHash, for: taskRecord) {
					return true
				}
			}
		}
		// Not a File Provider name collision, which would keep a later deletion of the item from reaching the cloud.
		throw CocoaError(.fileWriteFileExists)
	}

	/// Also `false` for a file that can't be decrypted, because a transfer that broke off can leave one. For some lengths that no intact file has, the lookup already fails with `invalidParameter`.
	private func isFile(at cloudPath: CloudPath, withContentHash contentHash: String, for taskRecord: UploadTaskRecord) async throws -> Bool {
		do {
			return try await fetchFile(at: cloudPath, withContentHash: contentHash, for: taskRecord) != nil
		} catch CloudProviderError.itemAlreadyExists, CloudProviderError.itemTypeMismatch, CryptoError.unauthenticCiphertext, CryptoError.invalidParameter {
			return false
		}
	}

	/// Counts as a connectivity failure, so that the next unlock tries again.
	private func heldBackError(for taskRecord: UploadTaskRecord, reason: String) -> Error {
		DDLogError("Upload of item \(taskRecord.correspondingItem) holds the edit back, because \(reason)")
		return NSFileProviderError(.serverUnreachable)
	}

	// MARK: - New Files

	/// Without a hash of an earlier attempt, no file that is already in the cloud can be the item's own, so the upload must not replace anything. The same goes after a recorded name collision, because the name belonged to something else then.
	private func uploadNewFile(_ snapshot: Snapshot, of claim: RegisteredUpload, for uploadTask: UploadTask, progress: Progress) async throws -> FinishedTransfer? {
		let taskRecord = claim.taskRecord
		guard try !uploadTaskManager.isNameHeldByAnotherItem(forItemWithID: taskRecord.correspondingItem) else {
			throw CloudProviderError.itemAlreadyExists
		}
		switch taskRecord.baseContentHash {
		case nil:
			return try await createFile(snapshot, earlierContentHash: nil, for: uploadTask, taskRecord: taskRecord, progress: progress)
		case UploadTaskRecord.collidedContentHash:
			guard try isStillCurrent(taskRecord) else {
				return nil
			}
			return try await send(snapshot, for: uploadTask, mode: .createOnly, progress: progress)
		case let earlierContentHash?:
			guard let cloudItemMetadata = try await fetchFile(at: uploadTask.cloudPath, withContentHash: earlierContentHash, for: taskRecord) else {
				return try await createFile(snapshot, earlierContentHash: earlierContentHash, for: uploadTask, taskRecord: taskRecord, progress: progress)
			}
			guard try adopt(cloudItemMetadata, withContentHash: earlierContentHash, for: taskRecord) else {
				return nil
			}
			if snapshot.contentHash == earlierContentHash {
				return makeFinishedTransfer(of: snapshot, cloudItemMetadata: cloudItemMetadata)
			}
			return try await sendEdit(snapshot, of: claim, for: uploadTask, mode: .replacing(cloudItemMetadata.version), progress: progress)
		}
	}

	/// Returns `false` when the attempt was replaced or finished elsewhere.
	private func adopt(_ cloudItemMetadata: CloudItemMetadata, withContentHash contentHash: String, for taskRecord: UploadTaskRecord) throws -> Bool {
		// The same check in `execute(task:)` comes too late, because the adoption is already stored by then.
		try provider.refuseFinishedTransfer()
		switch try uploadTaskManager.adoptCloudFile(for: taskRecord, cloudItemMetadata: cloudItemMetadata, contentHash: contentHash) {
		case .adopted:
			DDLogInfo("Upload of item \(taskRecord.correspondingItem) recognized the file that an earlier attempt sent")
			return true
		case .attemptIsNoLongerCurrent:
			return false
		case .nameIsTaken:
			throw CloudProviderError.itemAlreadyExists
		case .heldBack:
			throw heldBackError(for: taskRecord, reason: "a deletion or another upload of the item came in between")
		}
	}

	/// Stores the hash before it sends the file, so that a later attempt recognizes the file if this one breaks off after the cloud took it.
	private func createFile(_ snapshot: Snapshot, earlierContentHash: String?, for uploadTask: UploadTask, taskRecord: UploadTaskRecord, progress: Progress) async throws -> FinishedTransfer? {
		guard try uploadTaskManager.storeSentContentHash(snapshot.contentHash, replacing: earlierContentHash, for: taskRecord) else {
			guard try isStillCurrent(taskRecord) else {
				return nil
			}
			throw heldBackError(for: taskRecord, reason: "another upload of the item changed its record")
		}
		do {
			return try await send(snapshot, for: uploadTask, mode: .createOnly, progress: progress)
		} catch CloudProviderError.invalidPath {
			// Nothing was sent, so the hash is taken back. With it, a later attempt could take another device's equal file for the item's own.
			takeBackSentContentHash(snapshot.contentHash, restoring: earlierContentHash, for: taskRecord)
			throw CloudProviderError.invalidPath
		} catch CloudProviderError.itemAlreadyExists {
			takeBackSentContentHash(snapshot.contentHash, restoring: earlierContentHash ?? UploadTaskRecord.collidedContentHash, for: taskRecord)
			guard earlierContentHash != nil else {
				throw CloudProviderError.itemAlreadyExists
			}
			throw heldBackError(for: taskRecord, reason: "the file of an earlier attempt may have arrived late")
		}
	}

	private func takeBackSentContentHash(_ contentHash: String, restoring earlierContentHash: String?, for taskRecord: UploadTaskRecord) {
		do {
			try uploadTaskManager.replaceSentContentHash(contentHash, with: earlierContentHash, forItemWithID: taskRecord.correspondingItem)
		} catch {
			DDLogError("Taking back the hash of item \(taskRecord.correspondingItem) after its refused upload failed with \(error)")
		}
	}

	/**
	 Looks for a file with the given contents.

	 Returns `nil` when the cloud holds nothing at the path, or only an empty remainder of a broken-off upload. The Microsoft Graph provider can replace such a remainder even with `.createOnly`, and the others refuse the upload.

	 Throws `itemAlreadyExists` when the cloud holds another file or a folder, and a `CryptoError` when it holds a file that can't be decrypted. Holds the edit back when the downloaded contents can be outdated.

	 - Parameter size: If given, a file that the cloud reports with another size isn't downloaded.
	 */
	private func fetchFile(at cloudPath: CloudPath, withContentHash contentHash: String, size: Int? = nil, for taskRecord: UploadTaskRecord) async throws -> CloudItemMetadata? {
		do {
			let cloudItemMetadata = try await provider.fetchItemMetadata(at: cloudPath)
			guard cloudItemMetadata.itemType == .file else {
				throw CloudProviderError.itemAlreadyExists
			}
			if let size, let cloudSize = cloudItemMetadata.size, size != cloudSize {
				throw CloudProviderError.itemAlreadyExists
			}
			return try await withScratchFolder { scratchFolder in
				let cloudVersionURL = scratchFolder.appendingPathComponent("CloudVersion")
				guard let cloudVersion = try await self.downloadCloudVersion(reportedAs: cloudItemMetadata, at: cloudPath, to: cloudVersionURL, for: taskRecord) else {
					return nil
				}
				guard cloudVersion.contentHash == contentHash else {
					throw CloudProviderError.itemAlreadyExists
				}
				return cloudVersion.metadata
			}
		} catch CloudProviderError.itemNotFound {
			return nil
		}
	}

	// MARK: - Outcome

	/// - Parameter finishedTransfer: The upload when only the bookkeeping after it failed.
	private func recordFailure(_ error: Error, of taskRecord: UploadTaskRecord, finishedTransfer: FinishedTransfer?) throws -> FileProviderItem {
		DDLogError("Upload of item \(taskRecord.correspondingItem) failed with \(error)")
		if let scheduledUpload, scheduledUpload.isContinuedByAnotherUpload, finishedTransfer == nil {
			return try makeItem(for: itemMetadataManager.getCachedMetadata(for: taskRecord.correspondingItem))
		}
		var convertedError = scheduledUpload?.pause ?? error.toPresentableError()
		// Once the new key is trusted, the upload is tried again like one that lost the connection.
		if convertedError.isTransientConnectivityError || error.isServerKeyChangedError && scheduledUpload?.pause == nil {
			convertedError = NSFileProviderError(.serverUnreachable)
		}
		return try makeItem(for: uploadTaskManager.recordFailure(of: taskRecord, error: convertedError as NSError, finishedTransfer: finishedTransfer))
	}

	/// - Parameter itemMetadata: The item's current row, or `nil` when the item is gone.
	private func makeItem(for itemMetadata: ItemMetadata?) throws -> FileProviderItem {
		guard let itemMetadata = itemMetadata else {
			throw NSFileProviderError(.noSuchItem)
		}
		return FileProviderItem.item(from: itemMetadata, domainIdentifier: domainIdentifier, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager)
	}
}

private extension CloudUploadMode {
	static func replacing(_ version: CloudItemVersion?) -> CloudUploadMode {
		return version.map { .replaceVersion($0) } ?? .replace
	}
}
