//
//  FileProviderAdapterTestCase.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 04.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import Foundation
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderAdapterTestCase: CloudTaskExecutorTestCase {
	let fileCoordinatorPurposeIdentifier = "FileProviderAdapterTestCase"
	var adapter: FileProviderAdapter!
	var localURLProviderMock: LocalURLProviderMock!
	var fullVersionCheckerMock: FullVersionCheckerMock!
	var fileProviderItemUpdateDelegateMock: FileProviderItemUpdateDelegateMock!
	var taskRegistratorMock: SessionTaskRegistratorMock!

	override func setUp() async throws {
		try await super.setUp()
		localURLProviderMock = LocalURLProviderMock()
		localURLProviderMock.domainIdentifier = .test
		fileProviderItemUpdateDelegateMock = FileProviderItemUpdateDelegateMock()
		fullVersionCheckerMock = FullVersionCheckerMock()
		fullVersionCheckerMock.isFullVersion = true
		taskRegistratorMock = SessionTaskRegistratorMock()
		adapter = withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			FileProviderAdapter(domainIdentifier: .test,
			                    uploadTaskManager: uploadTaskManagerMock,
			                    cachedFileManager: cachedFileManagerMock,
			                    itemMetadataManager: metadataManagerMock,
			                    reparentTaskManager: reparentTaskManagerMock,
			                    deletionTaskManager: deletionTaskManagerMock,
			                    itemEnumerationTaskManager: itemEnumerationTaskManagerMock,
			                    downloadTaskManager: downloadTaskManagerMock,
			                    scheduler: WorkflowScheduler(),
			                    maxParallelUploads: 1,
			                    maxParallelDownloads: 1,
			                    provider: cloudProviderMock,
			                    fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier,
			                    notificator: fileProviderItemUpdateDelegateMock,
			                    localURLProvider: localURLProviderMock,
			                    taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil)
		}
		let metadataManagerMock = metadataManagerMock!
		uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationClosure = { taskRecord, onURLSessionTaskCreation in
			let id = taskRecord.correspondingItem
			let metadata = try XCTUnwrap(metadataManagerMock.cachedMetadata[id])
			let cloudPath = try metadataManagerMock.getCloudPath(for: id)
			return UploadTask(taskRecord: taskRecord, itemMetadata: metadata, cloudPath: cloudPath, onURLSessionTaskCreation: onURLSessionTaskCreation)
		}
	}

	/// Lets the submissions already on the main queue run, without waiting for the tasks they start.
	func drainMainQueue() async {
		await withCheckedContinuation { continuation in
			DispatchQueue.main.async {
				continuation.resume()
			}
		}
	}

	/// Collects what Files gets to know about its moves and deletions, in the order of the answers.
	final class MoveResults: Sendable {
		private let results = OSAllocatedUnfairLock(initialState: [String]())

		var all: [String] {
			return results.withLock { $0 }
		}

		var handler: @Sendable (NSFileProviderItem?, Error?) -> Void {
			return { item, error in
				let result = item?.filename ?? error.map(Self.describe) ?? "nothing"
				self.results.withLock { $0.append(result) }
			}
		}

		static func describe(_ error: Error) -> String {
			return "\((error as NSError).domain) \((error as NSError).code)"
		}
	}

	class WorkflowSchedulerMock: WorkflowScheduler {
		override func schedule<T>(_: Workflow<T>) async throws -> T {
			throw CloudTaskTestError.correctPassthrough
		}
	}

	/// Keeps every workflow pending, like a deletion whose cloud call hasn't returned. `WorkflowSchedulerMock` fails it instead, and a failed deletion restores its item.
	class PendingWorkflowSchedulerMock: WorkflowScheduler {
		override func schedule<T>(_: Workflow<T>) async throws -> T {
			try await Task.sleep(for: .seconds(3600))
			throw CloudTaskTestError.correctPassthrough
		}
	}

	/// @unchecked Sendable: provider calls touch the graph under `lock`; tests touch it only while no workflow runs
	final class CloudProviderGraphMock: CloudProvider, @unchecked Sendable {
		let virtualCloudFileSystem = CloudFileGraphHandler()
		/// Fails a single node without failing its siblings.
		var failureByCloudPath: [CloudPath: Error] {
			get { lock.withLock { failures } }
			set { lock.withLock { failures = newValue } }
		}

		private var failures = [CloudPath: Error]()
		private let lock = NSLock()
		/// Holds every folder creation until it is fulfilled.
		private let folderCreationRelease: OneShotSignal<Void>?

		init(folderCreationRelease: OneShotSignal<Void>? = nil) {
			self.folderCreationRelease = folderCreationRelease
		}

		private func getItem(at cloudPath: CloudPath) -> CloudFileGraphNode? {
			return lock.withLock { virtualCloudFileSystem.getItem(at: cloudPath) }
		}

		private func createItem(at cloudPath: CloudPath, metadata: CloudItemMetadata) throws {
			try lock.withLock { try virtualCloudFileSystem.createItem(at: cloudPath, metadata: metadata) }
		}

		@concurrent
		func fetchItemMetadata(at cloudPath: CloudPath) async throws -> CloudItemMetadata {
			guard let metadata = getItem(at: cloudPath)?.metadata else {
				throw CloudProviderError.itemNotFound
			}
			return metadata
		}

		@concurrent
		func fetchItemList(forFolderAt _: CloudPath, withPageToken _: String?) async throws -> CloudItemList {
			throw MockError.notMocked
		}

		@concurrent
		func downloadFile(from _: CloudPath, to _: URL, progress _: Progress?, onTaskCreation _: URLSessionDownloadTaskCreationHook?) async throws -> CloudItemMetadata {
			throw MockError.notMocked
		}

		@concurrent
		func uploadFile(from localURL: URL, to cloudPath: CloudPath, mode _: CloudUploadMode, progress _: Progress?, onTaskCreation _: URLSessionUploadTaskCreationHook?) async throws -> CloudItemMetadata {
			if let error = failureByCloudPath[cloudPath] {
				throw error
			}
			let data = try Data(contentsOf: localURL)
			let metadata = CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: data.count)
			try createItem(at: cloudPath, metadata: metadata)
			return metadata
		}

		@concurrent
		func createFolder(at cloudPath: CloudPath) async throws {
			if let error = failureByCloudPath[cloudPath] {
				throw error
			}
			guard getItem(at: cloudPath.deletingLastPathComponent()) != nil else {
				throw CloudProviderError.parentFolderDoesNotExist
			}
			let metadata = CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
			if let folderCreationRelease {
				try await folderCreationRelease.value
			} else {
				// Long enough that a request which didn't wait for this folder still finds it missing.
				try await Task.sleep(for: .milliseconds(50))
			}
			try createItem(at: cloudPath, metadata: metadata)
		}

		@concurrent
		func deleteFile(at _: CloudPath) async throws {
			throw MockError.notMocked
		}

		@concurrent
		func deleteFolder(at _: CloudPath) async throws {
			throw MockError.notMocked
		}

		@concurrent
		func moveFile(from _: CloudPath, to _: CloudPath) async throws {
			throw MockError.notMocked
		}

		@concurrent
		func moveFolder(from _: CloudPath, to _: CloudPath) async throws {
			throw MockError.notMocked
		}
	}

	class GraphWorkflowSchedulerMock: WorkflowScheduler {
		/// Off for tests whose injected failure makes a scheduled workflow throw.
		var failsTestOnError = true

		override func schedule<T>(_ workflow: Workflow<T>) async throws -> T {
			do {
				return try await super.schedule(workflow)
			} catch {
				if failsTestOnError {
					XCTFail("failed with error: \(error)")
				}
				throw error
			}
		}
	}

	class CloudFileGraphNode {
		var children = [CloudFileGraphNode]()
		let metadata: CloudItemMetadata

		init(metadata: CloudItemMetadata) {
			self.metadata = metadata
		}
	}

	struct CloudFileGraphHandler {
		let root = CloudFileGraphNode(metadata: .init(name: "/", cloudPath: CloudPath("/"), itemType: .folder, lastModifiedDate: nil, size: nil))

		func createItem(at path: CloudPath, metadata: CloudItemMetadata) throws {
			let partialPaths = path.getPartialCloudPaths().dropFirst().dropLast()
			var currentParentNode = root

			for partialPath in partialPaths {
				guard let currentNode = currentParentNode.children.first(where: { $0.metadata.cloudPath == partialPath }) else {
					throw CloudProviderError.parentFolderDoesNotExist
				}
				currentParentNode = currentNode
			}
			if currentParentNode.children.contains(where: { $0.metadata.cloudPath == path }) {
				throw CloudProviderError.itemAlreadyExists
			}
			currentParentNode.children.append(.init(metadata: metadata))
		}

		func getItem(at path: CloudPath) -> CloudFileGraphNode? {
			let partialPaths = path.getPartialCloudPaths().dropFirst()
			var currentParentNode = root

			for partialPath in partialPaths {
				guard let currentNode = currentParentNode.children.first(where: { $0.metadata.cloudPath == partialPath }) else {
					return nil
				}
				currentParentNode = currentNode
			}
			return currentParentNode
		}
	}

	/// Unlike `createFullyMockedAdapter`, its workflows really run against the virtual cloud.
	func createPackageAdapter(provider: CloudProviderGraphMock, scheduler: GraphWorkflowSchedulerMock) -> FileProviderAdapter {
		return withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, downloadTaskManager: downloadTaskManagerMock, scheduler: scheduler, maxParallelUploads: 2, maxParallelDownloads: 2, provider: provider, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, notificator: fileProviderItemUpdateDelegateMock, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil)
		}
	}

	func createFullyMockedAdapter(scheduler: WorkflowScheduler = WorkflowSchedulerMock(), fileCoordinatorFactory: @escaping @Sendable () -> NSFileCoordinator = { NSFileCoordinator() }) -> FileProviderAdapter {
		return withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, downloadTaskManager: downloadTaskManagerMock, scheduler: scheduler, maxParallelUploads: 1, maxParallelDownloads: 1, provider: cloudProviderMock, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, fileCoordinatorFactory: fileCoordinatorFactory, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil)
		}
	}

	/// Unlike `createFullyMockedAdapter`, its workflows really run against the passed provider and it signals updates.
	func createAdapter(provider: CloudProvider, dependencyFactory: WorkflowDependencyFactory = WorkflowDependencyFactory(), moveLeftoverLock: MoveLeftoverLockGeneration? = nil, notificator: FileProviderItemUpdateDelegate? = nil) -> FileProviderAdapter {
		return withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, downloadTaskManager: downloadTaskManagerMock, scheduler: WorkflowScheduler(), dependencyFactory: dependencyFactory, maxParallelUploads: 1, maxParallelDownloads: 1, provider: provider, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, notificator: notificator ?? fileProviderItemUpdateDelegateMock, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: moveLeftoverLock)
		}
	}
}

extension FileProviderAdapterType {
	func createDirectory(withName name: String, inParentItemIdentifier parentIdentifier: NSFileProviderItemIdentifier) async throws -> FileProviderItem? {
		return try await withCheckedThrowingContinuation { continuation in
			createDirectory(withName: name, inParentItemIdentifier: parentIdentifier) { item, error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume(returning: item as? FileProviderItem)
				}
			}
		}
	}

	func renameItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toName itemName: String) async throws -> FileProviderItem? {
		return try await withCheckedThrowingContinuation { continuation in
			renameItem(withIdentifier: itemIdentifier, toName: itemName) { item, error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume(returning: item as? FileProviderItem)
				}
			}
		}
	}

	func reparentItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier) async throws -> FileProviderItem? {
		return try await withCheckedThrowingContinuation { continuation in
			reparentItem(withIdentifier: itemIdentifier, toParentItemWithIdentifier: parentItemIdentifier, newName: nil) { item, error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume(returning: item as? FileProviderItem)
				}
			}
		}
	}

	func deleteItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			deleteItem(withIdentifier: itemIdentifier) { error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			}
		}
	}

	func startProvidingItem(at url: URL, kind: FileAccessKind = .byIdentifier) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			startProvidingItem(at: url, kind: kind) { error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			}
		}
	}
}

extension UploadTaskRecord: Equatable {
	public static func == (lhs: UploadTaskRecord, rhs: UploadTaskRecord) -> Bool {
		lhs.correspondingItem == rhs.correspondingItem && lhs.lastFailedUploadDate == rhs.lastFailedUploadDate && lhs.uploadErrorCode == rhs.uploadErrorCode && lhs.uploadErrorDomain == rhs.uploadErrorDomain && lhs.uploadStartedAt == rhs.uploadStartedAt && lhs.attemptID == rhs.attemptID && lhs.baseCloudDate == rhs.baseCloudDate && lhs.baseContentHash == rhs.baseContentHash
	}
}

private extension CloudPath {
	/// `/AAA/BBB/example.txt` yields `["/", "/AAA/", "/AAA/BBB/", "/AAA/BBB/example.txt"]`.
	func getPartialCloudPaths() -> [CloudPath] {
		var partialCloudPaths = [self]
		var cloudPath = self
		while cloudPath.pathComponents.count > 1 {
			cloudPath = cloudPath.deletingLastPathComponent()
			partialCloudPaths.append(cloudPath)
		}
		return partialCloudPaths.reversed()
	}
}

extension NSFileProviderDomainIdentifier {
	static let test = NSFileProviderDomainIdentifier("Test")
}

extension FileProviderAdapter.ImportedPackageNode {
	var itemMetadata: ItemMetadata {
		switch self {
		case let .file(itemMetadata, _):
			return itemMetadata
		case let .folder(folder):
			return folder.itemMetadata
		}
	}

	var localURL: URL? {
		guard case let .file(_, localURL) = self else {
			return nil
		}
		return localURL
	}

	var children: [FileProviderAdapter.ImportedPackageNode] {
		guard case let .folder(folder) = self else {
			return []
		}
		return folder.children
	}
}
