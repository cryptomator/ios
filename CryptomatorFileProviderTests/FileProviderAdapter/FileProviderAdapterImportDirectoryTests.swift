//
//  FileProviderAdapterImportDirectoryTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 21.03.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import XCTest
@testable import CryptomatorFileProvider

class FileProviderAdapterImportDirectoryTests: FileProviderAdapterTestCase {
	private lazy var localFileURL = tmpDirectory.appendingPathComponent("test.txt")

	override func setUp() async throws {
		try await super.setUp()
		let fileContent = "Content"
		try fileContent.write(to: localFileURL, atomically: true, encoding: .utf8)
	}

	func testImportDirectory() async throws {
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { [tmpDirectory] in
			return tmpDirectory!.appendingPathComponent($0.rawValue)
		}
		metadataManagerMock.cachedMetadata[1] = ItemMetadata(id: 1, name: "/", type: .folder, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let folderCreationRelease = OneShotSignal<Void>()
		let adapter = createPackageAdapter(provider: CloudProviderGraphMock(folderCreationRelease: folderCreationRelease), scheduler: GraphWorkflowSchedulerMock())
		let directoryCount = 5
		var parentIdentifier: NSFileProviderItemIdentifier = .rootContainer

		for _ in 0 ..< directoryCount {
			parentIdentifier = try await createDirectoryWithFiles(adapter: adapter, parentIdentifier: parentIdentifier).itemIdentifier
		}
		folderCreationRelease.fulfill(())
		// The completion handlers fire before the workflows run, so only the workflows settling marks their end.
		await adapter.awaitWorkflows()
		XCTAssertEqual(directoryCount * 2, fileProviderItemUpdateDelegateMock.signalUpdateForCallsCount)
	}

	// MARK: Cancellation

	func testProviderCancellationMarksPackageFileAsFailed() async throws {
		let provider = CloudProviderGraphMock()
		provider.failureByCloudPath[CloudPath("/Design Notes.rtfd/TXT.rtf")] = CancellationError()
		let adapter = createPackageAdapter(provider: provider, scheduler: GraphWorkflowSchedulerMock())
		let rootFolder = try importPackage(adapter: adapter)
		let file = try XCTUnwrap(rootFolder.children.first { $0.itemMetadata.name == "TXT.rtf" })

		try await adapter.schedulePackageFolder(rootFolder, isRoot: true)

		try assertPersisted(file.itemMetadata, statusCode: .uploadError)
		let fileID = try XCTUnwrap(file.itemMetadata.id)
		let recordedError = uploadTaskManagerMock.recordFailureReceivedInvocations.last { $0.id == fileID }
		XCTAssertEqual((CancellationError() as NSError).domain, recordedError?.error.domain, "Recorded the cancellation as a different error")
		XCTAssertNotNil(try cachedFileManagerMock.cachedLocalFileInfo[XCTUnwrap(file.itemMetadata.id)], "Retry Upload needs the local copy")
	}

	func testProviderCancellationOnPackageFolderMarksWholeSubtree() async throws {
		let provider = CloudProviderGraphMock()
		provider.failureByCloudPath[CloudPath("/Design Notes.rtfd/Attachments")] = CancellationError()
		let scheduler = GraphWorkflowSchedulerMock()
		scheduler.failsTestOnError = false
		let adapter = createPackageAdapter(provider: provider, scheduler: scheduler)
		let rootFolder = try importPackage(adapter: adapter)
		let attachments = try XCTUnwrap(rootFolder.children.first { $0.itemMetadata.name == "Attachments" })
		let deep = try XCTUnwrap(attachments.children.first { $0.itemMetadata.name == "Deep" })
		let logo = try XCTUnwrap(attachments.children.first { $0.itemMetadata.name == "logo.png" })
		let note = try XCTUnwrap(deep.children.first)

		try await adapter.schedulePackageFolder(rootFolder, isRoot: true)

		try assertPersisted(attachments.itemMetadata, statusCode: .uploadError)
		try assertPersisted(deep.itemMetadata, statusCode: .uploadError)
		try assertPersisted(logo.itemMetadata, statusCode: .uploadError)
		try assertPersisted(note.itemMetadata, statusCode: .uploadError)
		let markedFileIDs = uploadTaskManagerMock.recordFailureReceivedInvocations.map { $0.id }
		XCTAssertEqual(Set([logo.itemMetadata.id, note.itemMetadata.id].compactMap { $0 }), Set(markedFileIDs), "Did not record a failure for every file below the cancelled folder")
		// The sibling subtree is independent and must be unaffected.
		XCTAssertNotNil(provider.virtualCloudFileSystem.getItem(at: CloudPath("/Design Notes.rtfd/TXT.rtf")))
	}

	private func importPackage(adapter: FileProviderAdapter) throws -> FileProviderAdapter.ImportedPackageFolder {
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { [tmpDirectory] identifier in
			guard let itemID = identifier.databaseValue else {
				return nil
			}
			return tmpDirectory!.appendingPathComponent("\(itemID)", isDirectory: true)
		}
		let rootItemMetadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Home", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(rootItemMetadata)
		let packageURL = tmpDirectory.appendingPathComponent("Design Notes.rtfd", isDirectory: true)
		let attachmentsURL = packageURL.appendingPathComponent("Attachments", isDirectory: true)
		let deepURL = attachmentsURL.appendingPathComponent("Deep", isDirectory: true)
		try FileManager.default.createDirectory(at: deepURL, withIntermediateDirectories: true)
		try "TestContent".write(to: packageURL.appendingPathComponent("TXT.rtf"), atomically: true, encoding: .utf8)
		try "Logo".write(to: attachmentsURL.appendingPathComponent("logo.png"), atomically: true, encoding: .utf8)
		try "Note".write(to: deepURL.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
		return try adapter.localPackageImport(fileURL: packageURL, parentIdentifier: .rootContainer).rootFolder
	}

	private func createDirectoryWithFiles(adapter: FileProviderAdapter, parentIdentifier: NSFileProviderItemIdentifier) async throws -> NSFileProviderItem {
		let createdItem = try await adapter.createDirectory(withName: "1", inParentItemIdentifier: parentIdentifier)
		let firstDirectoryItem = try XCTUnwrap(createdItem)
		_ = try await adapter.importDocument(at: localFileURL, toParentItemIdentifier: firstDirectoryItem.itemIdentifier)
		return firstDirectoryItem
	}
}
