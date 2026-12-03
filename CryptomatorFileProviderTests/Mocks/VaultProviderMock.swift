//
//  VaultProviderMock.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
import os
@testable import CryptomatorFileProvider

/// Answers every folder move with a receipt by default, and records the calls that mutate the vault, flagging any two that overlap.
final class VaultProviderMock: VaultProvider, Sendable {
	typealias OnCommit = @concurrent @Sendable (VaultMoveReceipt) async throws -> Void

	struct Responses {
		var moveFolder: (@Sendable (CloudPath, CloudPath, OnCommit) async throws -> Void)?
		var cleanupMoveSource: (@Sendable (VaultMoveReceipt) async throws -> VaultMoveCleanupResult)?
		var deleteFolder: (@Sendable (CloudPath) async throws -> Void)?
		var fetchItemMetadata: (@Sendable (CloudPath) async throws -> CloudItemMetadata)?
		var moveFile: (@Sendable (CloudPath, CloudPath) async throws -> Void)?
		var deleteFile: (@Sendable (CloudPath) async throws -> Void)?
	}

	private struct Record {
		var calls = [String]()
		var cleanedUpReceipts = [VaultMoveReceipt]()
		var runningMutations = 0
		var overlapDetected = false
	}

	enum MockError: Error {
		case notMocked
	}

	private let responseState = OSAllocatedUnfairLock(initialState: Responses())
	private let record = OSAllocatedUnfairLock(initialState: Record())

	var responses: Responses {
		get { responseState.withLock { $0 } }
		set { responseState.withLock { $0 = newValue } }
	}

	var calls: [String] {
		record.withLock { $0.calls }
	}

	var cleanedUpReceipts: [VaultMoveReceipt] {
		record.withLock { $0.cleanedUpReceipts }
	}

	var overlapDetected: Bool {
		record.withLock { $0.overlapDetected }
	}

	/// A receipt of the library's persisted version 1, whose source is `<sourceName>.c9r`.
	static func receipt(sourceName: String = "a") -> VaultMoveReceipt {
		let json = #"{"version":1,"layout":"c9r","vaultBinding":"binding","sourceReference":["d","AB","CDEFGHIJKLMNOPQRSTUVWXYZ234567","\#(sourceName).c9r"],"targetReference":["d","AB","CDEFGHIJKLMNOPQRSTUVWXYZ234567","b.c9s"],"dirId":"ZGlyLWlk","targetAncestors":[{"reference":["d","AB","CDEFGHIJKLMNOPQRSTUVWXYZ234567","p.c9r"],"dirId":"cGFyZW50LWlk"}]}"#
		// swiftlint:disable:next force_try
		return try! JSONDecoder().decode(VaultMoveReceipt.self, from: Data(json.utf8))
	}

	static func encodedReceipt(sourceName: String = "a") -> Data {
		// swiftlint:disable:next force_try
		return try! JSONEncoder().encode(receipt(sourceName: sourceName))
	}

	private func recordMutation<T>(_ call: String, _ body: () async throws -> T) async throws -> T {
		record.withLock { record in
			record.calls.append(call)
			if record.runningMutations > 0 {
				record.overlapDetected = true
			}
			record.runningMutations += 1
		}
		defer {
			record.withLock { $0.runningMutations -= 1 }
		}
		return try await body()
	}

	// MARK: - VaultProvider

	@concurrent
	func moveFolder(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath, onCommit: @escaping @concurrent @Sendable (VaultMoveReceipt) async throws -> Void) async throws {
		try await recordMutation("moveFolder \(sourceCloudPath.path) \(targetCloudPath.path)") {
			if let response = responses.moveFolder {
				try await response(sourceCloudPath, targetCloudPath, onCommit)
			} else {
				try await onCommit(Self.receipt())
			}
		}
	}

	@concurrent
	func cleanupMoveSource(_ receipt: VaultMoveReceipt) async throws -> VaultMoveCleanupResult {
		try await recordMutation("cleanupMoveSource") {
			record.withLock { $0.cleanedUpReceipts.append(receipt) }
			return try await responses.cleanupMoveSource?(receipt) ?? .resolved
		}
	}

	// MARK: - CloudProvider

	@concurrent
	func fetchItemMetadata(at cloudPath: CloudPath) async throws -> CloudItemMetadata {
		guard let response = responses.fetchItemMetadata else {
			throw MockError.notMocked
		}
		return try await response(cloudPath)
	}

	@concurrent
	func fetchItemList(forFolderAt cloudPath: CloudPath, withPageToken pageToken: String?) async throws -> CloudItemList {
		throw MockError.notMocked
	}

	@concurrent
	func downloadFile(from cloudPath: CloudPath, to localURL: URL, progress: Progress?, onTaskCreation: URLSessionDownloadTaskCreationHook?) async throws -> CloudItemMetadata {
		throw MockError.notMocked
	}

	@concurrent
	func uploadFile(from localURL: URL, to cloudPath: CloudPath, replaceExisting: Bool, progress: Progress?, onTaskCreation: URLSessionUploadTaskCreationHook?) async throws -> CloudItemMetadata {
		throw MockError.notMocked
	}

	@concurrent
	func createFolder(at cloudPath: CloudPath) async throws {
		throw MockError.notMocked
	}

	@concurrent
	func deleteFile(at cloudPath: CloudPath) async throws {
		record.withLock { $0.calls.append("deleteFile \(cloudPath.path)") }
		try await responses.deleteFile?(cloudPath)
	}

	@concurrent
	func deleteFolder(at cloudPath: CloudPath) async throws {
		try await recordMutation("deleteFolder \(cloudPath.path)") {
			try await responses.deleteFolder?(cloudPath)
		}
	}

	@concurrent
	func moveFile(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {
		record.withLock { $0.calls.append("moveFile \(sourceCloudPath.path) \(targetCloudPath.path)") }
		try await responses.moveFile?(sourceCloudPath, targetCloudPath)
	}

	@concurrent
	func moveFolder(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {
		try await moveFolder(from: sourceCloudPath, to: targetCloudPath) { _ in }
	}
}
