//
//  FileProviderAdapterDatabaseTestCase.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 01.01.27.
//  Copyright © 2027 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import GRDB
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

/// Runs adapters on a real database, because the doubles don't keep what exists on this device alone.
class FileProviderAdapterDatabaseTestCase: FileProviderAdapterTestCase {
	let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
	private(set) var database: DatabaseQueue!
	private(set) var itemMetadataManager: ItemMetadataDBManager!
	private(set) var cachedFileManager: CachedFileDBManager!
	private(set) var uploadTaskManager: UploadTaskDBManager!
	private(set) var deletionTaskManager: DeletionTaskDBManager!
	private(set) var reparentTaskManager: ReparentTaskDBManager!

	override func setUp() async throws {
		try await super.setUp()
		try setUpDatabase()
	}

	/// Starts over with an empty database and an empty storage folder.
	func setUpDatabase() throws {
		let storageURL = tmpDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: storageURL, withIntermediateDirectories: false)
		let storageFolder = StorageFolder(url: storageURL)
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier)
		itemMetadataManager = ItemMetadataDBManager(database: database)
		cachedFileManager = CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: storageFolder)
		uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
		deletionTaskManager = DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: storageFolder)
		reparentTaskManager = ReparentTaskDBManager(database: database)
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { identifier in
			identifier.databaseValue.map { storageURL.appendingPathComponent(String($0), isDirectory: true) }
		}
	}

	func createDatabaseAdapter(provider: CloudProvider, moveLeftoverLock: MoveLeftoverLockGeneration? = nil) throws -> FileProviderAdapter {
		return try withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			try FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManager, cachedFileManager: cachedFileManager, itemMetadataManager: itemMetadataManager, reparentTaskManager: reparentTaskManager, deletionTaskManager: deletionTaskManager, itemEnumerationTaskManager: ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), downloadTaskManager: DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager), scheduler: WorkflowScheduler(), maxParallelUploads: 1, maxParallelDownloads: 1, provider: provider, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, notificator: fileProviderItemUpdateDelegateMock, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: moveLeftoverLock)
		}
	}

	func identifier(_ id: Int64) -> NSFileProviderItemIdentifier {
		return NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: id)
	}

	func cacheItem(named name: String, type: CloudItemType, parentID: Int64, lastModifiedDate: Date? = nil, isPlaceholderItem: Bool = false) throws -> Int64 {
		let itemMetadata = ItemMetadata(name: name, type: type, size: nil, parentID: parentID, lastModifiedDate: lastModifiedDate, statusCode: .isUploaded, isPlaceholderItem: isPlaceholderItem)
		try itemMetadataManager.cacheMetadata(itemMetadata)
		return try XCTUnwrap(itemMetadata.id)
	}

	func writeLocalFile(ofItemWithID id: Int64, named name: String, content: String) throws -> URL {
		let localURL = try XCTUnwrap(localURLProviderMock.urlForItem(withPersistentIdentifier: identifier(id), itemName: name))
		try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
		try Data(content.utf8).write(to: localURL)
		return localURL
	}

	func readLocalFile(ofItemWithID id: Int64) throws -> String {
		return try String(contentsOf: XCTUnwrap(cachedFileManager.getLocalCachedFileInfo(for: id)).localURL, encoding: .utf8)
	}
}
