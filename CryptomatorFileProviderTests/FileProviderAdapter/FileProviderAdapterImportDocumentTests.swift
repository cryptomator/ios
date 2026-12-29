//
//  FileProviderAdapterImportDocumentTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 05.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import Foundation
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderAdapterImportDocumentTests: FileProviderAdapterTestCase {
	let itemID: Int64 = 2
	/// Number of files in `createNestedPackage`.
	let packageFileCount = 5
	lazy var itemIdentifierDirectory = tmpDirectory.appendingPathComponent("\(itemID)", isDirectory: true)
	lazy var expectedFileURL = itemIdentifierDirectory.appendingPathComponent("ItemToBeImported.txt")

	override func setUp() async throws {
		try await super.setUp()
		// Per identifier, not one fixed directory for all: two same-named files in different interior folders of a package
		// would otherwise resolve to the same URL and collide with `fileWriteFileExists`.
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { [tmpDirectory] identifier in
			guard let itemID = identifier.databaseValue else {
				return nil
			}
			return tmpDirectory!.appendingPathComponent("\(itemID)", isDirectory: true)
		}
	}

	// MARK: LocalItemImport

	func testLocalItemImport() throws {
		let permissionProviderMock = PermissionProviderMock()
		try withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
			let fileURL = tmpDirectory.appendingPathComponent("ItemToBeImported.txt", isDirectory: false)
			let fileContent = "TestContent"
			try fileContent.write(to: fileURL, atomically: true, encoding: .utf8)
			try cacheRootItemMetadata()

			let result = try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer)

			XCTAssert(FileManager.default.fileExists(atPath: expectedFileURL.path))
			let contentOfCopiedFile = try String(data: Data(contentsOf: expectedFileURL), encoding: .utf8)
			XCTAssertEqual(fileContent, contentOfCopiedFile)
			XCTAssert(FileManager.default.contentsEqual(atPath: fileURL.path, andPath: expectedFileURL.path))
			XCTAssertEqual([itemID], uploadTaskManagerMock.registerUploadReceivedInvocations.map(\.id))
			XCTAssertEqual(1, cachedFileManagerMock.cachedLocalFileInfo.count)
			guard let localCachedFileInfo = cachedFileManagerMock.cachedLocalFileInfo[itemID] else {
				XCTFail("LocalCachedFileInfo is nil")
				return
			}
			XCTAssertEqual(itemID, localCachedFileInfo.correspondingItem)
			XCTAssertEqual(expectedFileURL, localCachedFileInfo.localURL)

			try assertAllExpectedPropertiesSet(for: result.item)
			assertLocalURLProviderCalledWithItemID()
		}
	}

	func testLocalItemImportFailsWhenNoLocalURLIsProvided() throws {
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = nil
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierReturnValue = nil

		let fileURL = tmpDirectory.appendingPathComponent("ItemToBeImported.txt", isDirectory: false)
		let fileContent = "TestContent"
		try fileContent.write(to: fileURL, atomically: true, encoding: .utf8)

		try cacheRootItemMetadata()

		XCTAssertThrowsError(try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer)) { error in
			guard NSFileProviderError(.noSuchItem) as NSError == error as NSError else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled)
		assertLocalURLProviderCalledWithItemID()
	}

	func testLocalItemImportFailsIfItemAlreadyExistsAtLocalURL() throws {
		let fileURL = tmpDirectory.appendingPathComponent("ItemToBeImported.txt", isDirectory: false)
		let fileContent = "TestContent"
		try fileContent.write(to: fileURL, atomically: true, encoding: .utf8)
		// Simulate an existing folder structure and file at the URL of the localURLProvider
		try FileManager.default.createDirectory(at: expectedFileURL.deletingLastPathComponent(), withIntermediateDirectories: false)
		let existingFileContent = "ExistingFileContent"
		try existingFileContent.write(to: expectedFileURL, atomically: true, encoding: .utf8)
		try cacheRootItemMetadata()

		XCTAssertThrowsError(try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer)) { error in
			guard case CocoaError.fileWriteFileExists = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}

		// Check that existing file at the url provided by the localURLProvider was not overwritten
		XCTAssert(FileManager.default.fileExists(atPath: expectedFileURL.path))
		let contentOfCopiedFile = try String(data: Data(contentsOf: expectedFileURL), encoding: .utf8)
		XCTAssertEqual(existingFileContent, contentOfCopiedFile)

		XCTAssertEqual(1, metadataManagerMock.removedMetadataID.count)
		XCTAssertEqual(itemID, metadataManagerMock.removedMetadataID[0])

		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled)
		assertLocalURLProviderCalledWithItemID()
	}

	func testLocalItemImportRollsBackWhenCachingTheCopyFails() throws {
		let fileURL = try createFileToImport()
		try cacheRootItemMetadata()
		cachedFileManagerMock.cacheLocalFileInfoThrowableError = MockError.notMocked

		XCTAssertThrowsError(try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer))

		assertLocalItemImportRolledBack()
	}

	func testLocalItemImportRollsBackWhenRegisteringTheUploadFails() throws {
		let fileURL = try createFileToImport()
		try cacheRootItemMetadata()
		uploadTaskManagerMock.registerUploadThrowableError = MockError.notMocked

		XCTAssertThrowsError(try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer))

		assertLocalItemImportRolledBack()
	}

	/// Nothing would ever remove the decrypted copy.
	func testImportAfterTheVaultWasRemovedFailsAndLeavesNoFile() throws {
		let vaultURL = tmpDirectory.appendingPathComponent("Vault", isDirectory: true)
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { identifier in
			identifier.databaseValue.map { vaultURL.appendingPathComponent("\($0)", isDirectory: true) }
		}
		try cacheRootItemMetadata()
		let imports = try [
			(createFileToImport(), { _ = try self.adapter.localItemImport(fileURL: $0, parentIdentifier: .rootContainer) }),
			(createPackage(), { _ = try self.adapter.localPackageImport(fileURL: $0, parentIdentifier: .rootContainer) })
		] as [(URL, (URL) throws -> Void)]
		for (url, importItem) in imports {
			XCTAssertThrowsError(try importItem(url), url.lastPathComponent) { error in
				XCTAssertEqual(.fileNoSuchFile, (error as? CocoaError)?.code, url.lastPathComponent)
			}

			XCTAssertFalse(FileManager.default.fileExists(atPath: vaultURL.path), url.lastPathComponent)
			assertPackageImportRolledBack()
		}
	}

	/// A copy that counts as edited can neither be rolled back nor evicted.
	func testImportedFileWithADateInTheFutureDoesNotCountAsEdited() throws {
		try cacheRootItemMetadata()
		let fileURL = try createFileToImport()
		let packageURL = try createPackage()
		let packageFileURL = packageURL.appendingPathComponent("TXT.rtf")
		for sourceURL in [fileURL, packageFileURL] {
			try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(3600)], ofItemAtPath: sourceURL.path)
		}

		_ = try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer)
		_ = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		let cachedFiles = cachedFileManagerMock.cachedLocalFileInfo.values
		XCTAssertEqual(["ItemToBeImported.txt", "TXT.rtf"], cachedFiles.map(\.localURL.lastPathComponent).sorted())
		for cachedFile in cachedFiles {
			let modificationDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: cachedFile.localURL.path)[.modificationDate] as? Date)
			XCTAssertLessThanOrEqual(modificationDate, cachedFile.localLastModifiedDate, cachedFile.localURL.lastPathComponent)
			let itemDate = try XCTUnwrap(metadataManagerMock.cachedMetadata[cachedFile.correspondingItem]?.lastModifiedDate)
			XCTAssertEqual(itemDate.timeIntervalSince1970, modificationDate.timeIntervalSince1970, accuracy: 0.001, "Files would take the copy for an outdated version")
		}
	}

	/// The single file is saved once more after the import read its date, the package isn't.
	func testImportKeepsThePastDateOfItsSource() throws {
		try cacheRootItemMetadata()
		let fileURL = try createFileToImport()
		let packageURL = try createPackage()
		let firstDate = Date(timeIntervalSince1970: 1_000_000_000)
		let secondDate = Date(timeIntervalSince1970: 1_100_000_000)
		for sourceURL in [fileURL, packageURL.appendingPathComponent("TXT.rtf")] {
			try FileManager.default.setAttributes([.modificationDate: firstDate], ofItemAtPath: sourceURL.path)
		}
		let adapter = createFullyMockedAdapter(fileCoordinatorFactory: {
			let fileCoordinator = FileCoordinatorSpy()
			fileCoordinator.willRead = { url in
				if url == fileURL {
					try? FileManager.default.setAttributes([.modificationDate: secondDate], ofItemAtPath: url.path)
				}
			}
			return fileCoordinator
		})

		_ = try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer)
		_ = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		let cachedFiles = Dictionary(uniqueKeysWithValues: cachedFileManagerMock.cachedLocalFileInfo.values.map { ($0.localURL.lastPathComponent, $0) })
		for (name, itemDate, copyDate) in [("ItemToBeImported.txt", firstDate, secondDate), ("TXT.rtf", firstDate, firstDate)] {
			let cachedFile = try XCTUnwrap(cachedFiles[name])
			XCTAssertEqual(itemDate, metadataManagerMock.cachedMetadata[cachedFile.correspondingItem]?.lastModifiedDate, name)
			XCTAssertEqual(copyDate, try FileManager.default.attributesOfItem(atPath: cachedFile.localURL.path)[.modificationDate] as? Date, name)
		}
	}

	// MARK: Import Document

	func testImportDocument() async throws {
		try cacheRootItemMetadata()

		let fileURL = tmpDirectory.appendingPathComponent("ItemToBeImported.txt", isDirectory: false)
		let fileContent = "TestContent"
		try fileContent.write(to: fileURL, atomically: true, encoding: .utf8)

		// Keeps the upload pending, because a failed one would record its failure on the metadata the mock shares with the returned item.
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())
		let importedItem = try await adapter.importDocument(at: fileURL, toParentItemIdentifier: .rootContainer)

		let item = try XCTUnwrap(importedItem, "Item is nil")
		XCTAssertEqual("ItemToBeImported.txt", item.filename)
		XCTAssertNil(item.uploadingError ?? nil)
		XCTAssert(item.isUploading)
		XCTAssert(item.newestVersionLocallyCached)
		XCTAssertEqual(expectedFileURL, item.localURL)

		// Check that file was copied to the url provided by the localURLProvider
		XCTAssert(FileManager.default.fileExists(atPath: expectedFileURL.path))
		let contentOfCopiedFile = try String(data: Data(contentsOf: expectedFileURL), encoding: .utf8)
		XCTAssertEqual(fileContent, contentOfCopiedFile)
		// Check that the original file was not altered
		XCTAssert(FileManager.default.contentsEqual(atPath: fileURL.path, andPath: expectedFileURL.path))

		// Check that the correct uploadTask was created
		XCTAssertEqual([itemID], uploadTaskManagerMock.registerUploadReceivedInvocations.map(\.id))
		assertLocalURLProviderCalledWithItemID()
	}

	/// Without an error code, the task record would count as a running upload.
	func testImportDocumentRecordsAFailedUpload() async throws {
		try cacheRootItemMetadata()
		let fileURL = try createFileToImport()
		let adapter = createFullyMockedAdapter()

		_ = try await adapter.importDocument(at: fileURL, toParentItemIdentifier: .rootContainer)
		await adapter.awaitWorkflows()

		assertUploadFailureRecorded(forItemWithID: itemID)
	}

	func testUploadFileRecordsAFailedUpload() async throws {
		try cacheRootItemMetadata()
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: itemID, name: "Edited.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false))
		let adapter = createFullyMockedAdapter()

		adapter.uploadFile(taskRecord: UploadTaskRecord(correspondingItem: itemID, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date()), itemIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		await adapter.awaitWorkflows()

		assertUploadFailureRecorded(forItemWithID: itemID)
	}

	private func assertUploadFailureRecorded(forItemWithID id: Int64, file: StaticString = #filePath, line: UInt = #line) {
		let recordedFailure = uploadTaskManagerMock.recordFailureReceivedInvocations.last
		XCTAssertEqual(id, recordedFailure?.id, "No error code was recorded on the task record", file: file, line: line)
		XCTAssertNotNil(recordedFailure?.taskRecord, "Recorded the failure on whatever attempt is current", file: file, line: line)
		XCTAssertEqual(NSFileProviderErrorDomain, recordedFailure?.error.domain, file: file, line: line)
	}

	/// The Files app is told the import failed, so an item left behind would upload what the user believes was never imported.
	func testImportDocumentRollsBackWhenTheUploadCannotBeCreated() async throws {
		try cacheRootItemMetadata()
		let fileURL = try createFileToImport()
		// Like the database, which refuses to remove a cached file while its upload task record exists.
		let cachedFileManagerMock = try XCTUnwrap(cachedFileManagerMock)
		uploadTaskManagerMock.removeTaskRecordForClosure = { _ in
			cachedFileManagerMock.removeCachedFileThrowableError = nil
		}
		cachedFileManagerMock.removeCachedFileThrowableError = CachedFileManagerError.fileHasUnsyncedEdits
		uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationClosure = { _, _ in
			throw MockError.notMocked
		}

		await XCTAssertThrowsAsyncError(try await adapter.importDocument(at: fileURL, toParentItemIdentifier: .rootContainer), "Reported a failed import as successful") { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, error as NSError)
		}

		assertLocalItemImportRolledBack()
	}

	// MARK: Packages

	func testLocalPackageImportCreatesRowsForEveryItem() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		XCTAssertEqual("Design Notes.rtfd", result.item.filename)
		XCTAssertEqual(.folder, result.rootFolder.itemMetadata.type)
		XCTAssertEqual(["TXT.rtf"], result.rootFolder.children.map { $0.itemMetadata.name })

		let child = try XCTUnwrap(result.rootFolder.children.first)
		XCTAssertEqual(.file, child.itemMetadata.type)
		let localURL = try XCTUnwrap(child.localURL)
		XCTAssert(FileManager.default.fileExists(atPath: localURL.path))
		XCTAssert(FileManager.default.contentsEqual(atPath: packageURL.appendingPathComponent("TXT.rtf").path, andPath: localURL.path))
		XCTAssertEqual(localURL, try cachedFileManagerMock.cachedLocalFileInfo[XCTUnwrap(child.itemMetadata.id)]?.localURL)
	}

	func testLocalPackageImportWalksNestedPackage() throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		// Dot-files are part of the package and must not be skipped.
		XCTAssertEqual([".metadata", "Attachments", "TXT.rtf"], result.rootFolder.children.map { $0.itemMetadata.name })
		let attachments = try XCTUnwrap(result.rootFolder.children.first { $0.itemMetadata.name == "Attachments" })
		XCTAssertEqual(.folder, attachments.itemMetadata.type)
		XCTAssertNil(attachments.localURL)
		XCTAssertEqual(["Deep", "logo.png", "note.txt"], attachments.children.map { $0.itemMetadata.name })

		let deep = try XCTUnwrap(attachments.children.first { $0.itemMetadata.name == "Deep" })
		XCTAssertEqual(["note.txt"], deep.children.map { $0.itemMetadata.name })

		let deepFileID = try XCTUnwrap(deep.children.first?.itemMetadata.id)
		let resolvedPath = try metadataManagerMock.getCloudPath(for: deepFileID)
		XCTAssertEqual("/Design Notes.rtfd/Attachments/Deep/note.txt", resolvedPath.path)

		// Same leaf name in two interior folders, so a name-keyed local URL would have collided.
		let attachedNote = try XCTUnwrap(attachments.children.first { $0.itemMetadata.name == "note.txt" })
		XCTAssertNotEqual(try XCTUnwrap(attachedNote.localURL), try XCTUnwrap(deep.children.first?.localURL))
	}

	/// A folder must never be handed to `registerFileInUploadQueue`, whose `precondition` would crash the extension.
	func testPackageSchedulingNeverRegistersFolderMetadataForUpload() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()
		let adapter = createPackageAdapter(provider: CloudProviderGraphMock(), scheduler: GraphWorkflowSchedulerMock())

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)

		let registeredTypes = uploadTaskManagerMock.registerUploadReceivedInvocations.compactMap { metadataManagerMock.cachedMetadata[$0.id]?.type }
		XCTAssertEqual(packageFileCount, registeredTypes.count, "Did not register every package file")
		XCTAssert(registeredTypes.allSatisfy { $0 == .file }, "Registered a non-file for upload: \(registeredTypes)")
	}

	/// For a move the Files app deletes the source as soon as the handler fires, so the local copies are all the user has left.
	func testImportPackageReportsRootUpFrontAndKeepsRowsWhenTheRootFails() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let provider = CloudProviderGraphMock()
		let scheduler = GraphWorkflowSchedulerMock()
		scheduler.failsTestOnError = false
		let adapter = createPackageAdapter(provider: provider, scheduler: scheduler)
		provider.failureByCloudPath[CloudPath("/Design Notes.rtfd")] = CloudProviderError.noInternetConnection

		let reported = OSAllocatedUnfairLock<(item: FileProviderItem?, error: Error?)>(initialState: (nil, nil))
		adapter.importPackage(at: packageURL, toParentItemIdentifier: .rootContainer) { item, error in
			let item = item as? FileProviderItem
			reported.withLock { $0 = (item, error) }
		}

		XCTAssertNil(reported.withLock { $0.error })
		XCTAssertEqual("Design Notes.rtfd", reported.withLock { $0.item?.filename })

		await adapter.awaitWorkflows()

		let remaining = metadataManagerMock.cachedMetadata.values.filter { $0.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue }
		XCTAssertEqual(2, remaining.count, "Rolled back a subtree after success was already reported")
		XCTAssertFalse(cachedFileManagerMock.cachedLocalFileInfo.isEmpty, "Deleted cached bytes after success was already reported")
		let root = try XCTUnwrap(remaining.first { $0.type == .folder })
		try assertPersisted(root, statusCode: .uploadError)
		let child = try XCTUnwrap(remaining.first { $0.type == .file })
		try assertPersisted(child, statusCode: .uploadError)
	}

	func testImportDocumentRoutesAPackageToThePackageImport() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let adapter = createPackageAdapter(provider: CloudProviderGraphMock(), scheduler: GraphWorkflowSchedulerMock())

		let item = try await adapter.importDocument(at: packageURL, toParentItemIdentifier: .rootContainer)

		let rootItem = try XCTUnwrap(item)
		XCTAssertEqual("Design Notes.rtfd", rootItem.filename)
		// A package must not be routed to `localItemImport`, which rejects a directory with `folderUploadNotSupported`.
		XCTAssertEqual(.folder, rootItem.metadata.type)
		let children = metadataManagerMock.cachedMetadata.values.filter { $0.parentID == rootItem.metadata.id }
		XCTAssertEqual(["TXT.rtf"], children.map { $0.name })

		// The completion handler fires before the subtree runs, so only the workflows settling marks the end of the import.
		await adapter.awaitWorkflows()
		let signalledNames = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map { $0.filename }
		XCTAssert(signalledNames.contains("TXT.rtf"), "Never signalled the package child: \(signalledNames)")
	}

	func testImportPackageReportsCollisionWithoutFlatteningIt() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let existingItemMetadata = ItemMetadata(name: "Design Notes.rtfd", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(existingItemMetadata)
		let adapter = createPackageAdapter(provider: CloudProviderGraphMock(), scheduler: GraphWorkflowSchedulerMock())

		let reportedError = OSAllocatedUnfairLock<Error?>(initialState: nil)
		adapter.importPackage(at: packageURL, toParentItemIdentifier: .rootContainer) { _, error in
			reportedError.withLock { $0 = error }
		}

		let error = reportedError.withLock { $0 } as NSError?
		XCTAssertEqual(NSFileProviderErrorDomain, error?.domain)
		XCTAssertEqual(NSFileProviderError.filenameCollision.rawValue, error?.code)
		await adapter.awaitWorkflows()
	}

	/// Nothing path-bearing may exist before the parent succeeded, because `recoverStuckUploads` picks up any record it finds.
	func testLocalPackageImportCreatesNoUploadTaskRecords() throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()

		_ = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled)
	}

	func testLocalPackageImportFailsForSymbolicLinkToFile() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		try FileManager.default.createSymbolicLink(atPath: packageURL.appendingPathComponent("link.rtf").path, withDestinationPath: "TXT.rtf")

		XCTAssertThrowsError(try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)) { error in
			guard case FileProviderAdapterError.symbolicLinkNotSupported = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		assertPackageImportRolledBack()
	}

	func testLocalPackageImportFailsForSymbolicLinkFormingDirectoryCycle() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		try FileManager.default.createSymbolicLink(at: packageURL.appendingPathComponent("cycle"), withDestinationURL: packageURL)

		XCTAssertThrowsError(try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)) { error in
			guard case FileProviderAdapterError.symbolicLinkNotSupported = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
		assertPackageImportRolledBack()
	}

	func testLocalPackageImportRollsBackWholeSubtreeOnFailure() throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()
		// Sorted order is `Attachments` then `TXT.rtf`, so `Deep/note.txt` and `logo.png` are already imported by now.
		try FileManager.default.createSymbolicLink(atPath: packageURL.appendingPathComponent("zz-link.rtf").path, withDestinationPath: "TXT.rtf")

		XCTAssertThrowsError(try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer))

		assertPackageImportRolledBack()
		XCTAssert(cachedFileManagerMock.cachedLocalFileInfo.isEmpty, "Left cached files behind: \(cachedFileManagerMock.cachedLocalFileInfo)")
		// Removing a cached file leaves its (now empty) item directory behind, exactly as deleting an item does.
		let itemDirectories = try FileManager.default.contentsOfDirectory(atPath: tmpDirectory.path).filter { Int64($0) != nil }
		for itemDirectory in itemDirectories {
			let contents = try FileManager.default.contentsOfDirectory(atPath: tmpDirectory.appendingPathComponent(itemDirectory).path)
			XCTAssert(contents.isEmpty, "Left copied bytes behind in \(itemDirectory): \(contents)")
		}
	}

	/// The metadata removal is still attempted after the cache removal failed.
	func testLocalPackageImportRemovesMetadataEvenWhenRemovingCachedFilesFails() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		// Sorted after `TXT.rtf`, so a copied file exists by the time the walk fails.
		try FileManager.default.createSymbolicLink(atPath: packageURL.appendingPathComponent("link.rtf").path, withDestinationPath: "TXT.rtf")
		cachedFileManagerMock.removeCachedFileThrowableError = MockError.notMocked

		XCTAssertThrowsError(try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer))

		// The package root is the first placeholder the import creates. Its descendants follow it through the database's
		// cascade, which the mock does not model.
		XCTAssertEqual([itemID], metadataManagerMock.removedMetadataID, "Skipped the metadata removal after the cache removal failed")
	}

	/// Coordinating each file separately would let a writer commit between two of them and tear the copy apart.
	func testLocalPackageImportWalksThePackageInsideExactlyOneCoordinatedRead() throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()
		let fileCoordinator = FileCoordinatorSpy()

		_ = try createFullyMockedAdapter(fileCoordinatorFactory: { fileCoordinator }).localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		XCTAssertEqual([packageURL], fileCoordinator.readingItemURLs)
	}

	func testLocalPackageImportRollsBackWhenTheCoordinatedReadFails() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let fileCoordinator = FileCoordinatorSpy()
		let coordinationError = CocoaError(.fileReadUnknown) as NSError
		fileCoordinator.readingError = coordinationError

		XCTAssertThrowsError(try createFullyMockedAdapter(fileCoordinatorFactory: { fileCoordinator }).localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)) { error in
			XCTAssertEqual(coordinationError, error as NSError)
		}
		assertPackageImportRolledBack()
	}

	/// A coordinator that neither runs the reader nor reports an error must not pass for an empty package.
	func testLocalPackageImportRollsBackWhenTheCoordinatorSkipsTheReader() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let fileCoordinator = FileCoordinatorSpy()
		fileCoordinator.skipsReader = true

		XCTAssertThrowsError(try createFullyMockedAdapter(fileCoordinatorFactory: { fileCoordinator }).localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)) { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, error as NSError)
		}
		assertPackageImportRolledBack()
	}

	/// The path lookup skips the pending row, so the package root gets a row of its own, which the deletion leaves alone when it finishes.
	func testLocalPackageImportWithPendingDeletionNameGetsOwnRoot() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let existingItemMetadata = ItemMetadata(name: "Design Notes.rtfd", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(existingItemMetadata)
		_ = try deletionTaskManagerMock.createTask(for: existingItemMetadata, cloudPath: CloudPath("/Design Notes.rtfd"))

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		XCTAssertNotEqual(existingItemMetadata.id, result.rootFolder.itemMetadata.id)
		XCTAssertEqual("Design Notes.rtfd", result.rootFolder.itemMetadata.name)
		XCTAssertEqual(existingItemMetadata, try metadataManagerMock.cachedMetadata[XCTUnwrap(existingItemMetadata.id)])
	}

	func testImportWithPendingDeletionNameSucceeds() async throws {
		try cacheRootItemMetadata()
		let existingItemMetadata = ItemMetadata(id: itemID, name: "ItemToBeImported.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(existingItemMetadata)
		let adapter = createFullyMockedAdapter(scheduler: PendingWorkflowSchedulerMock())
		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))

		let importedItem = try await adapter.importDocument(at: createFileToImport(), toParentItemIdentifier: .rootContainer)

		let importedID = try XCTUnwrap(importedItem?.metadata.id)
		XCTAssertNotEqual(itemID, importedID)
		XCTAssertEqual("ItemToBeImported.txt", metadataManagerMock.cachedMetadata[importedID]?.name)
		XCTAssertEqual(existingItemMetadata, metadataManagerMock.cachedMetadata[itemID])
	}

	func testImportDocumentReportsPlainDirectoryAsNoSuchItem() async throws {
		try cacheRootItemMetadata()
		let directoryURL = tmpDirectory.appendingPathComponent("Plain Folder", isDirectory: true)
		try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)
		try "content".write(to: directoryURL.appendingPathComponent("child.txt"), atomically: true, encoding: .utf8)
		let cachedMetadataCount = metadataManagerMock.cachedMetadata.count

		let adapter = createFullyMockedAdapter()

		await XCTAssertThrowsAsyncError(try await adapter.importDocument(at: directoryURL, toParentItemIdentifier: .rootContainer)) { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, error as NSError)
		}
		XCTAssertEqual(cachedMetadataCount, metadataManagerMock.cachedMetadata.count, "Created a placeholder row for a plain directory")
		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled)
	}

	/**
	 Uses a path that cannot be inspected, because for anything that exists the resource value answers first and the fallback
	 this pins is never reached.
	 */
	func testUninspectableItemWithUnregisteredExtensionIsNotTreatedAsPackage() {
		XCTAssertFalse(adapter.isPackage(at: tmpDirectory.appendingPathComponent("Gone.unregisteredext", isDirectory: true)))
	}

	func testDirectoryWithUnregisteredExtensionIsNotTreatedAsPackage() throws {
		let directoryURL = tmpDirectory.appendingPathComponent("Archive.unregisteredext", isDirectory: true)
		try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)

		XCTAssertFalse(adapter.isPackage(at: directoryURL))
	}

	func testPackageIsTreatedAsPackage() throws {
		let packageURL = try createPackage()

		XCTAssert(adapter.isPackage(at: packageURL))
	}

	/// iWork writes flat documents that carry a declared package extension, so the extension alone must never decide.
	func testFlatFileWithPackageExtensionIsNotTreatedAsPackage() throws {
		let fileURL = tmpDirectory.appendingPathComponent("Flat.rtfd", isDirectory: false)
		try "TestContent".write(to: fileURL, atomically: true, encoding: .utf8)

		XCTAssertFalse(adapter.isPackage(at: fileURL))
	}

	/// Reaches the fallback, because the resource value cannot be read for an item that is not there.
	func testUninspectableItemWithPackageExtensionIsNotTreatedAsPackage() {
		XCTAssertFalse(adapter.isPackage(at: tmpDirectory.appendingPathComponent("Gone.rtfd", isDirectory: true)))
	}

	/// Rollback finds copied bytes only via their cached-file row.
	func testLocalPackageImportRemovesCopiedBytesWhenCachingThemFails() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		cachedFileManagerMock.cacheLocalFileInfoThrowableError = CloudProviderError.noInternetConnection

		XCTAssertThrowsError(try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer))

		try assertNoCopyLeftBehind()
		assertPackageImportRolledBack()
	}

	/// The copy of an immutable file is immutable as well.
	func testImportOfAnImmutableFileThatCannotBeCachedLeavesNoCopyBehind() throws {
		try cacheRootItemMetadata()
		let fileURL = try createFileToImport()
		let packageURL = try createPackage()
		for url in [fileURL, packageURL.appendingPathComponent("TXT.rtf")] {
			try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
		}
		defer {
			for subpath in FileManager.default.subpaths(atPath: tmpDirectory.path) ?? [] {
				try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: tmpDirectory.appendingPathComponent(subpath).path)
			}
		}
		cachedFileManagerMock.cacheLocalFileInfoThrowableError = MockError.notMocked

		XCTAssertThrowsError(try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer))
		XCTAssertThrowsError(try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer))

		try assertNoCopyLeftBehind()
		assertPackageImportRolledBack()
	}

	private func assertNoCopyLeftBehind(file: StaticString = #filePath, line: UInt = #line) throws {
		let itemDirectories = try FileManager.default.contentsOfDirectory(atPath: tmpDirectory.path).filter { Int64($0) != nil }
		XCTAssertFalse(itemDirectories.isEmpty, file: file, line: line)
		for itemDirectory in itemDirectories {
			let contents = try FileManager.default.contentsOfDirectory(atPath: tmpDirectory.appendingPathComponent(itemDirectory).path)
			XCTAssert(contents.isEmpty, "Left cleartext behind in \(itemDirectory): \(contents)", file: file, line: line)
		}
	}

	/// Only reachable through `localPackageImport` directly: `isPackage` reports `false` for a link, so `importDocument`
	/// routes a symbolic link to the ordinary single-file path instead.
	func testLocalPackageImportRejectsASymbolicLinkRoot() throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let linkURL = tmpDirectory.appendingPathComponent("Link.rtfd", isDirectory: true)
		try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: packageURL)

		XCTAssertThrowsError(try adapter.localPackageImport(fileURL: linkURL, parentIdentifier: .rootContainer)) { error in
			guard case FileProviderAdapterError.symbolicLinkNotSupported = error else {
				XCTFail("Throws the wrong error: \(error)")
				return
			}
		}
	}

	func testLocalPackageImportNormalizesEveryPathComponentToNFC() throws {
		try cacheRootItemMetadata()
		let nfdFolderName = "Anha\u{0308}nge"
		let nfcFolderName = "Anhänge"
		let nfdFileName = "Erho\u{0308}hung.txt"
		let nfcFileName = "Erhöhung.txt"
		XCTAssertNotEqual(Array(nfdFolderName.utf8), Array(nfcFolderName.utf8))

		let packageURL = tmpDirectory.appendingPathComponent("Design Notes.rtfd", isDirectory: true)
		let interiorURL = packageURL.appendingPathComponent(nfdFolderName, isDirectory: true)
		try FileManager.default.createDirectory(at: interiorURL, withIntermediateDirectories: true)
		try "TestContent".write(to: interiorURL.appendingPathComponent(nfdFileName), atomically: true, encoding: .utf8)

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)

		let interior = try XCTUnwrap(result.rootFolder.children.first)
		// Swift string equality treats NFD and NFC as equal, so only the bytes prove normalization happened.
		XCTAssertEqual(Array(nfcFolderName.utf8), Array(interior.itemMetadata.name.utf8))
		let file = try XCTUnwrap(interior.children.first)
		XCTAssertEqual(Array(nfcFileName.utf8), Array(file.itemMetadata.name.utf8))
		let resolvedPath = try metadataManagerMock.getCloudPath(for: XCTUnwrap(file.itemMetadata.id))
		XCTAssertEqual(Array("/Design Notes.rtfd/\(nfcFolderName)/\(nfcFileName)".utf8), Array(resolvedPath.path.utf8))
	}

	// MARK: Package Scheduling

	/**
	 Observes task *construction* rather than scheduling, because an implementation that builds child workflows eagerly and only
	 defers `schedule` would already have snapshotted a stale path and registered dependency state.
	 */
	func testFailedPackageFolderNeverConstructsTasksForItsDescendants() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()
		let provider = CloudProviderGraphMock()
		let scheduler = GraphWorkflowSchedulerMock()
		scheduler.failsTestOnError = false
		let adapter = createPackageAdapter(provider: provider, scheduler: scheduler)

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		let attachments = try XCTUnwrap(result.rootFolder.children.first { $0.itemMetadata.name == "Attachments" })
		let logo = try XCTUnwrap(attachments.children.first { $0.itemMetadata.name == "logo.png" })
		let deep = try XCTUnwrap(attachments.children.first { $0.itemMetadata.name == "Deep" })
		let note = try XCTUnwrap(deep.children.first)
		let sibling = try XCTUnwrap(result.rootFolder.children.first { $0.itemMetadata.name == "TXT.rtf" })
		provider.failureByCloudPath[CloudPath("/Design Notes.rtfd/Attachments")] = CloudProviderError.noInternetConnection

		metadataManagerMock.getCloudPathForReceivedInvocations.removeAll()
		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)
		await adapter.awaitWorkflows()

		let constructedFor = Set(metadataManagerMock.getCloudPathForReceivedInvocations)
		XCTAssertFalse(try constructedFor.contains(XCTUnwrap(deep.itemMetadata.id)), "Constructed a task for a folder below a failed folder")
		XCTAssertFalse(try constructedFor.contains(XCTUnwrap(logo.itemMetadata.id)), "Constructed a task for a file below a failed folder")
		XCTAssertFalse(try constructedFor.contains(XCTUnwrap(note.itemMetadata.id)), "Constructed a task for a nested file below a failed folder")

		// The sibling subtree is independent and must be unaffected.
		XCTAssertNotNil(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd/TXT.rtf")))
		let registeredIDs = uploadTaskManagerMock.registerUploadReceivedInvocations.map(\.id)
		XCTAssert(try registeredIDs.contains(XCTUnwrap(sibling.itemMetadata.id)))

		// Failed after the completion handler already reported success, so the local subtree survives and every descendant is marked instead.
		try assertPersisted(attachments.itemMetadata, statusCode: .uploadError)
		try assertPersisted(deep.itemMetadata, statusCode: .uploadError)
		try assertPackageFileMarkedAsUploadError(logo)
		try assertPackageFileMarkedAsUploadError(note)
		XCTAssertNotNil(try cachedFileManagerMock.cachedLocalFileInfo[XCTUnwrap(note.itemMetadata.id)])
	}

	func testDeletingPackageSubfolderDuringParentCreationSchedulesNoCreation() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()
		let provider = CloudProviderGraphMock()
		let scheduler = GraphWorkflowSchedulerMock()
		let adapter = createPackageAdapter(provider: provider, scheduler: scheduler)
		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		let attachments = try XCTUnwrap(result.rootFolder.children.first { $0.itemMetadata.name == "Attachments" })
		let logo = try XCTUnwrap(attachments.children.first { $0.itemMetadata.name == "logo.png" })
		_ = try deletionTaskManagerMock.createTask(for: attachments.itemMetadata, cloudPath: CloudPath("/Design Notes.rtfd/Attachments"))

		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)
		await adapter.awaitWorkflows()

		XCTAssertNil(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd/Attachments")), "Created a folder whose deletion is pending")
		XCTAssertNotNil(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd/TXT.rtf")))
		try assertPersisted(attachments.itemMetadata, statusCode: .uploadError)
		try assertPersisted(logo.itemMetadata, statusCode: .uploadError)
	}

	func testPackageChildrenOfPendingDeleteFolderAreMarkedFailed() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let provider = CloudProviderGraphMock()
		let adapter = createPackageAdapter(provider: provider, scheduler: GraphWorkflowSchedulerMock())
		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		let file = try XCTUnwrap(result.rootFolder.children.first)
		// The package's deletion is admitted while its folder is being created: the lookup before the creation finds none, every later one finds it.
		let lookups = OSAllocatedUnfairLock(initialState: 0)
		deletionTaskManagerMock.hasPendingDeletionOnItemOrAncestorOfClosure = { _ in
			lookups.withLock { lookups in
				lookups += 1
				return lookups > 1
			}
		}

		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)
		await adapter.awaitWorkflows()

		XCTAssertNotNil(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd")))
		XCTAssertNil(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd/TXT.rtf")), "Uploaded into a package whose deletion is pending")
		try assertPersisted(file.itemMetadata, statusCode: .uploadError)
		XCTAssert(fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.isEmpty, "Signalled an item whose deletion is pending")
	}

	func testCollidingPackageRootIsRenamedAndImportSucceeds() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let provider = CloudProviderGraphMock()
		try provider.virtualCloudFileSystem.createItem(at: CloudPath("/Design Notes.rtfd"), metadata: .init(name: "Design Notes.rtfd", cloudPath: CloudPath("/Design Notes.rtfd"), itemType: .folder, lastModifiedDate: nil, size: nil))
		let adapter = createPackageAdapter(provider: provider, scheduler: GraphWorkflowSchedulerMock())

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)

		let renamedName = try XCTUnwrap(metadataManagerMock.getCachedMetadata(for: XCTUnwrap(result.rootFolder.itemMetadata.id))).name
		XCTAssertNotEqual("Design Notes.rtfd", renamedName)
		XCTAssert(renamedName.hasPrefix("Design Notes ("), "Unexpected collision name: \(renamedName)")
		XCTAssert(renamedName.hasSuffix(").rtfd"), "Unexpected collision name: \(renamedName)")
		try assertPersisted(result.rootFolder.itemMetadata, name: renamedName, statusCode: .isUploaded)
		// Nothing was written into the folder that was already there.
		XCTAssert(try XCTUnwrap(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd"))).children.isEmpty)
		XCTAssertNotNil(provider.virtualCloudFileSystem.getItem(at: CloudPath("/\(renamedName)/TXT.rtf")))

		// Without a signal per node the subtree only shows up on the next enumeration.
		let signalledNames = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.map { $0.filename }
		XCTAssert(signalledNames.contains(renamedName), "Never signalled the package root: \(signalledNames)")
		XCTAssert(signalledNames.contains("TXT.rtf"), "Never signalled the package child: \(signalledNames)")
	}

	/// Renaming a component inside a package changes user data, so an interior collision has to fail rather than rename.
	func testCollidingInteriorPackageFolderFailsWithoutRenamingAnything() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createNestedPackage()
		let provider = CloudProviderGraphMock()
		let scheduler = GraphWorkflowSchedulerMock()
		scheduler.failsTestOnError = false
		let adapter = createPackageAdapter(provider: provider, scheduler: scheduler)
		provider.failureByCloudPath[CloudPath("/Design Notes.rtfd/Attachments")] = CloudProviderError.itemAlreadyExists

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		let attachments = try XCTUnwrap(result.rootFolder.children.first { $0.itemMetadata.name == "Attachments" })
		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)

		try assertPersisted(attachments.itemMetadata, name: "Attachments", statusCode: .uploadError)
		// The root's own files still upload; only `Attachments` must be missing, and nothing like `Attachments (1)` may appear.
		let packageChildren = try XCTUnwrap(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd"))).children.map { $0.metadata.name }
		XCTAssertEqual([".metadata", "TXT.rtf"], packageChildren.sorted(), "A collision-generated interior object was created remotely")
	}

	func testCreateDirectoryOutsideAPackageStillRenamesOnCollision() async throws {
		try cacheRootItemMetadata()
		let provider = CloudProviderGraphMock()
		try provider.virtualCloudFileSystem.createItem(at: CloudPath("/Reports"), metadata: .init(name: "Reports", cloudPath: CloudPath("/Reports"), itemType: .folder, lastModifiedDate: nil, size: nil))
		let adapter = createPackageAdapter(provider: provider, scheduler: GraphWorkflowSchedulerMock())

		let item = try await adapter.createDirectory(withName: "Reports", inParentItemIdentifier: .rootContainer)
		XCTAssertNotNil(item)
		// The completion handler fires before the workflow runs, so only the workflow settling marks the rename as done.
		await adapter.awaitWorkflows()
		XCTAssertEqual(1, fileProviderItemUpdateDelegateMock.signalUpdateForCallsCount)

		let renamedName = try XCTUnwrap(fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.last).filename
		XCTAssertNotEqual("Reports", renamedName)
		XCTAssert(renamedName.hasPrefix("Reports ("), "Unexpected collision name: \(renamedName)")
	}

	/// A file upload never reaches the collision handler, so it is never renamed. The upload executor records the collision itself.
	func testCollidingPackageFileSurfacesAsFilenameCollision() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let provider = CloudProviderGraphMock()
		let scheduler = GraphWorkflowSchedulerMock()
		let adapter = createPackageAdapter(provider: provider, scheduler: scheduler)
		provider.failureByCloudPath[CloudPath("/Design Notes.rtfd/TXT.rtf")] = CloudProviderError.itemAlreadyExists

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		let child = try XCTUnwrap(result.rootFolder.children.first)
		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)

		try assertPersisted(child.itemMetadata, name: "TXT.rtf", statusCode: .uploadError)
		XCTAssertEqual(NSFileProviderError(.filenameCollision) as NSError, uploadTaskManagerMock.recordFailureReceivedInvocations.last?.error)
	}

	/// A child that fails before its workflow exists is absorbed by its parent, so without marking it keeps showing as uploading.
	func testPackageFileFailingRegistrationIsMarkedAsUploadError() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let adapter = createPackageAdapter(provider: CloudProviderGraphMock(), scheduler: GraphWorkflowSchedulerMock())

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		let child = try XCTUnwrap(result.rootFolder.children.first)
		uploadTaskManagerMock.registerUploadThrowableError = MockError.notMocked
		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)

		try assertPackageFileMarkedAsUploadError(child)
	}

	func testPackageFileFailingTaskConstructionIsMarkedAsUploadError() async throws {
		try cacheRootItemMetadata()
		let packageURL = try createPackage()
		let adapter = createPackageAdapter(provider: CloudProviderGraphMock(), scheduler: GraphWorkflowSchedulerMock())

		let result = try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer)
		let child = try XCTUnwrap(result.rootFolder.children.first)
		uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationClosure = { _, _ in
			throw MockError.notMocked
		}
		try await adapter.schedulePackageFolder(result.rootFolder, isRoot: true)

		try assertPackageFileMarkedAsUploadError(child)
	}

	// MARK: ItemChanged

	func testItemChanged() async throws {
		let itemMetadata = ItemMetadata(id: itemID, name: "Item.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		metadataManagerMock.cachedMetadata[itemID] = itemMetadata
		let adapter = createFullyMockedAdapter()

		let fileURL = tmpDirectory.appendingPathComponent("/\(itemID)/Item.txt")
		try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: false)
		let fileContent = "TestContent"
		try fileContent.write(to: fileURL, atomically: true, encoding: .utf8)

		adapter.itemChanged(at: fileURL)

		XCTAssertEqual([itemID: .isUploading], metadataManagerMock.setStatusCode)

		// Check that the local file info was cached
		XCTAssertEqual(1, cachedFileManagerMock.cachedLocalFileInfo.count)
		guard let cachedLocalFileInfo = cachedFileManagerMock.cachedLocalFileInfo[itemID] else {
			XCTFail("CachedLocalFileInfo is nil")
			return
		}
		XCTAssertEqual(itemID, cachedLocalFileInfo.correspondingItem)
		XCTAssertEqual(fileURL, cachedLocalFileInfo.localURL)

		// Check that the correct uploadTask was created
		XCTAssertEqual([itemID], uploadTaskManagerMock.registerUploadReceivedInvocations.map(\.id))

		await adapter.awaitWorkflows()
		XCTAssertEqual([itemID], uploadTaskManagerMock.getTaskForOnURLSessionTaskCreationReceivedInvocations.map { $0.uploadTask.correspondingItem })
	}

	/// The maintenance mode refuses both writes for an item without an earlier record.
	func testSaveWhoseFailureCannotBeRecordedKeepsRetry() throws {
		metadataManagerMock.cachedMetadata[itemID] = ItemMetadata(id: itemID, name: "Item.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		let fileURL = tmpDirectory.appendingPathComponent("/\(itemID)/Item.txt")
		try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: false)
		try "TestContent".write(to: fileURL, atomically: true, encoding: .utf8)
		uploadTaskManagerMock.registerUploadThrowableError = MockError.notMocked
		uploadTaskManagerMock.recordFailureThrowableError = MockError.notMocked

		adapter.itemChanged(at: fileURL)

		let item = try XCTUnwrap(adapter.item(for: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)) as? FileProviderItem)
		XCTAssertEqual(true, item.userInfo?["enableRetryWaitingUploadAction"] as? Bool)
	}

	/// An editor that kept the file open during a rename saves under the old name.
	func testFailedRegistrationOfASaveUnderTheOldNameLeavesItsBaseUnknown() throws {
		metadataManagerMock.cachedMetadata[itemID] = ItemMetadata(id: itemID, name: "New.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let newURL = tmpDirectory.appendingPathComponent("/\(itemID)/New.txt")
		cachedFileManagerMock.cachedLocalFileInfo[itemID] = LocalCachedFileInfo(lastModifiedDate: Date(timeIntervalSince1970: 1), correspondingItem: itemID, localLastModifiedDate: Date(), localURL: newURL, contentHash: "NEW")
		uploadTaskManagerMock.registerUploadThrowableError = MockError.notMocked

		for (savedFileURL, isBaseKnown) in [(newURL, true), (newURL.deletingLastPathComponent().appendingPathComponent("Old.txt"), false)] {
			try uploadTaskManagerMock.removeTaskRecord(for: itemID)

			adapter.itemChanged(at: savedFileURL)

			let taskRecord = try XCTUnwrap(uploadTaskManagerMock.taskRecords[itemID])
			XCTAssertNotNil(taskRecord.uploadErrorCode)
			XCTAssertEqual(isBaseKnown, taskRecord.baseContentHash != nil, savedFileURL.lastPathComponent)
		}
	}

	// MARK: Replace Existing

	func testReplaceExisting() async throws {
		try cacheRootItemMetadata()

		let itemFolderURL = tmpDirectory.appendingPathComponent("\(itemID)", isDirectory: true)
		try FileManager.default.createDirectory(at: itemFolderURL, withIntermediateDirectories: true)
		let expectedFileURL = itemFolderURL.appendingPathComponent("File 1", isDirectory: false)
		let existingFileContent = "Existing Content"
		try existingFileContent.write(to: expectedFileURL, atomically: true, encoding: .utf8)
		let existingItemMetadata = ItemMetadata(id: itemID, name: "File 1", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, isCandidateForCacheCleanup: false)
		try metadataManagerMock.cacheMetadata(existingItemMetadata)
		try cachedFileManagerMock.cacheLocalFileInfo(for: itemID, localURL: expectedFileURL, lastModifiedDate: Date(timeIntervalSince1970: 0))

		let fileURL = tmpDirectory.appendingPathComponent("File 1", isDirectory: false)
		let fileContent = "TestContent"
		try fileContent.write(to: fileURL, atomically: true, encoding: .utf8)

		// The scheduler never finishes the deletion, so the import happens while the item is still pending deletion in the cloud.
		let adapter = FileProviderAdapter(domainIdentifier: .test, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, itemEnumerationTaskManager: itemEnumerationTaskManagerMock, downloadTaskManager: downloadTaskManagerMock, scheduler: PendingWorkflowSchedulerMock(), maxParallelUploads: 1, maxParallelDownloads: 1, provider: cloudProviderMock, fileCoordinatorPurposeIdentifier: fileCoordinatorPurposeIdentifier, localURLProvider: localURLProviderMock, taskRegistrator: taskRegistratorMock, moveLeftoverLock: nil)

		try await adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID))
		let importedItem = try await adapter.importDocument(at: fileURL, toParentItemIdentifier: .rootContainer)

		let fileProviderItem = try XCTUnwrap(importedItem, "Can't cast to FileProviderItem")
		let replacementID = try XCTUnwrap(fileProviderItem.metadata.id)
		XCTAssertNotEqual(itemID, replacementID, "The import took the row of the item whose deletion is pending")
		XCTAssertEqual(existingItemMetadata.name, fileProviderItem.metadata.name)
		XCTAssertEqual(existingItemMetadata.type, fileProviderItem.metadata.type)
		XCTAssertEqual(11, fileProviderItem.metadata.size)
		XCTAssertEqual(existingItemMetadata.parentID, fileProviderItem.metadata.parentID)
		XCTAssertEqual(.isUploading, fileProviderItem.metadata.statusCode)
		XCTAssert(fileProviderItem.metadata.isPlaceholderItem)
		XCTAssertFalse(fileProviderItem.metadata.isMaybeOutdated)

		// The original stays as it was, because a refused deletion brings it back.
		XCTAssertEqual(existingItemMetadata, metadataManagerMock.cachedMetadata[itemID])
		XCTAssertEqual(existingFileContent, try String(contentsOf: expectedFileURL, encoding: .utf8))
		XCTAssertEqual(Date(timeIntervalSince1970: 0), cachedFileManagerMock.cachedLocalFileInfo[itemID]?.lastModifiedDate)

		let replacementURL = try XCTUnwrap(fileProviderItem.localURL)
		XCTAssertNotEqual(expectedFileURL, replacementURL)
		XCTAssertEqual(fileContent, try String(contentsOf: replacementURL, encoding: .utf8))
		XCTAssertEqual(replacementURL, cachedFileManagerMock.cachedLocalFileInfo[replacementID]?.localURL)
	}

	// MARK: Unicode Normalization

	func testLocalItemImportNormalizesNFDFilenameToNFC() throws {
		let permissionProviderMock = PermissionProviderMock()
		try withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading

			try cacheRootItemMetadata()
			// Foundation's normalization would turn the second name into "Ä.pdf".
			for (nfdName, nfcName) in [("Erh\u{006F}\u{0308}hung.pdf", "Erhöhung.pdf"), ("\u{10041}\u{308}.pdf", "\u{10041}\u{308}.pdf")] {
				let fileURL = tmpDirectory.appendingPathComponent(nfdName, isDirectory: false)
				try "test".write(to: fileURL, atomically: true, encoding: .utf8)

				let result = try adapter.localItemImport(fileURL: fileURL, parentIdentifier: .rootContainer)

				let storedName = result.item.filename
				XCTAssertEqual(Array(storedName.utf8), Array(nfcName.utf8), "Filename should be stored in NFC form")
			}
		}
	}

	/// The Files app hands over packages such as `.rtfd` as directories.
	private func createPackage() throws -> URL {
		let packageURL = tmpDirectory.appendingPathComponent("Design Notes.rtfd", isDirectory: true)
		try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: false)
		try "TestContent".write(to: packageURL.appendingPathComponent("TXT.rtf"), atomically: true, encoding: .utf8)
		return packageURL
	}

	/**
	 A nested package, so that parent-before-child chaining is actually exercised.

	 Package types that are nested by nature tend to be declared by apps a stock simulator does not have, which would make the
	 package check reject them for reasons unrelated to what is under test, so a nested `.rtfd` stands in for them.
	 */
	private func createNestedPackage() throws -> URL {
		let packageURL = tmpDirectory.appendingPathComponent("Design Notes.rtfd", isDirectory: true)
		let attachmentsURL = packageURL.appendingPathComponent("Attachments", isDirectory: true)
		let deepURL = attachmentsURL.appendingPathComponent("Deep", isDirectory: true)
		try FileManager.default.createDirectory(at: deepURL, withIntermediateDirectories: true)
		try "Metadata".write(to: packageURL.appendingPathComponent(".metadata"), atomically: true, encoding: .utf8)
		try "TestContent".write(to: packageURL.appendingPathComponent("TXT.rtf"), atomically: true, encoding: .utf8)
		try "Logo".write(to: attachmentsURL.appendingPathComponent("logo.png"), atomically: true, encoding: .utf8)
		try "Attached note".write(to: attachmentsURL.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
		try "Note".write(to: deepURL.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
		return packageURL
	}

	private func createFileToImport() throws -> URL {
		let fileURL = tmpDirectory.appendingPathComponent("ItemToBeImported.txt", isDirectory: false)
		try "TestContent".write(to: fileURL, atomically: true, encoding: .utf8)
		return fileURL
	}

	private func cacheRootItemMetadata() throws {
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
	}

	private func assertPackageImportRolledBack(file: StaticString = #filePath, line: UInt = #line) {
		let remaining = metadataManagerMock.cachedMetadata.values.filter { $0.id != NSFileProviderItemIdentifier.rootContainerDatabaseValue }
		XCTAssert(remaining.isEmpty, "Left metadata behind: \(remaining.map { $0.name })", file: file, line: line)
		XCTAssertFalse(uploadTaskManagerMock.registerUploadCalled, file: file, line: line)
	}

	/// Recording the failure instead would signal an item that the Files app never learns about and that is removed right after.
	private func assertLocalItemImportRolledBack(file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertNil(metadataManagerMock.cachedMetadata[itemID], "Left the placeholder row behind", file: file, line: line)
		XCTAssert(cachedFileManagerMock.cachedLocalFileInfo.isEmpty, "Left a cached-file row behind", file: file, line: line)
		XCTAssertFalse(FileManager.default.fileExists(atPath: expectedFileURL.path), "Left the copied cleartext behind", file: file, line: line)
		XCTAssertFalse(uploadTaskManagerMock.recordFailureCalled, "Recorded a failure for an item it removes", file: file, line: line)
		XCTAssert(fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.isEmpty, "Signalled an item it removes", file: file, line: line)
	}

	private func assertPackageFileMarkedAsUploadError(_ node: FileProviderAdapter.ImportedPackageNode, file: StaticString = #filePath, line: UInt = #line) throws {
		let id = try XCTUnwrap(node.itemMetadata.id, file: file, line: line)
		try assertPersisted(node.itemMetadata, statusCode: .uploadError, file: file, line: line)
		let recordedFailure = uploadTaskManagerMock.recordFailureReceivedInvocations.last { $0.id == id }
		XCTAssertEqual(NSFileProviderError(.noSuchItem) as NSError, recordedFailure?.error, file: file, line: line)
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: id)
		let signalledItem = fileProviderItemUpdateDelegateMock.signalUpdateForReceivedInvocations.last { $0.itemIdentifier == itemIdentifier } as? FileProviderItem
		XCTAssertNotNil(signalledItem?.uploadingError, "Never signalled the failure", file: file, line: line)
		// Success was already reported, so the copied bytes may be all the user has left.
		let localURL = try XCTUnwrap(node.localURL, file: file, line: line)
		XCTAssert(FileManager.default.fileExists(atPath: localURL.path), "Deleted cached bytes after success was already reported", file: file, line: line)
	}

	private func assertLocalURLProviderCalledWithItemID() {
		XCTAssertEqual([NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID)], localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierReceivedInvocations)
	}

	private func assertAllExpectedPropertiesSet(for item: NSFileProviderItem) throws {
		let resourceValues = try expectedFileURL.resourceValues(forKeys: [.creationDateKey, .nameKey, .contentModificationDateKey, .typeIdentifierKey, .totalFileSizeKey])

		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: itemID), item.itemIdentifier)
		XCTAssertEqual(.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual(resourceValues.name, item.filename)
		XCTAssertEqual(resourceValues.contentModificationDate, item.contentModificationDate)
		XCTAssertEqual(resourceValues.typeIdentifier, item.typeIdentifier)
		XCTAssertEqual(resourceValues.totalFileSize as NSNumber?, item.documentSize)
		XCTAssertNotNil(item.capabilities)
	}
}

/// @unchecked Sendable: test double, only used from the main actor
private final class FileCoordinatorSpy: NSFileCoordinator, @unchecked Sendable {
	var readingItemURLs = [URL]()
	var readingError: NSError?
	var skipsReader = false
	var willRead: ((URL) -> Void)?

	override func coordinate(readingItemAt url: URL, options: NSFileCoordinator.ReadingOptions, error outError: NSErrorPointer, byAccessor reader: (URL) -> Void) {
		readingItemURLs.append(url)
		if let readingError = readingError {
			outError?.pointee = readingError
			return
		}
		guard !skipsReader else {
			return
		}
		willRead?(url)
		super.coordinate(readingItemAt: url, options: options, error: outError, byAccessor: reader)
	}
}
