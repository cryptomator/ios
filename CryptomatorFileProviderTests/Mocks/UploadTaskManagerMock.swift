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
	/// The failures recorded by the default implementations, which `getTaskRecord(for:)` hands back unless it is stubbed.
	private var failedTaskRecords = [Int64: UploadTaskRecord]()

	// MARK: - registerUpload

	var registerUploadThrowableError: Error?
	var registerUploadCallsCount = 0
	var registerUploadCalled: Bool {
		registerUploadCallsCount > 0
	}

	var registerUploadReceivedInvocations: [(id: Int64, localURL: URL, lastModifiedDate: Date?)] = []

	func registerUpload(forItemWithID id: Int64, localURL: URL, lastModifiedDate: Date?) throws -> RegisteredUpload {
		if let error = registerUploadThrowableError {
			throw error
		}
		registerUploadCallsCount += 1
		registerUploadReceivedInvocations.append((id: id, localURL: localURL, lastModifiedDate: lastModifiedDate))
		guard let metadataManager = metadataManager else {
			throw DBManagerError.missingItemMetadata
		}
		let itemMetadata = try metadataManager.setStatusCode(to: .isUploading, forItemWithID: id, clearingPlaceholderFlag: false)
		try cachedFileManager?.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: lastModifiedDate)
		failedTaskRecords[id] = nil
		return RegisteredUpload(taskRecord: UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: UUID()), itemMetadata: itemMetadata)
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
		failedTaskRecords[id] = nil
		guard let itemMetadata = try metadataManager?.setStatusCode(to: .isUploading, forItemWithID: id, clearingPlaceholderFlag: false) else {
			return nil
		}
		return RegisteredUpload(taskRecord: UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: UUID()), itemMetadata: itemMetadata)
	}

	// MARK: - claimUpload

	var claimUploadThrowableError: Error?
	var claimUploadReceivedInvocations: [Int64] = []
	var claimUploadClosure: ((Int64) throws -> RegisteredUpload?)?

	/// Claims successfully for every item that has a row.
	func claimUpload(forItemWithID id: Int64) throws -> RegisteredUpload? {
		if let error = claimUploadThrowableError {
			throw error
		}
		claimUploadReceivedInvocations.append(id)
		if let claimUploadClosure = claimUploadClosure {
			return try claimUploadClosure(id)
		}
		failedTaskRecords[id] = nil
		return try metadataManager?.getCachedMetadata(for: id).map {
			RegisteredUpload(taskRecord: UploadTaskRecord(correspondingItem: id, uploadStartedAt: Date(), attemptID: UUID()), itemMetadata: $0)
		}
	}

	// MARK: - finishUpload

	var finishUploadThrowableError: Error?
	var finishUploadReceivedInvocations: [(taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata, uploadedSize: Int?)] = []

	func finishUpload(of taskRecord: UploadTaskRecord, cloudItemMetadata: CloudItemMetadata, uploadedSize: Int?) throws -> ItemMetadata? {
		if let error = finishUploadThrowableError {
			throw error
		}
		finishUploadReceivedInvocations.append((taskRecord: taskRecord, cloudItemMetadata: cloudItemMetadata, uploadedSize: uploadedSize))
		let id = taskRecord.correspondingItem
		guard let metadataManager = metadataManager, metadataManager.cachedMetadata[id] != nil else {
			return nil
		}
		let itemMetadata = try metadataManager.setStatusCode(to: .isUploaded, forItemWithID: id, clearingPlaceholderFlag: true)
		itemMetadata.size = cloudItemMetadata.size
		itemMetadata.lastModifiedDate = cloudItemMetadata.lastModifiedDate
		if let localURL = cachedFileManager?.cachedLocalFileInfo[id]?.localURL {
			try cachedFileManager?.cacheLocalFileInfo(for: id, localURL: localURL, lastModifiedDate: uploadedSize == cloudItemMetadata.size ? cloudItemMetadata.lastModifiedDate : nil)
		}
		return itemMetadata
	}

	// MARK: - recordFailure

	var recordFailureThrowableError: Error?
	/// The failures of both `recordFailure` functions. `taskRecord` is `nil` for a failure that belongs to no attempt.
	var recordFailureReceivedInvocations: [(id: Int64, taskRecord: UploadTaskRecord?, error: NSError, cloudItemMetadata: CloudItemMetadata?)] = []
	var recordFailureCalled: Bool {
		!recordFailureReceivedInvocations.isEmpty
	}

	func recordFailure(of taskRecord: UploadTaskRecord, error: NSError, cloudItemMetadata: CloudItemMetadata?) throws -> ItemMetadata? {
		return try recordFailure(forItemWithID: taskRecord.correspondingItem, taskRecord: taskRecord, error: error, cloudItemMetadata: cloudItemMetadata)
	}

	func recordFailure(forItemWithID id: Int64, error: NSError) throws -> ItemMetadata? {
		return try recordFailure(forItemWithID: id, taskRecord: nil, error: error, cloudItemMetadata: nil)
	}

	private func recordFailure(forItemWithID id: Int64, taskRecord: UploadTaskRecord?, error: NSError, cloudItemMetadata: CloudItemMetadata?) throws -> ItemMetadata? {
		if let error = recordFailureThrowableError {
			throw error
		}
		recordFailureReceivedInvocations.append((id: id, taskRecord: taskRecord, error: error, cloudItemMetadata: cloudItemMetadata))
		guard let metadataManager = metadataManager, metadataManager.cachedMetadata[id] != nil else {
			return nil
		}
		failedTaskRecords[id] = UploadTaskRecord(correspondingItem: id, lastFailedUploadDate: Date(), uploadErrorCode: error.code, uploadErrorDomain: error.domain, uploadStartedAt: nil, attemptID: taskRecord?.attemptID ?? UUID())
		return try metadataManager.setStatusCode(to: .uploadError, forItemWithID: id, clearingPlaceholderFlag: cloudItemMetadata != nil)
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
		return try getTaskRecordForClosure.map({ try $0(id) }) ?? getTaskRecordForReturnValue ?? failedTaskRecords[id]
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
		failedTaskRecords[id] = nil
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
