//
//  UploadTimeKeeperTestCase.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import GRDB
import os
import XCTest
@testable import CryptomatorFileProvider

/// Runs adapters with their real database, so that the tests see what a process that ends leaves behind.
@MainActor
class UploadTimeKeeperTestCase: XCTestCase {
	private(set) var activityProvider: ExpiringActivityProviderFake!
	private(set) var timeKeeper: UploadTimeKeeper!
	private var clock: OSAllocatedUnfairLock<ContinuousClock.Instant>!
	private var tmpURL: URL!
	private var providers = [StallingCloudProvider]()

	override func setUp() async throws {
		try await super.setUp()
		activityProvider = ExpiringActivityProviderFake()
		let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
		self.clock = clock
		timeKeeper = UploadTimeKeeper(activityProvider: activityProvider, now: { clock.withLock { $0 } })
		tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
	}

	override func tearDown() async throws {
		for provider in providers {
			provider.configure { $0.held = [] }
		}
		try? FileManager.default.removeItem(at: tmpURL)
		try await super.tearDown()
	}

	func advanceClock(by duration: Duration) {
		clock.withLock { $0 += duration }
	}

	struct TestVault {
		let domainIdentifier: NSFileProviderDomainIdentifier
		let folderURL: URL
		let provider: StallingCloudProvider
		let database: DatabaseWriter
		let uploadTaskManager: UploadTaskDBManager
		let itemMetadataManager: ItemMetadataDBManager
		let localURLProvider: LocalURLProviderMock
		let makeAdapter: () throws -> FileProviderAdapter
		let adapter: FileProviderAdapter
	}

	/// - Parameter wrapProvider: Puts a vault provider in front of the cloud.
	func makeVault(_ name: String = "Vault", maxParallelUploads: Int = 2, usesTimeKeeper: Bool = true, notificator: FileProviderItemUpdateDelegate? = nil, wrapProvider: (CloudProvider) throws -> CloudProvider = { $0 }) throws -> TestVault {
		let domainIdentifier = NSFileProviderDomainIdentifier(name)
		let folderURL = tmpURL.appendingPathComponent(name, isDirectory: true)
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
		let databaseURL = folderURL.appendingPathComponent("db.sqlite")
		let database = try DatabaseHelper.default.getMigratedDB(at: databaseURL, purposeIdentifier: name)
		let itemMetadataManager = ItemMetadataDBManager(database: database)
		let uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager)
		let storageFolder = StorageFolder(databaseURL: databaseURL)
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: name)
		let localURLProvider = LocalURLProviderMock()
		localURLProvider.domainIdentifier = domainIdentifier
		localURLProvider.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { identifier in
			identifier.databaseValue.map { folderURL.appendingPathComponent("\($0)", isDirectory: true) }
		}
		let provider = StallingCloudProvider()
		providers.append(provider)
		let adapterProvider = try wrapProvider(provider)
		let uploadTimeKeeper = usesTimeKeeper ? timeKeeper : nil
		let makeAdapter = {
			try FileProviderAdapter(domainIdentifier: domainIdentifier,
			                        uploadTaskManager: uploadTaskManager,
			                        cachedFileManager: CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: storageFolder),
			                        itemMetadataManager: itemMetadataManager,
			                        reparentTaskManager: ReparentTaskDBManager(database: database),
			                        deletionTaskManager: DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: storageFolder),
			                        itemEnumerationTaskManager: ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager),
			                        downloadTaskManager: DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager),
			                        scheduler: WorkflowScheduler(uploadTimeKeeper: uploadTimeKeeper),
			                        uploadTimeKeeper: uploadTimeKeeper,
			                        maxParallelUploads: maxParallelUploads,
			                        maxParallelDownloads: 2,
			                        provider: adapterProvider,
			                        fileCoordinatorPurposeIdentifier: name,
			                        notificator: notificator,
			                        localURLProvider: localURLProvider,
			                        taskRegistrator: SessionTaskRegistratorMock(),
			                        moveLeftoverLock: nil)
		}
		return try TestVault(domainIdentifier: domainIdentifier, folderURL: folderURL, provider: provider, database: database, uploadTaskManager: uploadTaskManager, itemMetadataManager: itemMetadataManager, localURLProvider: localURLProvider, makeAdapter: makeAdapter, adapter: makeAdapter())
	}

	struct File {
		let id: Int64
		let url: URL
		let name: String
	}

	/// - Parameter baseDate: The date of the cloud version that the file is based on. `nil` for a file that isn't in the cloud yet.
	func makeFile(_ name: String, in vault: TestVault, baseDate: Date? = nil) throws -> File {
		let itemMetadata = ItemMetadata(name: name, type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: baseDate, statusCode: baseDate == nil ? .isUploading : .isUploaded, isPlaceholderItem: baseDate == nil)
		try vault.itemMetadataManager.cacheMetadata(itemMetadata)
		let id = try XCTUnwrap(itemMetadata.id)
		let folderURL = vault.folderURL.appendingPathComponent("\(id)", isDirectory: true)
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
		let file = File(id: id, url: folderURL.appendingPathComponent(name), name: name)
		try Data(name.utf8).write(to: file.url)
		if let baseDate {
			try vault.database.write { db in
				try LocalCachedFileInfo(lastModifiedDate: baseDate, correspondingItem: id, localLastModifiedDate: Date(), localURL: file.url, generationIdentifier: file.url.generationIdentifier()).insert(db)
			}
		}
		return file
	}

	func save(_ file: File, as content: String? = nil, in vault: TestVault) throws {
		try Data((content ?? "Edit of \(file.name)").utf8).write(to: file.url)
		vault.adapter.itemChanged(at: file.url)
	}

	/// Leaves the record of an upload that isn't scheduled.
	func seedRecord(of file: File, error: Error?, in vault: TestVault) throws {
		let upload = try XCTUnwrap(vault.uploadTaskManager.registerUpload(forItemWithID: file.id, localURL: file.url, lastModifiedDate: nil))
		if let error {
			_ = try vault.uploadTaskManager.recordFailure(of: upload.taskRecord, error: error as NSError, finishedTransfer: nil)
		}
	}

	func waitUntil(_ description: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () throws -> Bool) async rethrows {
		let deadline = ContinuousClock.now + .seconds(120)
		while try !condition() {
			guard ContinuousClock.now < deadline else {
				XCTFail("Still waiting: \(description)", file: file, line: line)
				return
			}
			try? await Task.sleep(for: .milliseconds(2))
		}
	}

	func awaitSubmissions() async {
		await withCheckedContinuation { continuation in
			DispatchQueue.main.async { continuation.resume() }
		}
	}

	func awaitWorkflows(of vault: TestVault) async {
		// An upload that ended can start another one.
		for _ in 0 ..< 3 {
			await vault.adapter.awaitWorkflows()
		}
	}

	func getRecord(of file: File, in vault: TestVault) throws -> UploadTaskRecord? {
		return try vault.uploadTaskManager.getTaskRecord(for: file.id)
	}

	func getError(of file: File, in vault: TestVault) throws -> NSError? {
		return try getRecord(of: file, in: vault)?.failedWithError as NSError?
	}

	func assertPaused(_ file: File, with error: UploadPauseError, in vault: TestVault, _ message: String = "", line: UInt = #line) throws {
		XCTAssertEqual(error as NSError, try getError(of: file, in: vault), message, line: line)
	}

	func assertUploaded(_ file: File, in vault: TestVault, line: UInt = #line) throws {
		XCTAssertNil(try getRecord(of: file, in: vault), line: line)
		XCTAssertEqual(.isUploaded, try vault.itemMetadataManager.getCachedMetadata(for: file.id)?.statusCode, line: line)
	}

	/// Every upload is scheduled, or its item shows that it isn't uploaded. No record may be abandoned while the process lives.
	func assertInvariant(in vaults: TestVault..., line: UInt = #line) throws {
		for vault in vaults {
			let records = try vault.database.read { try UploadTaskRecord.fetchAll($0) }
			for record in records {
				let statusCode = try vault.itemMetadataManager.getCachedMetadata(for: record.correspondingItem)?.statusCode
				if record.uploadErrorCode == nil {
					XCTAssert(timeKeeper.isScheduled(record, in: vault.domainIdentifier), "Nothing uploads item \(record.correspondingItem)", line: line)
					XCTAssertEqual(.isUploading, statusCode, line: line)
					XCTAssertEqual(1, activityProvider.runningCount, "iOS can suspend the running upload", line: line)
				} else {
					XCTAssertEqual(.uploadError, statusCode, line: line)
				}
			}
		}
	}
}
