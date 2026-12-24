//
//  UploadTaskExecutor.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptoKit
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

	let provider: CloudProvider
	let cachedFileManager: CachedFileManager
	let itemMetadataManager: ItemMetadataManager
	let uploadTaskManager: UploadTaskManager
	let domainIdentifier: NSFileProviderDomainIdentifier
	let progressManager: ProgressManagerType
	private let limiter: ConcurrencyLimiter
	private let onCloudVersionCopied: (@Sendable (Int64) -> Void)?
	@Dependency(\.permissionProvider) private var permissionProvider

	init(domainIdentifier: NSFileProviderDomainIdentifier,
	     provider: CloudProvider,
	     cachedFileManager: CachedFileManager,
	     itemMetadataManager: ItemMetadataManager,
	     uploadTaskManager: UploadTaskManager,
	     limiter: ConcurrencyLimiter,
	     progressManager: ProgressManagerType = InMemoryProgressManager.shared,
	     onCloudVersionCopied: (@Sendable (Int64) -> Void)? = nil) {
		self.domainIdentifier = domainIdentifier
		self.provider = provider
		self.cachedFileManager = cachedFileManager
		self.itemMetadataManager = itemMetadataManager
		self.uploadTaskManager = uploadTaskManager
		self.limiter = limiter
		self.progressManager = progressManager
		self.onCloudVersionCopied = onCloudVersionCopied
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
				return try await self.transfer(claim, for: uploadTask, progress: progress)
			}
			if let upload = upload {
				return try makeItem(for: uploadTaskManager.finishUpload(of: taskRecord, cloudItemMetadata: upload.cloudItemMetadata, uploadedSize: upload.uploadedSize))
			}
		} catch {
			return try recordFailure(error, of: taskRecord, cloudItemMetadata: upload?.cloudItemMetadata)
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

	private struct FinishedTransfer {
		let cloudItemMetadata: CloudItemMetadata
		let uploadedSize: Int?
	}

	/// Reads the file's size as late as possible, because the file can change while the upload waits for its permit or compares with the cloud. The claimed row tells whether an earlier upload of the item created the cloud file meanwhile.
	private func transfer(_ claim: RegisteredUpload, for uploadTask: UploadTask, progress: Progress) async throws -> FinishedTransfer? {
		guard let localURL = try cachedFileManager.getLocalCachedFileInfo(for: claim.itemMetadata)?.localURL else {
			throw NSFileProviderError(.noSuchItem)
		}
		var uploadedSize = try getSize(ofFileAt: localURL)
		var replaceExisting = !claim.itemMetadata.isPlaceholderItem
		let comparesWithCloud = claim.taskRecord.comparesWithCloud && !claim.itemMetadata.isPlaceholderItem
		if comparesWithCloud {
			switch try await compareWithCloud(claim, for: uploadTask, localURL: localURL) {
			case .mayReplaceCloudVersion:
				break
			case .isGoneInTheCloud:
				replaceExisting = false
			case let .isAlreadyInTheCloud(cloudItemMetadata):
				DDLogInfo("Upload of item \(uploadTask.taskRecord.correspondingItem) found its contents in the cloud")
				return FinishedTransfer(cloudItemMetadata: cloudItemMetadata, uploadedSize: uploadedSize)
			case .attemptIsNoLongerCurrent:
				return nil
			}
			guard try isStillCurrent(claim.taskRecord) else {
				return nil
			}
			uploadedSize = try getSize(ofFileAt: localURL)
		}
		let cloudItemMetadata: CloudItemMetadata
		do {
			cloudItemMetadata = try await provider.uploadFile(from: localURL,
			                                                  to: uploadTask.cloudPath,
			                                                  replaceExisting: replaceExisting,
			                                                  progress: progress,
			                                                  onTaskCreation: uploadTask.onURLSessionTaskCreation)
		} catch CloudProviderError.itemAlreadyExists where comparesWithCloud && !replaceExisting {
			// The next attempt has to compare with it. As a name collision, the failure would keep a later deletion of the item from reaching the cloud.
			throw heldBackError(for: claim.taskRecord, reason: "the file was created again in the cloud")
		}
		if uploadedSize != cloudItemMetadata.size {
			// Some cloud providers (including WebDAV) cannot guarantee that the metadata belongs to the uploaded version.
			DDLogInfo("Upload of item \(uploadTask.taskRecord.correspondingItem) received metadata of a different size: localSize = \(uploadedSize ?? -1); cloudItemSize = \(cloudItemMetadata.size ?? -1)")
		}
		return FinishedTransfer(cloudItemMetadata: cloudItemMetadata, uploadedSize: uploadedSize)
	}

	private func getSize(ofFileAt localURL: URL) throws -> Int? {
		do {
			return try FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int
		} catch CocoaError.fileReadNoSuchFile {
			throw NSFileProviderError(.noSuchItem)
		}
	}

	private func isStillCurrent(_ taskRecord: UploadTaskRecord) throws -> Bool {
		return try uploadTaskManager.getTaskRecord(for: taskRecord.correspondingItem)?.isSameAttempt(as: taskRecord) ?? false
	}

	// MARK: - Comparison with the Cloud

	private enum CloudComparison {
		case mayReplaceCloudVersion
		case isGoneInTheCloud
		case isAlreadyInTheCloud(CloudItemMetadata)
		case attemptIsNoLongerCurrent
	}

	/**
	 Looks for a cloud version that the edit isn't based on, and stores it in the cloud as a copy next to the item before the edit may replace it.

	 The provider can't make a replacement conditional on the file's version, so a change after this check is overwritten.
	 */
	private func compareWithCloud(_ claim: RegisteredUpload, for uploadTask: UploadTask, localURL: URL) async throws -> CloudComparison {
		// A refused move can put the item back while an upload for its target waits. An ancestor's move doesn't count, because an upload that was scheduled before it goes to the old path, and the move carries the file along.
		guard claim.itemMetadata.name == uploadTask.itemMetadata.name, claim.itemMetadata.parentID == uploadTask.itemMetadata.parentID else {
			throw heldBackError(for: claim.taskRecord, reason: "the item has another name or parent now")
		}
		let cloudPath = uploadTask.cloudPath
		do {
			let cloudItemMetadata = try await provider.fetchItemMetadata(at: cloudPath)
			guard cloudItemMetadata.itemType == .file else {
				// The upload refuses to replace it.
				return .mayReplaceCloudVersion
			}
			if cloudItemMetadata.lastModifiedDate.isSameCloudVersion(as: claim.taskRecord.baseCloudDate) {
				return .mayReplaceCloudVersion
			}
			do {
				return try await keepCloudVersion(at: cloudPath, besides: claim, localURL: localURL)
			} catch CryptoError.unauthenticCiphertext where cloudItemMetadata.size == 0 {
				// An upload that broke off can leave an empty file, which holds nothing to keep. An intact file has a header even if its contents are empty.
				return .mayReplaceCloudVersion
			}
		} catch CloudProviderError.itemNotFound {
			// The upload then refuses to replace a file, in case it is there after all.
			return .isGoneInTheCloud
		}
	}

	private func keepCloudVersion(at cloudPath: CloudPath, besides claim: RegisteredUpload, localURL: URL) async throws -> CloudComparison {
		let scratchFolder = try AppTemporaryDirectory.makeScratchFolder()
		defer {
			do {
				try FileManager.default.removeItem(at: scratchFolder)
			} catch {
				DDLogError("Removing the downloaded cloud version failed with \(error.domainAndCode)")
			}
		}
		let cloudVersionURL = scratchFolder.appendingPathComponent("CloudVersion")
		let cloudVersion = try await provider.downloadFile(from: cloudPath, to: cloudVersionURL, progress: nil, onTaskCreation: nil)
		let contentHash = try await Self.hash(ofFileAt: cloudVersionURL)
		if try await Self.hash(ofFileAt: localURL) == contentHash {
			return .isAlreadyInTheCloud(cloudVersion)
		}
		guard try await storeCopy(ofFileAt: cloudVersionURL, size: cloudVersion.size, contentHash: contentHash, nextTo: cloudPath, for: claim.taskRecord) else {
			return .attemptIsNoLongerCurrent
		}
		DDLogInfo("Upload of item \(claim.taskRecord.correspondingItem) kept a newer cloud version as a copy")
		onCloudVersionCopied?(claim.itemMetadata.parentID)
		let currentDate = try await provider.fetchItemMetadata(at: cloudPath).lastModifiedDate
		if cloudVersion.lastModifiedDate != nil, !currentDate.isSameCloudVersion(as: cloudVersion.lastModifiedDate) {
			throw heldBackError(for: claim.taskRecord, reason: "the cloud version changed again")
		}
		return .mayReplaceCloudVersion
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
				let copy = try await provider.uploadFile(from: cloudVersionURL, to: copyCloudPath, replaceExisting: false, progress: nil, onTaskCreation: nil)
				guard copy.size == size else {
					throw heldBackError(for: taskRecord, reason: "the stored copy has another size")
				}
				return true
			} catch CloudProviderError.itemNotFound {
				// Passed on, it would count as the original being gone.
				throw heldBackError(for: taskRecord, reason: "the copy is missing after its upload")
			} catch CloudProviderError.itemAlreadyExists {
				let existingFileURL = cloudVersionURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
				if try await isFile(at: copyCloudPath, withContentHash: contentHash, downloadingTo: existingFileURL) {
					return true
				}
			}
		}
		// Not a File Provider name collision, which would keep a later deletion of the item from reaching the cloud.
		throw CocoaError(.fileWriteFileExists)
	}

	/// Also `false` for a file that can't be decrypted, because a transfer that broke off can leave one.
	private func isFile(at cloudPath: CloudPath, withContentHash contentHash: String, downloadingTo localURL: URL) async throws -> Bool {
		defer {
			try? FileManager.default.removeItem(at: localURL)
		}
		do {
			_ = try await provider.downloadFile(from: cloudPath, to: localURL, progress: nil, onTaskCreation: nil)
		} catch CloudProviderError.itemTypeMismatch, CloudProviderError.itemNotFound, CryptoError.unauthenticCiphertext {
			return false
		}
		return try await Self.hash(ofFileAt: localURL) == contentHash
	}

	@concurrent
	private nonisolated static func hash(ofFileAt url: URL) async throws -> String {
		let fileHandle = try FileHandle(forReadingFrom: url)
		defer {
			try? fileHandle.close()
		}
		var hasher = SHA256()
		// Without a pool per chunk, the whole file would stay in memory until the end.
		while try autoreleasepool(invoking: {
			guard let chunk = try fileHandle.read(upToCount: 1024 * 1024), !chunk.isEmpty else {
				return false
			}
			hasher.update(data: chunk)
			return true
		}) {}
		return hasher.finalize().map { String(format: "%02X", $0) }.joined()
	}

	/// Counts as a connectivity failure, so that the next unlock tries again.
	private func heldBackError(for taskRecord: UploadTaskRecord, reason: String) -> Error {
		DDLogInfo("Upload of item \(taskRecord.correspondingItem) holds the edit back, because \(reason)")
		return NSFileProviderError(.serverUnreachable)
	}

	// MARK: - Outcome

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
