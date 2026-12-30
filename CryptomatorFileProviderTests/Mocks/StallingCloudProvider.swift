//
//  StallingCloudProvider.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
import os

/// Holds the operations that a test asks for until `release()`, or until their task is cancelled if `cancellation` is `.atOnce`.
final class StallingCloudProvider: CloudProvider, Sendable {
	enum Operation: Hashable {
		case lookup, download, upload, createFolder, delete, move
	}

	enum Cancellation {
		case atOnce, onRelease, ignored
	}

	struct State {
		var held: Set<Operation> = [.upload]
		var cancellation = Cancellation.atOnce
		/// Reported by a transfer once it runs.
		var fraction = 0.5
		var running = [(operation: Operation, cloudPath: CloudPath)]()
		var uploads = [(cloudPath: CloudPath, content: String)]()
		var refusedUploads = [CloudPath]()
		var uploadError: Error?
		var cloudFiles = [CloudPath: (content: String, lastModifiedDate: Date)]()
		var deletionError: Error?
		fileprivate var releaseCount = 0
	}

	private let state = OSAllocatedUnfairLock(uncheckedState: State())

	func configure<T>(_ body: (inout State) -> T) -> T {
		return state.withLockUnchecked { body(&$0) }
	}

	var uploads: [String] {
		return configure { $0.uploads.map { "\($0.cloudPath.path) \($0.content)" } }
	}

	func runningCount(_ operation: Operation) -> Int {
		return configure { $0.running.count { $0.operation == operation } }
	}

	func release() {
		configure { $0.releaseCount += 1 }
	}

	private func run(_ operation: Operation, at cloudPath: CloudPath, progress: Progress? = nil) async throws {
		let releaseCount = configure { state in
			state.running.append((operation, cloudPath))
			return state.releaseCount
		}
		defer {
			configure { state in
				state.running.remove(at: state.running.firstIndex { $0.operation == operation && $0.cloudPath == cloudPath }!)
			}
		}
		progress?.totalUnitCount = 100
		progress?.completedUnitCount = Int64(configure { $0.fraction } * 100)
		while configure({ $0.held.contains(operation) && $0.releaseCount == releaseCount }) {
			if configure({ $0.cancellation == .atOnce }) {
				try Task.checkCancellation()
			}
			// `Task.sleep` would return at once in a cancelled task.
			await withCheckedContinuation { continuation in
				DispatchQueue.global().asyncAfter(deadline: .now() + 0.002) { continuation.resume() }
			}
		}
		if configure({ $0.cancellation != .ignored }) {
			try Task.checkCancellation()
		}
	}

	@concurrent
	func fetchItemMetadata(at cloudPath: CloudPath) async throws -> CloudItemMetadata {
		try await run(.lookup, at: cloudPath)
		guard let file = configure({ $0.cloudFiles[cloudPath] }) else {
			throw CloudProviderError.itemNotFound
		}
		return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: file.lastModifiedDate, size: file.content.utf8.count)
	}

	@concurrent
	func fetchItemList(forFolderAt cloudPath: CloudPath, withPageToken pageToken: String?) async throws -> CloudItemList {
		return CloudItemList(items: [])
	}

	@concurrent
	func downloadFile(from cloudPath: CloudPath, to localURL: URL, progress: Progress?, onTaskCreation: (@concurrent @Sendable (URLSessionDownloadTask) async -> Void)?) async throws -> CloudItemMetadata {
		try await run(.download, at: cloudPath, progress: progress)
		guard let file = configure({ $0.cloudFiles[cloudPath] }) else {
			throw CloudProviderError.itemNotFound
		}
		try Data(file.content.utf8).write(to: localURL)
		return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: file.lastModifiedDate, size: file.content.utf8.count)
	}

	@concurrent
	func uploadFile(from localURL: URL, to cloudPath: CloudPath, mode: CloudUploadMode, progress: Progress?, onTaskCreation: (@concurrent @Sendable (URLSessionUploadTask) async -> Void)?) async throws -> CloudItemMetadata {
		try await run(.upload, at: cloudPath, progress: progress)
		if let error = configure({ $0.uploadError }) {
			configure { $0.refusedUploads.append(cloudPath) }
			throw error
		}
		let data = try Data(contentsOf: localURL)
		let content = String(bytes: data, encoding: .utf8) ?? ""
		let date = Date()
		configure { state in
			state.uploads.append((cloudPath, content))
			state.cloudFiles[cloudPath] = (content, date)
		}
		return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: date, size: data.count)
	}

	@concurrent
	func createFolder(at cloudPath: CloudPath) async throws {
		try await run(.createFolder, at: cloudPath)
	}

	@concurrent
	func deleteFile(at cloudPath: CloudPath) async throws {
		try await run(.delete, at: cloudPath)
		if let error = configure({ $0.deletionError }) {
			throw error
		}
	}

	@concurrent
	func deleteFolder(at cloudPath: CloudPath) async throws {
		try await deleteFile(at: cloudPath)
	}

	@concurrent
	func moveFile(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {
		try await run(.move, at: sourceCloudPath)
	}

	@concurrent
	func moveFolder(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {}
}
