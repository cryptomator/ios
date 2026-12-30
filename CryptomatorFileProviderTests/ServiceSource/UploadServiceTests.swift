//
//  UploadServiceTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import FileProvider
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

/// The calls by which the app finishes uploads, against a real database.
@MainActor
class UploadServiceTests: UploadTimeKeeperTestCase {
	private var adapterProvidingMock: FileProviderAdapterProvidingMock!

	private func makeService(for vault: TestVault, isUnlocked: Bool = true) -> UploadRetryingServiceSource {
		adapterProvidingMock = FileProviderAdapterProvidingMock()
		adapterProvidingMock.performWhileUnlockedDomainIdentifierReturnValue = isUnlocked
		adapterProvidingMock.cachedAdapterForDomainIdentifierReturnValue = isUnlocked ? vault.adapter : nil
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = vault.adapter
		let domain = NSFileProviderDomain(identifier: vault.domainIdentifier, displayName: "Vault", pathRelativeToDocumentStorage: "")
		return UploadRetryingServiceSource(domain: domain, notificator: FileProviderNotificatorTypeMock(), dbPath: vault.folderURL.appendingPathComponent("db.sqlite"), delegate: vault.localURLProvider, adapterManager: adapterProvidingMock, taskRegistrator: SessionTaskRegistratorMock(), uploadTimeKeeper: timeKeeper, providerIdentifier: "Test")
	}

	private func getSummary(from service: UploadRetryingServiceSource) async throws -> UploadSummary {
		let data = await withCheckedContinuation { continuation in
			service.getUploadSummary { continuation.resume(returning: $0) }
		}
		return try JSONDecoder().decode(UploadSummary.self, from: XCTUnwrap(data))
	}

	func testSummaryCountsEachStateAndNeverUnlocks() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.fraction = 0.25 }
		try save(makeFile("Running", in: vault), in: vault)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		for (name, error) in [("OutOfTime", UploadPauseError.outOfTime as Error?), ("NeedsOpenApp", UploadPauseError.needsOpenApp), ("LostConnection", NSFileProviderError(.serverUnreachable)), ("Abandoned", nil), ("Failed", NSFileProviderError(.insufficientQuota))] {
			try seedRecord(of: makeFile(name, in: vault), error: error, in: vault)
		}
		for isUnlocked in [true, false] {
			let summary = try await getSummary(from: makeService(for: vault, isUnlocked: isUnlocked))
			XCTAssertEqual(UploadSummary(isUnlocked: isUnlocked, scheduledCount: 1, scheduledProgress: 0.25, pausedCount: 2, lostConnectionCount: 1, abandonedCount: 1), summary)
			XCTAssertFalse(adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorCalled)
		}
	}

	func testSummaryLeavesOutHiddenItems() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.held = [.delete] }
		let file = try makeFile("File", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		try seedRecord(of: file, error: UploadPauseError.outOfTime, in: vault)
		vault.adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: file.id)) { _ in }
		await waitUntil("the deletion runs") { vault.provider.runningCount(.delete) == 1 }

		let summary = try await getSummary(from: makeService(for: vault))

		XCTAssertEqual(UploadSummary(isUnlocked: true), summary)
	}

	func testRunningPackageFilesAreNotAbandoned() async throws {
		let vault = try makeVault(maxParallelUploads: 1)
		let packageURL = vault.folderURL.appendingPathComponent("Source.rtfd", isDirectory: true)
		try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
		for name in ["One", "Two"] {
			try Data(name.utf8).write(to: packageURL.appendingPathComponent(name))
		}
		vault.adapter.importDocument(at: packageURL, toParentItemIdentifier: .rootContainer) { _, _ in }
		try await waitUntil("both files are registered") { try vault.uploadTaskManager.getActiveUploadTaskRecords().count == 2 && vault.provider.runningCount(.upload) == 1 }

		let summary = try await getSummary(from: makeService(for: vault))

		XCTAssertEqual(2, summary.scheduledCount)
		XCTAssertEqual(0, summary.abandonedCount)
	}

	func testContinuingCountsAsAUseOnlyIfTheVaultIsLocked() async throws {
		for isUnlocked in [true, false] {
			let vault = try makeVault("\(isUnlocked)")
			vault.provider.configure { $0.held = [] }
			let file = try makeFile("File", in: vault)
			try seedRecord(of: file, error: UploadPauseError.needsOpenApp, in: vault)
			let service = makeService(for: vault, isUnlocked: isUnlocked)

			service.continueUploads(withOptions: UploadContinuationOptions.needsOpenApp.rawValue) { XCTAssertNil($0) }
			await awaitWorkflows(of: vault)

			try assertUploaded(file, in: vault)
			XCTAssertEqual(!isUnlocked, adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorCalled, "A use restarts the unlock duration")
		}
	}

	func testLockedVaultRefusesToContinue() throws {
		let service = try makeService(for: makeVault(), isUnlocked: false)
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorThrowableError = UnlockMonitorError.defaultLock
		var refusal: Error?
		service.continueUploads(withOptions: UploadContinuationOptions.outOfTime.rawValue) { refusal = $0 }
		XCTAssertNotNil(refusal)
	}

	// MARK: - Unsent Files

	private func countUnsentFiles(in vault: TestVault) -> Int? {
		var count: NSNumber?
		makeService(for: vault, isUnlocked: false).countUnsentFiles { count = $0 }
		return count?.intValue
	}

	func testEachUnsentFileCountsOnce() throws {
		let vault = try makeVault()
		let baseDate = Date(timeIntervalSince1970: 100)
		_ = try makeFile("Uploaded", in: vault, baseDate: baseDate)
		XCTAssertEqual(0, countUnsentFiles(in: vault))

		// Has a record and an edit that was saved after it.
		let failed = try makeFile("Failed", in: vault, baseDate: baseDate)
		try seedRecord(of: failed, error: NSFileProviderError(.insufficientQuota), in: vault)
		try Data("Later edit".utf8).write(to: failed.url)
		XCTAssertEqual(1, countUnsentFiles(in: vault))

		// Saved while the vault was locked.
		let edited = try makeFile("Edited", in: vault, baseDate: baseDate)
		try Data("Edit".utf8).write(to: edited.url)
		XCTAssertEqual(2, countUnsentFiles(in: vault))

		// An interrupted import, whose folder is no file.
		_ = try makeFile("Interrupted", in: vault)
		try vault.itemMetadataManager.cacheMetadata(ItemMetadata(name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: true))
		XCTAssertEqual(3, countUnsentFiles(in: vault))
	}

	/// Nothing uploads such an edit on its own, and the removal deletes it.
	func testEditWithADateInTheFutureCounts() throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		// Entries of earlier versions have no identifier.
		try vault.database.write { try $0.execute(sql: "UPDATE cachedFiles SET generationIdentifier = NULL, localLastModifiedDate = ?", arguments: [Date()]) }
		try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 200)], ofItemAtPath: file.url.path)
		XCTAssertEqual([], try vault.uploadTaskManager.getIDsOfUnsentFiles())

		try Data("Edit".utf8).write(to: file.url)
		try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 3600)], ofItemAtPath: file.url.path)
		XCTAssertEqual([file.id], try vault.uploadTaskManager.getIDsOfUnsentFiles())
	}

	/// Such a file moves from one of the three sources of the number to another.
	func testFileThatIsRegisteredDuringTheCountCounts() throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault)
		let itemMetadataManager = RegisteringItemMetadataManager()
		itemMetadataManager.getPlaceholders = {
			try self.seedRecord(of: file, error: nil, in: vault)
			return try vault.itemMetadataManager.getUnfinishedPlaceholdersWithoutUploadTask()
		}
		XCTAssertEqual([file.id], try UploadTaskDBManager(database: vault.database, itemMetadataManager: itemMetadataManager).getIDsOfUnsentFiles())
	}

	func testEvictedFileThatWasSavedWhileLockedCounts() throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		let cachedFileManager = CachedFileDBManager(database: vault.database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "Test"), storageFolder: StorageFolder(url: vault.folderURL))
		try cachedFileManager.evictCachedFile(for: NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: file.id))
		XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
		try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
		try Data("Edit".utf8).write(to: file.url)
		XCTAssertEqual(1, countUnsentFiles(in: vault))
	}

	/// Only the folder shows that the item can have an edit.
	func testUnreadableFolderOfAnEvictedFileMakesTheNumberUnknown() throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		let cachedFileManager = CachedFileDBManager(database: vault.database, fileManagerHelper: CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "Test"), storageFolder: StorageFolder(url: vault.folderURL))
		try cachedFileManager.evictCachedFile(for: NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: file.id))
		let folderURL = file.url.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
		try Data("Edit".utf8).write(to: file.url)
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folderURL.path)
		defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folderURL.path) }
		XCTAssertNil(countUnsentFiles(in: vault))
	}

	func testUnreadableFileMakesTheNumberUnknown() throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 200), .posixPermissions: 0], ofItemAtPath: file.url.path)
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.url.deletingLastPathComponent().path)
		defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.url.deletingLastPathComponent().path) }
		XCTAssertNil(countUnsentFiles(in: vault))
	}
}

private class RegisteringItemMetadataManager: CloudTaskExecutorTestCase.MetadataManagerMock, @unchecked Sendable {
	var getPlaceholders: () throws -> [ItemMetadata] = { [] }

	override func getUnfinishedPlaceholdersWithoutUploadTask() throws -> [ItemMetadata] {
		return try getPlaceholders()
	}
}
