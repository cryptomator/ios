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
 Refuses every request of one task once its item is lost, see `ItemMetadata.isGoneFromTheCloud`, and otherwise passes it on unchanged.

 A deleted folder can still accept files under its old directory, e.g., in a cloud's trash, where an edit would count as uploaded although nobody sees it.

 Asked before every request, because a listing can find the folder lost while the work waits for a permit or for another task, and one task can send several requests.

 A rename or a move changes the rows at once, while waiting work keeps the path it was created with. The guard therefore asks about the folders that the item was in when the guard was created. It also asks about those that the item is in now, because a refused move can put the item back into a lost folder.

 A move asks only about the folders from the guard's creation, which are those of its target, because a later move can already have taken the item to another folder.
 */
struct LostFolderGuard: CloudProvider {
	private let provider: CloudProvider
	private let itemMetadataManager: ItemMetadataManager
	private let itemID: Int64
	/// A failed lookup fails the requests, because without the ids nothing tells whether they are safe.
	private let pathIDs: Result<[Int64], Error>

	/// Must be created together with the task, so that the ids match the task's path.
	init(provider: CloudProvider, itemMetadataManager: ItemMetadataManager, itemID: Int64) {
		self.provider = provider
		self.itemMetadataManager = itemMetadataManager
		self.itemID = itemID
		self.pathIDs = Result { try itemMetadataManager.getIDsOfItemAndAncestors(ofItemWithID: itemID) }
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
		DDLogInfo("Refused a request for item \(itemID), because its folder is gone from the cloud")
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
		return try itemMetadataManager.isAnyGoneFromTheCloud(itemIDs: pathIDs.get())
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
	func uploadFile(from localURL: URL, to cloudPath: CloudPath, replaceExisting: Bool, progress: Progress?, onTaskCreation: URLSessionUploadTaskCreationHook?) async throws -> CloudItemMetadata {
		try refuseLostItem()
		return try await provider.uploadFile(from: localURL, to: cloudPath, replaceExisting: replaceExisting, progress: progress, onTaskCreation: onTaskCreation)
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
