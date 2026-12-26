//
//  WorkingSetObserverTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 25.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import XCTest
@testable import CryptomatorFileProvider

class WorkingSetObserverTests: XCTestCase {
	var observer: WorkingSetObserver!
	var notificatorMock: FileProviderNotificatorTypeMock!
	var database: DatabaseQueue!
	var uploadTaskManagerMock: UploadTaskManagerMock!
	let updatedMetadataIDs: [Int64] = [10, 11, 12]
	lazy var updatedItems: [FileProviderItem] = updatedMetadataIDs.map {
		FileProviderItem(metadata: ItemMetadata(id: $0, name: "\($0)", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isDownloading, isPlaceholderItem: false, tagData: Data("Tag".utf8)), domainIdentifier: .test)
	}

	override func setUpWithError() throws {
		notificatorMock = FileProviderNotificatorTypeMock()
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		uploadTaskManagerMock = UploadTaskManagerMock()
		observer = WorkingSetObserver(domainIdentifier: .test, database: database, notificator: notificatorMock, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: CloudTaskExecutorTestCase.CachedFileManagerMock())
	}

	func testStartObservationDeliversWorkingSetItemWithAllFields() throws {
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = { ids in ids.map { _ in nil } }
		let itemMetadata = ItemMetadata(id: 2, name: "Favorite.txt", type: .file, size: 42, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: Date(timeIntervalSince1970: 100), statusCode: .uploadError, isPlaceholderItem: true, isCandidateForCacheCleanup: true, favoriteRank: 7, tagData: Data("Tag".utf8), lastEnumeratedAt: Date(timeIntervalSince1970: 200), isGoneFromTheCloud: true)
		let workingSetUpdated = expectation(description: "Working set updated")
		notificatorMock.updateWorkingSetItemsClosure = { _ in
			workingSetUpdated.fulfill()
		}

		observer.startObservation()
		try database.write { db in
			try itemMetadata.insert(db)
		}
		wait(for: [workingSetUpdated], timeout: 120.0)

		let items = try XCTUnwrap(notificatorMock.updateWorkingSetItemsReceivedItems as? [FileProviderItem])
		XCTAssertEqual([itemMetadata], items.map(\.metadata))
	}

	func testDeletionRecordHidesSubtreeAndItsRemovalShowsItAgain() throws {
		uploadTaskManagerMock.getCorrespondingTaskRecordsIdsClosure = { ids in ids.map { _ in nil } }
		let folder = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let taggedChild = ItemMetadata(id: 3, name: "Tagged.txt", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, tagData: Data("Tag".utf8))
		let taggedChildIdentifier = NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)
		let shown = expectation(description: "Tagged child shown")
		let shownAgain = expectation(description: "Tagged child shown again")
		var updateCount = 0
		notificatorMock.updateWorkingSetItemsClosure = { items in
			guard items.map(\.itemIdentifier) == [taggedChildIdentifier] else {
				return
			}
			updateCount += 1
			(updateCount == 1 ? shown : shownAgain).fulfill()
		}
		let hidden = expectation(description: "Tagged child hidden")
		notificatorMock.removeItemsFromWorkingSetWithClosure = { identifiers in
			XCTAssertEqual([taggedChildIdentifier], identifiers)
			hidden.fulfill()
		}
		try database.write { db in
			try folder.insert(db)
			try taggedChild.insert(db)
		}
		observer.startObservation()
		wait(for: [shown], timeout: 120.0)

		let taskRecord = DeletionTaskRecord(correspondingItem: 2, cloudPath: CloudPath("/Folder"), parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, itemType: .folder)
		try database.write { db in
			try taskRecord.insert(db)
		}
		wait(for: [hidden], timeout: 120.0)
		try database.write { db in
			_ = try taskRecord.delete(db)
		}
		wait(for: [shownAgain], timeout: 120.0)
	}

	func testStaleSnapshotDoesNotShowHiddenItemAgain() throws {
		let folder = ItemMetadata(id: 2, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		let taggedChild = ItemMetadata(id: 3, name: "Tagged.txt", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, tagData: Data("Tag".utf8))
		try database.write { db in
			try folder.insert(db)
			try taggedChild.insert(db)
		}
		let snapshot = [FileProviderItem(metadata: taggedChild, domainIdentifier: .test)]
		observer.handleWorkingSetUpdate(items: snapshot)
		try database.write { db in
			try DeletionTaskRecord(correspondingItem: 2, cloudPath: CloudPath("/Folder"), parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, itemType: .folder).insert(db)
		}

		observer.handleWorkingSetUpdate(items: snapshot)

		XCTAssertEqual([NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 3)], notificatorMock.removeItemsFromWorkingSetWithReceivedIdentifiers)
		XCTAssert(try XCTUnwrap(notificatorMock.updateWorkingSetItemsReceivedItems).isEmpty)
	}

	func testStaleSnapshotDoesNotShowDeletedItemAgain() throws {
		let taggedItem = ItemMetadata(id: 2, name: "Tagged.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false, tagData: Data("Tag".utf8))
		try database.write { db in
			try taggedItem.insert(db)
		}
		let snapshot = [FileProviderItem(metadata: taggedItem, domainIdentifier: .test)]
		observer.handleWorkingSetUpdate(items: snapshot)
		try database.write { db in
			_ = try taggedItem.delete(db)
		}

		observer.handleWorkingSetUpdate(items: snapshot)

		XCTAssertEqual([NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: 2)], notificatorMock.removeItemsFromWorkingSetWithReceivedIdentifiers)
		XCTAssert(try XCTUnwrap(notificatorMock.updateWorkingSetItemsReceivedItems).isEmpty)
	}

	func testHandleNewWorkingSetUpdate() throws {
		try insertUpdatedItems()
		observer.handleWorkingSetUpdate(items: updatedItems)
		XCTAssertFalse(notificatorMock.removeItemsFromWorkingSetWithCalled)
		XCTAssertFalse(notificatorMock.removeItemFromWorkingSetWithCalled)

		XCTAssertEqual(1, notificatorMock.updateWorkingSetItemsCallsCount)
		let actualUpdatedItems = notificatorMock.updateWorkingSetItemsReceivedItems as? [FileProviderItem]
		let permissionProviderMock = PermissionProviderMock()
		withDependencies {
			$0.permissionProvider = permissionProviderMock
		} operation: {
			permissionProviderMock.getPermissionsForAtReturnValue = .allowsReading
			XCTAssertEqual(updatedItems.sorted(), actualUpdatedItems?.sorted())
		}
		XCTAssertEqual(1, notificatorMock.refreshWorkingSetCallsCount)
	}

	func testHandleWorkingSetUpdateRemoveItems() throws {
		try insertUpdatedItems()
		observer.handleWorkingSetUpdate(items: updatedItems)
		observer.handleWorkingSetUpdate(items: [])
		let actualRemovedItems = notificatorMock.removeItemsFromWorkingSetWithReceivedIdentifiers
		XCTAssertEqual(updatedItems.map { $0.itemIdentifier }.sorted(), actualRemovedItems?.sorted())
		XCTAssertEqual(2, notificatorMock.refreshWorkingSetCallsCount)
	}

	func testHandleWorkingSetUpdatePartiallyRemoveItems() throws {
		try insertUpdatedItems()
		observer.handleWorkingSetUpdate(items: updatedItems)
		let removedItem = updatedItems.removeLast()
		observer.handleWorkingSetUpdate(items: updatedItems)
		let actualRemovedItems = notificatorMock.removeItemsFromWorkingSetWithReceivedIdentifiers
		XCTAssertEqual([removedItem.itemIdentifier].sorted(), actualRemovedItems?.sorted())
		XCTAssertEqual(2, notificatorMock.refreshWorkingSetCallsCount)
	}

	private func insertUpdatedItems() throws {
		try database.write { db in
			for item in updatedItems {
				try item.metadata.insert(db)
			}
		}
	}
}
