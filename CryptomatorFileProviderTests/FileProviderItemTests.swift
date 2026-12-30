//
//  FileProviderItemTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 01.07.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import MobileCoreServices
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class FileProviderItemTests: XCTestCase {
	func testRootItem() {
		let cloudPath = CloudPath("/")
		let metadata = ItemMetadata(id: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "root", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, item.itemIdentifier)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual("public.folder", item.typeIdentifier)
	}

	func testFileItem() {
		let cloudPath = CloudPath("/test.txt")
		let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), item.itemIdentifier)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual("test.txt", item.filename)
		XCTAssertEqual(100, item.documentSize)
		XCTAssertTrue(item.isUploaded)
		XCTAssertFalse(item.isUploading)
		XCTAssertFalse(item.isDownloading)
		XCTAssertFalse(item.isDownloaded)
		XCTAssertEqual("public.plain-text", item.typeIdentifier)
	}

	func testFolderItem() {
		let cloudPath = CloudPath("/test Folder/")
		let metadata = ItemMetadata(id: 2, name: "test Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), item.itemIdentifier)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual("test Folder", item.filename)
		XCTAssertNil(item.documentSize)
		XCTAssertTrue(item.isUploaded)
		XCTAssertFalse(item.isUploading)
		XCTAssertFalse(item.isDownloading)
		XCTAssertTrue(item.isDownloaded)
		XCTAssertEqual("public.folder", item.typeIdentifier)
	}

	func testUploadError() {
		let cloudPath = CloudPath("/test.txt")
		let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		let lastFailedUploadDate = Date(timeIntervalSinceReferenceDate: 0)
		let failedUploadTask = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: lastFailedUploadDate, uploadErrorCode: NSFileProviderError.insufficientQuota.rawValue, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test, error: failedUploadTask.failedWithError)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), item.itemIdentifier)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual("test.txt", item.filename)
		XCTAssertEqual(100, item.documentSize)
		XCTAssertFalse(item.isUploaded)
		XCTAssertEqual("public.plain-text", item.typeIdentifier)
		guard let actualError = item.uploadingError as NSError? else {
			XCTFail("Item has no Error")
			return
		}
		let expectedError = NSFileProviderError(.insufficientQuota) as NSError
		XCTAssertTrue(expectedError.isEqual(actualError))
	}

	func testUploadErrorIsReadableWhateverItsDomain() throws {
		let expectedDescription = LocalizedString.getValue("fileProvider.error.uploadFailed")
		for type in [CloudItemType.file, .folder] {
			let metadata = ItemMetadata(id: 2, name: "test", type: type, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
			for error in [WebDAVError.httpError(statusCode: 500), URLError(.badServerResponse)] as [Error] {
				let item = FileProviderItem(metadata: metadata, domainIdentifier: .test, error: error)

				let uploadingError = try XCTUnwrap(item.uploadingError as NSError?)
				XCTAssertEqual(NSCocoaErrorDomain, uploadingError.domain, "Files shows a wrong text for any other domain")
				XCTAssertEqual(expectedDescription, uploadingError.localizedDescription)
			}
			let cocoaError = CocoaError(.fileWriteOutOfSpace)
			XCTAssertEqual(cocoaError as NSError, FileProviderItem(metadata: metadata, domainIdentifier: .test, error: cocoaError).uploadingError as NSError?)
		}
	}

	/// The database stores these values, so they must not change.
	func testPausedUploadSaysHowToFinishItWhenReadAgain() throws {
		for errorCode in [1, 2] {
			let metadata = ItemMetadata(id: 2, name: "test", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
			let taskRecord = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: errorCode, uploadErrorDomain: "org.cryptomator.UploadPauseError", uploadStartedAt: nil)
			let item = FileProviderItem(metadata: metadata, domainIdentifier: .test, error: taskRecord.failedWithError)

			let uploadingError = try XCTUnwrap(item.uploadingError as NSError?)
			XCTAssertEqual(NSCocoaErrorDomain, uploadingError.domain, "Files shows a wrong text for any other domain")
			XCTAssertEqual(LocalizedString.getValue("fileProvider.error.uploadPaused"), uploadingError.localizedDescription)
			XCTAssertEqual(true, item.userInfo?["enableRetryFailedUploadAction"] as? Bool)
		}
	}

	func testFailedFolderKeepsAnUploadErrorWhenReadAgain() {
		let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		XCTAssertNotNil(item.uploadingError)
	}

	func testFolderThatIsGoneFromTheCloudShowsAnUploadErrorWhateverItsStatus() {
		for statusCode in [ItemStatus.isUploaded, .isUploading] {
			let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: statusCode, isPlaceholderItem: false, isGoneFromTheCloud: true)
			let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
			XCTAssertFalse(item.isUploaded, "\(statusCode)")
			XCTAssertFalse(item.isUploading, "\(statusCode)")
			XCTAssertNotNil(item.uploadingError, "\(statusCode)")
		}
	}

	func testIsDownloadedOnlyForLocallyExistingFile() throws {
		let cloudPath = CloudPath("/test.txt")
		let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)

		let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)
		let localURL = tmpDir.appendingPathComponent("test.txt")

		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test, newestVersionLocallyCached: false, localURL: localURL)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), item.itemIdentifier)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, item.parentItemIdentifier)
		XCTAssertEqual("test.txt", item.filename)
		XCTAssertEqual(100, item.documentSize)
		XCTAssertTrue(item.isUploaded)
		XCTAssertFalse(item.isUploading)
		XCTAssertFalse(item.isDownloading)
		XCTAssertFalse(item.isDownloaded)
		XCTAssertEqual("public.plain-text", item.typeIdentifier)

		try "Foo".write(to: localURL, atomically: true, encoding: .utf8)

		let newestItem = FileProviderItem(metadata: metadata, domainIdentifier: .test, newestVersionLocallyCached: false, localURL: localURL)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2), newestItem.itemIdentifier)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainer, newestItem.parentItemIdentifier)
		XCTAssertEqual("test.txt", newestItem.filename)
		XCTAssertEqual(100, newestItem.documentSize)
		XCTAssertTrue(newestItem.isUploaded)
		XCTAssertFalse(newestItem.isUploading)
		XCTAssertFalse(newestItem.isDownloading)
		XCTAssertTrue(newestItem.isDownloaded)
		XCTAssertEqual("public.plain-text", item.typeIdentifier)
	}

	// MARK: Unsent Save

	func testUnsentSaveShowsTheLocalFile() throws {
		let (localCachedFileInfo, modificationDate) = try createLocalFile(content: "Unsent save")
		let failedUploadTask = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: NSFileProviderError.serverUnreachable.rawValue, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
		let runningUploadTask = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date())
		for (statusCode, uploadTask) in [(ItemStatus.uploadError, failedUploadTask), (.isUploading, runningUploadTask)] {
			let item = FileProviderItem(metadata: createFileMetadata(statusCode: statusCode), domainIdentifier: .test, localCachedFileInfo: localCachedFileInfo, uploadTask: uploadTask)
			XCTAssertEqual(11, item.documentSize)
			XCTAssertEqual(modificationDate, item.contentModificationDate)
		}
	}

	func testPendingMoveKeepsDateAndSizeOfTheCloudVersion() throws {
		let (localCachedFileInfo, _) = try createLocalFile(content: "Downloaded")
		let item = FileProviderItem(metadata: createFileMetadata(statusCode: .isUploading), domainIdentifier: .test, localCachedFileInfo: localCachedFileInfo, uploadTask: nil)
		XCTAssertEqual(100, item.documentSize)
		XCTAssertEqual(cloudDate, item.contentModificationDate)
	}

	func testUnsentSaveWithoutItsLocalFileKeepsDateAndSizeOfTheCloudVersion() {
		let localCachedFileInfo = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
		let uploadTask = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: nil, uploadErrorCode: nil, uploadErrorDomain: nil, uploadStartedAt: Date())
		let item = FileProviderItem(metadata: createFileMetadata(statusCode: .isUploading), domainIdentifier: .test, localCachedFileInfo: localCachedFileInfo, uploadTask: uploadTask)
		XCTAssertEqual(100, item.documentSize)
		XCTAssertEqual(cloudDate, item.contentModificationDate)
	}

	/// Earlier versions could turn a file with a waiting upload into a folder, which keeps the upload task and the cached file.
	func testFolderWithAnUploadTaskKeepsItsOwnDateAndSize() throws {
		let (localCachedFileInfo, _) = try createLocalFile(content: "Unsent save")
		let folderMetadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: cloudDate, statusCode: .isUploaded, isPlaceholderItem: false)
		let uploadTask = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: NSFileProviderError.noSuchItem.rawValue, uploadErrorDomain: NSFileProviderErrorDomain, uploadStartedAt: nil)
		let item = FileProviderItem(metadata: folderMetadata, domainIdentifier: .test, localCachedFileInfo: localCachedFileInfo, uploadTask: uploadTask)
		XCTAssertNil(item.documentSize)
		XCTAssertEqual(cloudDate, item.contentModificationDate)
	}

	private let cloudDate = Date(timeIntervalSinceReferenceDate: 0)

	private func createFileMetadata(statusCode: ItemStatus) -> ItemMetadata {
		return ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: cloudDate, statusCode: statusCode, isPlaceholderItem: false)
	}

	private func createLocalFile(content: String) throws -> (LocalCachedFileInfo, modificationDate: Date) {
		let localURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try content.write(to: localURL, atomically: true, encoding: .utf8)
		addTeardownBlock {
			try FileManager.default.removeItem(at: localURL)
		}
		let modificationDate = Date(timeIntervalSinceReferenceDate: 1000)
		try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: localURL.path)
		return (LocalCachedFileInfo(lastModifiedDate: cloudDate, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL), modificationDate)
	}

	// MARK: Capabilities

	func testCapabilitiesArePassedThroughFromPermissionProvider() {
		let permissionProviderMock = PermissionProviderMock()
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			let cloudPath = CloudPath("/test.txt")
			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
			let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)

			let capabilities: [NSFileProviderItemCapabilities] = [.allowsAddingSubItems, .allowsContentEnumerating, .allowsDeleting, .allowsReading, .allowsReparenting, .allowsWriting]
			for capability in capabilities {
				permissionProviderMock.getPermissionsForAtReturnValue = capability
				XCTAssertEqual(capability, item.capabilities)
			}
		}
	}

	// MARK: Evict File From Cache Action

	func testEvictFileFromCacheActionEnabled() throws {
		let item = try createLocallyCachedFileProviderItem(with: .isUploaded)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssert(userInfo["enableEvictFileFromCacheAction"] as? Bool ?? false)
	}

	func testEvictFileFromCacheActionDisabledForUploadingItem() throws {
		let item = try createLocallyCachedFileProviderItem(with: .isUploading)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableEvictFileFromCacheAction"] as? Bool ?? true)
	}

	func testEvictFileFromCacheActionDisabledForDownloadingItem() throws {
		let item = try createLocallyCachedFileProviderItem(with: .isDownloading)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableEvictFileFromCacheAction"] as? Bool ?? true)
	}

	func testEvictFileFromCacheActionDisabledForFailedUpload() throws {
		let item = try createLocallyCachedFileProviderItem(with: .uploadError)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableEvictFileFromCacheAction"] as? Bool ?? true)
	}

	func testEvictFileFromCacheActionDisabledForNotCachedFile() throws {
		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isDownloading, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableEvictFileFromCacheAction"] as? Bool ?? true)
	}

	func testEvictFileFromCacheActionDisabledForFolder() throws {
		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isDownloading, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableEvictFileFromCacheAction"] as? Bool ?? true)
	}

	// - MARK: Retry Failed Upload Action

	func testRetryFailedUploadActionEnabled() throws {
		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test, error: NSFileProviderError(.insufficientQuota)._nsError)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertTrue(userInfo["enableRetryFailedUploadAction"] as? Bool ?? false)
	}

	func testRetryFailedUploadActionDisabled() throws {
		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableRetryFailedUploadAction"] as? Bool ?? true)
	}

	func testRetryFailedUploadActionDisabledForFolder() throws {
		let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: true)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test, error: NSFileProviderError(.serverUnreachable)._nsError)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableRetryFailedUploadAction"] as? Bool ?? true)
	}

	// - MARK: Retry Waiting Upload Action

	func testRetryWaitingUploadActionEnabled() throws {
		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssert(userInfo["enableRetryWaitingUploadAction"] as? Bool ?? false)
	}

	func testRetryWaitingUploadActionDisabledForFolder() throws {
		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableRetryWaitingUploadAction"] as? Bool ?? true)
	}

	func testRetryWaitingUploadActionDisabledForUploadError() throws {
		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
		let item = FileProviderItem(metadata: metadata, domainIdentifier: .test, error: NSFileProviderError(.insufficientQuota)._nsError)
		let userInfo = try XCTUnwrap(item.userInfo)
		XCTAssertFalse(userInfo["enableRetryWaitingUploadAction"] as? Bool ?? true)
	}

	private func createLocallyCachedFileProviderItem(with statusCode: ItemStatus) throws -> FileProviderItem {
		let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)
		let localURL = tmpDir.appendingPathComponent("test.txt")
		try "Foo".write(to: localURL, atomically: true, encoding: .utf8)

		let cloudPath = CloudPath("/test")
		let metadata = ItemMetadata(id: 2, name: "test", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: statusCode, isPlaceholderItem: false)
		return FileProviderItem(metadata: metadata, domainIdentifier: .test, localURL: localURL)
	}
}
