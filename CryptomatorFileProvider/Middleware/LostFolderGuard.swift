//
//  LostFolderGuard.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import FileProvider
import Foundation

/**
 Refuses every request of one task once its item is lost, see `ItemMetadata.isGoneFromTheCloud`, or if a folder above it was never created in the cloud, and otherwise passes it on unchanged.

 A deleted folder can still accept files under its old directory, e.g., in a cloud's trash, where an edit would count as uploaded although nobody sees it. The path of a folder that was never created can belong to another folder.

 Asked before every request, because a listing can find the folder lost while the work waits for a permit or for another task, and one task can send several requests.

 A rename or a move changes the rows at once, while the cloud follows later. The guard therefore asks about the folders that hold the item in the cloud, which are those of the task's path. It also asks about those that the item's row is in, because the item goes there next.

 A move asks only about its target folder and those above it, because an item may leave a lost folder.
 */
struct LostFolderGuard: CloudProvider {
	private let provider: CloudProvider
	private let itemMetadataManager: ItemMetadataManager
	private let itemID: Int64
	private let pathIDs: [Int64]
	private let isPathBelowPlaceholder: Bool

	/// - Parameter position: The one that the task's path comes from.
	init(provider: CloudProvider, itemMetadataManager: ItemMetadataManager, itemID: Int64, position: CloudPosition) {
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.itemID = itemID
		self.pathIDs = position.itemIDs
		self.isPathBelowPlaceholder = position.isBelowPlaceholder
	}

	/// For a move, whose target folder has to be in the cloud as well.
	init(provider: CloudProvider, itemMetadataManager: ItemMetadataManager, itemID: Int64, targetFolderPosition: CloudPosition) {
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.itemID = itemID
		self.pathIDs = targetFolderPosition.itemIDs
		self.isPathBelowPlaceholder = targetFolderPosition.isBelowPlaceholder || targetFolderPosition.itemMetadata.wasNeverCreatedInTheCloud
	}

	private func refuseLostItem() throws {
		try refuseGonePath()
		guard try !itemMetadataManager.isLost(itemWithID: itemID) else {
			throw makeRefusal()
		}
	}

	func refuseGonePath() throws {
		guard try !isPathGone() else {
			throw makeRefusal()
		}
	}

	/// `invalidPath` means that no request was sent.
	private func makeRefusal() -> Error {
		DDLogInfo("Refused a request for item \(itemID), because its folder is not in the cloud")
		return CloudProviderError.invalidPath
	}

	/// For a transfer whose folder was found lost while it ran, because nothing tells whether anybody sees the file. Not `invalidPath`, because the file can have been sent.
	func refuseFinishedTransfer() throws {
		guard try !isPathGone() else {
			DDLogInfo("The folder of item \(itemID) was found gone from the cloud during a transfer")
			throw NSFileProviderError(.noSuchItem)
		}
	}

	private func isPathGone() throws -> Bool {
		return try isPathBelowPlaceholder || itemMetadataManager.isAnyGoneFromTheCloud(itemIDs: pathIDs)
	}

	@concurrent
	func fetchItemMetadata(at cloudPath: CloudPath) async throws -> CloudItemMetadata {
		try refuseLostItem()
		return try await provider.fetchItemMetadata(at: cloudPath)
	}

	@concurrent
	func fetchItemList(forFolderAt cloudPath: CloudPath, withPageToken pageToken: String?) async throws -> CloudItemList {
		try refuseLostItem()
		return try await provider.fetchItemList(forFolderAt: cloudPath, withPageToken: pageToken)
	}

	@concurrent
	func downloadFile(from cloudPath: CloudPath, to localURL: URL, progress: Progress?, onTaskCreation: URLSessionDownloadTaskCreationHook?) async throws -> CloudItemMetadata {
		try refuseLostItem()
		return try await provider.downloadFile(from: cloudPath, to: localURL, progress: progress, onTaskCreation: onTaskCreation)
	}

	@concurrent
	func uploadFile(from localURL: URL, to cloudPath: CloudPath, mode: CloudUploadMode, progress: Progress?, onTaskCreation: URLSessionUploadTaskCreationHook?) async throws -> CloudItemMetadata {
		try refuseLostItem()
		return try await provider.uploadFile(from: localURL, to: cloudPath, mode: mode, progress: progress, onTaskCreation: onTaskCreation)
	}

	@concurrent
	func createFolder(at cloudPath: CloudPath) async throws {
		try refuseLostItem()
		try await provider.createFolder(at: cloudPath)
	}

	@concurrent
	func deleteFile(at cloudPath: CloudPath) async throws {
		try refuseLostItem()
		try await provider.deleteFile(at: cloudPath)
	}

	@concurrent
	func deleteFolder(at cloudPath: CloudPath) async throws {
		try refuseLostItem()
		try await provider.deleteFolder(at: cloudPath)
	}

	@concurrent
	func moveFile(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {
		try refuseGonePath()
		try await provider.moveFile(from: sourceCloudPath, to: targetCloudPath)
	}

	@concurrent
	func moveFolder(from sourceCloudPath: CloudPath, to targetCloudPath: CloudPath) async throws {
		try refuseGonePath()
		try await provider.moveFolder(from: sourceCloudPath, to: targetCloudPath)
	}
}
