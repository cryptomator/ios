//
//  UploadTaskManagerMock.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 16.03.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import FileProvider
import Foundation
@testable import CryptomatorFileProvider

// swiftlint:disable all
/// @unchecked Sendable: test double, never touched concurrently
final class UploadTaskManagerMock: UploadTaskManager, @unchecked Sendable {
	/// Hold the rows and cached files that the default implementations change, as the real manager does in the same write.
	weak var metadataManager: CloudTaskExecutorTestCase.MetadataManagerMock?
	weak var cachedFileManager: CloudTaskExecutorTestCase.CachedFileManagerMock?
	/// The records that the default implementations keep, which `getTaskRecord(for:)` hands back unless it is stubbed.
	private(set) var taskRecords = [Int64: UploadTaskRecord]()

	/// Mirrors `startAttempt` of `UploadTaskDBManager`. A restart, or a claim without a registration, sends the file that the cached file's entry describes.
	private func startAttempt(_ attemptID: UUID = UUID(), forItemWithID id: Int64, savedFileURL: URL? = nil) -> UploadTaskRecord {
		let baseRecord = taskRecords[id] ?? makeFirstTaskRecord(forItemWithID: id, savedFileURL: savedFileURL ?? cachedFileManager?.cachedLocalFileInfo[id]?.localURL)
		let taskRecord = UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: attemptID, baseCloudDate: baseRecord.baseCloudDate, baseContentHash: baseRecord.baseContentHash)
		taskRecords[id] = taskRecord
		return taskRecord
	}

	/// Mirrors `makeTaskRecord` of `UploadTaskDBManager`.
	private func makeFirstTaskRecord(forItemWithID id: Int64, savedFileURL: URL?) -> UploadTaskRecord {
		var taskRecord = UploadTaskRecord(correspondingItem: id)
		if metadataManager?.cachedMetadata[id]?.isPlaceholderItem != true, let savedFileURL = savedFileURL, let cachedFile = cachedFileManager?.cachedLocalFileInfo[id], cachedFile.protection == .none, cachedFile.describesFile(at: savedFileURL) {
			taskRecord.baseCloudDate = cachedFile.lastModifiedDate
			taskRecord.baseContentHash = cachedFile.contentHash
		}
		return taskRecord
	}

	/// Whether a later attempt holds the item's record. Without any record, an upload that a test never registered counts as the current one.
	private func isReplaced(_ taskRecord: UploadTaskRecord) -> Bool {
		return taskRecords[taskRecord.correspondingItem] != nil && !isCurrent(taskRecord)
	}

	private func isCurrent(_ taskRecord: UploadTaskRecord) -> Bool {
		return taskRecords[taskRecord.correspondingItem]?.isSameAttempt(as: taskRecord) ?? false
	}

	// MARK: - registerUpload

	var registerUploadThrowableError: Error?
	var registerUploadCallsCount = 0
	var registerUploadCalled: Bool {
		registerUploadCallsCount > 0
	}

	var registerUploadReceivedInvocations: [(id: Int64, localURL: URL, lastModifiedDate: Date?)] = []

	/// Never lets a save wait. The tests of the real manager cover when it does.
	func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> RegisteredUpload? {
		if let error = registerUploadThrowableError {
			throw error
		}
		registerUploadCallsCount += 1
		registerUploadReceivedInvocations.append((id: id, localURL: localURL, lastModifiedDate: lastModifiedDate))
		guard let metadataManager = metadataManager else {
			throw DBManagerError.missingItemMetadata
		}
		let itemMetadata = try metadataManager.setStatusCode(to: .isUploading, forItemWithID: id, clearingPlaceholderFlag: false)
		let taskRecord = startAttempt(forItemWithID: id, savedFileURL: localURL)
		try cachedFileManager?.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate)
		return RegisteredUpload(taskRecord: taskRecord, itemMetadata: itemMetadata)
	}

	// MARK: - registerWaitingEdit

	/// No edit waits, because every item has one file here.
	func registerWaitingEdit(forItemWithID _: Int64) throws -> RegisteredUpload? {
		return nil
	}

	// MARK: - restartUpload

	var restartUploadThrowableError: Error?
	/// The restarts of both `restartUpload` functions. `taskRecord` is `nil` for a restart of whatever attempt is current.
	var restartUploadReceivedInvocations: [(id: Int64, taskRecord: UploadTaskRecord?)] = []
	var restartUploadClosure: ((Int64) throws -> RegisteredUpload?)?

	func restartUpload(forItemWithID id: Int64) throws -> RegisteredUpload? {
		return try restartUpload(forItemWithID: id, taskRecord: nil)
	}

	func restartUpload(of taskRecord: UploadTaskRecord) throws -> RegisteredUpload? {
		return try restartUpload(forItemWithID: taskRecord.correspondingItem, taskRecord: taskRecord)
	}

	/// Restarts successfully for every item that has a row.
	private func restartUpload(forItemWithID id: Int64, taskRecord: UploadTaskRecord?) throws -> RegisteredUpload? {
		if let error = restartUploadThrowableError {
			throw error
		}
		restartUploadReceivedInvocations.append((id: id, taskRecord: taskRecord))
		if let restartUploadClosure = restartUploadClosure {
			return try restartUploadClosure(id)
		}
		guard let itemMetadata = try metadataManager?.setStatusCode(to: .isUploading, forItemWithID: id, clearingPlaceholderFlag: false) else {
			return nil
		}
		return RegisteredUpload(taskRecord: startAttempt(forItemWithID: id), itemMetadata: itemMetadata)
	}

	// MARK: - claimUpload

	var claimUploadThrowableError: Error?
	var claimUploadReceivedInvocations: [Int64] = []
	var claimUploadClosure: ((Int64) throws -> RegisteredUpload?)?

	/// Claims successfully for every item that has a row, also without a registration.
	func claimUpload(forItemWithID id: Int64) throws -> RegisteredUpload? {
		if let error = claimUploadThrowableError {
			throw error
		}
		claimUploadReceivedInvocations.append(id)
		if let claimUploadClosure = claimUploadClosure {
			return try claimUploadClosure(id)
		}
		return try metadataManager?.getCachedMetadata(for: id).map {
			RegisteredUpload(taskRecord: startAttempt(taskRecords[id]?.attemptID ?? UUID(), forItemWithID: id), itemMetadata: $0)
		}
	}

	// MARK: - finishUpload

	var finishUploadThrowableError: Error?
	var finishUploadReceivedInvocations: [(taskRecord: UploadTaskRecord, transfer: FinishedTransfer)] = []

	/// Never refuses the item its cloud file. The tests of the real manager cover when it does.
	func finishUpload(of taskRecord: UploadTaskRecord, transfer: FinishedTransfer) throws -> ItemMetadata? {
		if let error = finishUploadThrowableError {
			throw error
		}
		finishUploadReceivedInvocations.append((taskRecord: taskRecord, transfer: transfer))
		let id = taskRecord.correspondingItem
		guard let metadataManager = metadataManager, metadataManager.cachedMetadata[id] != nil else {
			return nil
		}
		let isReplaced = isReplaced(taskRecord)
		if isReplaced {
			taskRecords[id]?.setBase(to: transfer)
		} else {
			taskRecords[id] = nil
			cachedFileManager?.cachedLocalFileInfo[id]?.lastModifiedDate = transfer.uploadedCloudDate
			cachedFileManager?.cachedLocalFileInfo[id]?.contentHash = transfer.contentHash
		}
		let itemMetadata = try metadataManager.setStatusCode(to: taskRecords[id]?.itemStatus ?? .isUploaded, forItemWithID: id, clearingPlaceholderFlag: true)
		itemMetadata.size = transfer.cloudItemMetadata.size
		itemMetadata.lastModifiedDate = transfer.cloudItemMetadata.lastModifiedDate
		return itemMetadata
	}

	// MARK: - recordFailure

	var recordFailureThrowableError: Error?
	/// The failures of both `recordFailure` functions. `taskRecord` is `nil` for a failure that belongs to no attempt.
	var recordFailureReceivedInvocations: [(id: Int64, taskRecord: UploadTaskRecord?, error: NSError, finishedTransfer: FinishedTransfer?)] = []
	var recordFailureCalled: Bool {
		!recordFailureReceivedInvocations.isEmpty
	}

	func recordFailure(of taskRecord: UploadTaskRecord, error: NSError, finishedTransfer: FinishedTransfer?) throws -> ItemMetadata? {
		return try recordFailure(forItemWithID: taskRecord.correspondingItem, taskRecord: taskRecord, error: error, finishedTransfer: finishedTransfer)
	}

	func pauseUploads(_: [(taskRecord: UploadTaskRecord, error: UploadPauseError)]) throws -> [ItemMetadata] {
		return []
	}

	func recordFailure(forItemWithID id: Int64, savedFileURL: URL?, error: NSError) throws -> ItemMetadata? {
		return try recordFailure(forItemWithID: id, taskRecord: nil, savedFileURL: savedFileURL, error: error, finishedTransfer: nil)
	}

	private func recordFailure(forItemWithID id: Int64, taskRecord: UploadTaskRecord?, savedFileURL: URL? = nil, error: NSError, finishedTransfer: FinishedTransfer?) throws -> ItemMetadata? {
		if let error = recordFailureThrowableError {
			throw error
		}
		recordFailureReceivedInvocations.append((id: id, taskRecord: taskRecord, error: error, finishedTransfer: finishedTransfer))
		guard let metadataManager = metadataManager, metadataManager.cachedMetadata[id] != nil else {
			return nil
		}
		if let finishedTransfer = finishedTransfer {
			taskRecords[id]?.setBase(to: finishedTransfer)
		}
		if let taskRecord = taskRecord, isReplaced(taskRecord) {
			return try metadataManager.setStatusCode(to: taskRecords[id]?.itemStatus ?? .isUploading, forItemWithID: id, clearingPlaceholderFlag: finishedTransfer != nil)
		}
		var failedTaskRecord = taskRecords[id] ?? makeFirstTaskRecord(forItemWithID: id, savedFileURL: savedFileURL)
		failedTaskRecord.lastFailedUploadDate = Date()
		failedTaskRecord.uploadErrorCode = error.code
		failedTaskRecord.uploadErrorDomain = error.domain
		failedTaskRecord.attemptID = taskRecord?.attemptID ?? UUID()
		let itemMetadata = try metadataManager.setStatusCode(to: .uploadError, forItemWithID: id, clearingPlaceholderFlag: finishedTransfer != nil)
		if failedTaskRecord.failed(with: .filenameCollision), itemMetadata.type == .file {
			failedTaskRecord.baseContentHash = UploadTaskRecord.collidedContentHash
			itemMetadata.isPlaceholderItem = true
			itemMetadata.isMaybeOutdated = false
			metadataManager.store(itemMetadata)
		}
		taskRecords[id] = failedTaskRecord
		if let savedFileURL = savedFileURL, FileManager.default.fileExists(atPath: savedFileURL.path) {
			if cachedFileManager?.cachedLocalFileInfo[id]?.describesFile(at: savedFileURL) == true {
				cachedFileManager?.cachedLocalFileInfo[id]?.protection = .none
			} else {
				try cachedFileManager?.cacheLocalFileInfo(for: id, localURL: savedFileURL, lastModifiedDate: nil)
			}
		}
		return itemMetadata
	}

	// MARK: - Ownership of the Cloud File

	func forgetBaseCloudDate(forItemWithID id: Int64) throws {
		taskRecords[id]?.baseCloudDate = nil
	}

	func storeSentContentHash(_ contentHash: String, replacing expectedContentHash: String?, for taskRecord: UploadTaskRecord) throws -> Bool {
		guard isCurrent(taskRecord), taskRecords[taskRecord.correspondingItem]?.baseContentHash == expectedContentHash else {
			return false
		}
		taskRecords[taskRecord.correspondingItem]?.baseContentHash = contentHash
		return true
	}

	func replaceSentContentHash(_ contentHash: String, with earlierContentHash: String?, forItemWithID id: Int64) throws {
		if taskRecords[id]?.baseContentHash == contentHash {
			taskRecords[id]?.baseContentHash = earlierContentHash
		}
	}

	/// Knows nothing of pending moves.
	func isNameHeldByAnotherItem(forItemWithID id: Int64) throws -> Bool {
		guard let rows = metadataManager?.cachedMetadata, let itemMetadata = rows[id] else {
			return false
		}
		return rows.values.contains { $0.id != id && $0.parentID == itemMetadata.parentID && $0.name == itemMetadata.name && !$0.isPlaceholderItem }
	}

	/// Adopts every file. The tests of the real manager cover what it refuses.
	func adoptCloudFile(for taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata, contentHash _: String) throws -> CloudFileAdoption {
		try metadataManager?.setStatusCode(to: .isUploading, forItemWithID: taskRecord.correspondingItem, clearingPlaceholderFlag: true)
		taskRecords[taskRecord.correspondingItem]?.baseCloudDate = cloudItemMetadata.lastModifiedDate
		return .adopted
	}

	// MARK: - getTaskRecord

	var getTaskRecordForThrowableError: Error?
	var getTaskRecordForCallsCount = 0
	var getTaskRecordForCalled: Bool {
		getTaskRecordForCallsCount > 0
	}

	var getTaskRecordForReceivedId: Int64?
	var getTaskRecordForReceivedInvocations: [Int64] = []
	var getTaskRecordForReturnValue: UploadTaskRecord?
	var getTaskRecordForClosure: ((Int64) throws -> UploadTaskRecord?)?

	func getTaskRecord(for id: Int64) throws -> UploadTaskRecord? {
		if let error = getTaskRecordForThrowableError {
			throw error
		}
		getTaskRecordForCallsCount += 1
		getTaskRecordForReceivedId = id
		getTaskRecordForReceivedInvocations.append(id)
		return try getTaskRecordForClosure.map({ try $0(id) }) ?? getTaskRecordForReturnValue ?? taskRecords[id]
	}

	// MARK: - getCorrespondingTaskRecords

	var getCorrespondingTaskRecordsIdsThrowableError: Error?
	var getCorrespondingTaskRecordsIdsCallsCount = 0
	var getCorrespondingTaskRecordsIdsCalled: Bool {
		getCorrespondingTaskRecordsIdsCallsCount > 0
	}

	var getCorrespondingTaskRecordsIdsReceivedIds: [Int64]?
	var getCorrespondingTaskRecordsIdsReceivedInvocations: [[Int64]] = []
	var getCorrespondingTaskRecordsIdsReturnValue: [UploadTaskRecord?]!
	var getCorrespondingTaskRecordsIdsClosure: (([Int64]) throws -> [UploadTaskRecord?])?

	func getCorrespondingTaskRecords(ids: [Int64]) throws -> [UploadTaskRecord?] {
		if let error = getCorrespondingTaskRecordsIdsThrowableError {
			throw error
		}
		getCorrespondingTaskRecordsIdsCallsCount += 1
		getCorrespondingTaskRecordsIdsReceivedIds = ids
		getCorrespondingTaskRecordsIdsReceivedInvocations.append(ids)
		return try getCorrespondingTaskRecordsIdsClosure.map({ try $0(ids) }) ?? getCorrespondingTaskRecordsIdsReturnValue
	}

	// MARK: - removeTaskRecord

	var removeTaskRecordForThrowableError: Error?
	var removeTaskRecordForCallsCount = 0
	var removeTaskRecordForCalled: Bool {
		removeTaskRecordForCallsCount > 0
	}

	var removeTaskRecordForReceivedId: Int64?
	var removeTaskRecordForReceivedInvocations: [Int64] = []
	var removeTaskRecordForClosure: ((Int64) throws -> Void)?

	func removeTaskRecord(for id: Int64) throws {
		if let error = removeTaskRecordForThrowableError {
			throw error
		}
		removeTaskRecordForCallsCount += 1
		removeTaskRecordForReceivedId = id
		removeTaskRecordForReceivedInvocations.append(id)
		taskRecords[id] = nil
		try removeTaskRecordForClosure?(id)
	}

	// MARK: - getActiveUploadTaskRecords

	var getActiveUploadTaskRecordsThrowableError: Error?
	var getActiveUploadTaskRecordsCallsCount = 0
	var getActiveUploadTaskRecordsCalled: Bool {
		getActiveUploadTaskRecordsCallsCount > 0
	}

	var getActiveUploadTaskRecordsReturnValue: [UploadTaskRecord] = []
	var getActiveUploadTaskRecordsClosure: (() throws -> [UploadTaskRecord])?

	func getActiveUploadTaskRecords() throws -> [UploadTaskRecord] {
		if let error = getActiveUploadTaskRecordsThrowableError {
			throw error
		}
		getActiveUploadTaskRecordsCallsCount += 1
		return try getActiveUploadTaskRecordsClosure.map({ try $0() }) ?? getActiveUploadTaskRecordsReturnValue
	}

	// MARK: - getRetryableUploadTaskRecords

	var getRetryableUploadTaskRecordsThrowableError: Error?
	var getRetryableUploadTaskRecordsCallsCount = 0
	var getRetryableUploadTaskRecordsCalled: Bool {
		getRetryableUploadTaskRecordsCallsCount > 0
	}

	var getRetryableUploadTaskRecordsReturnValue: [UploadTaskRecord] = []
	var getRetryableUploadTaskRecordsClosure: (() throws -> [UploadTaskRecord])?

	func getRetryableUploadTaskRecords() throws -> [UploadTaskRecord] {
		if let error = getRetryableUploadTaskRecordsThrowableError {
			throw error
		}
		getRetryableUploadTaskRecordsCallsCount += 1
		return try getRetryableUploadTaskRecordsClosure.map({ try $0() }) ?? getRetryableUploadTaskRecordsReturnValue
	}

	// MARK: - getPausedUploadTaskRecords

	var getPausedUploadTaskRecordsReturnValue: [UploadTaskRecord] = []

	func getPausedUploadTaskRecords(with errors: [UploadPauseError]) throws -> [UploadTaskRecord] {
		return getPausedUploadTaskRecordsReturnValue.filter { ($0.failedWithError as? UploadPauseError).map(errors.contains) ?? false }
	}

	// MARK: - getIDsOfItemsWithUnreportedEdits

	var getIDsOfItemsWithUnreportedEditsThrowableError: Error?
	var getIDsOfItemsWithUnreportedEditsReturnValue: [Int64] = []

	func getIDsOfItemsWithUnreportedEdits() throws -> [Int64] {
		if let error = getIDsOfItemsWithUnreportedEditsThrowableError {
			throw error
		}
		return getIDsOfItemsWithUnreportedEditsReturnValue
	}

	// MARK: - getTask

	var getTaskForOnURLSessionTaskCreationThrowableError: Error?
	var getTaskForOnURLSessionTaskCreationCallsCount = 0
	var getTaskForOnURLSessionTaskCreationCalled: Bool {
		getTaskForOnURLSessionTaskCreationCallsCount > 0
	}

	var getTaskForOnURLSessionTaskCreationReceivedArguments: (uploadTask: UploadTaskRecord, onURLSessionTaskCreation: URLSessionUploadTaskCreationHook?)?
	var getTaskForOnURLSessionTaskCreationReceivedInvocations: [(uploadTask: UploadTaskRecord, onURLSessionTaskCreation: URLSessionUploadTaskCreationHook?)] = []
	var getTaskForOnURLSessionTaskCreationReturnValue: UploadTask!
	var getTaskForOnURLSessionTaskCreationClosure: ((UploadTaskRecord, URLSessionUploadTaskCreationHook?) throws -> UploadTask)?

	func getTask(for uploadTask: UploadTaskRecord, onURLSessionTaskCreation: URLSessionUploadTaskCreationHook?) throws -> UploadTask {
		if let error = getTaskForOnURLSessionTaskCreationThrowableError {
			throw error
		}
		getTaskForOnURLSessionTaskCreationCallsCount += 1
		getTaskForOnURLSessionTaskCreationReceivedArguments = (uploadTask: uploadTask, onURLSessionTaskCreation: onURLSessionTaskCreation)
		getTaskForOnURLSessionTaskCreationReceivedInvocations.append((uploadTask: uploadTask, onURLSessionTaskCreation: onURLSessionTaskCreation))
		return try getTaskForOnURLSessionTaskCreationClosure.map({ try $0(uploadTask, onURLSessionTaskCreation) }) ?? getTaskForOnURLSessionTaskCreationReturnValue
	}
}

// swiftlint:enable all
