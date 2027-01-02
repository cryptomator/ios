//
//  ReparentTaskExecutorTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 28.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import os
import XCTest
@testable import CryptomatorFileProvider

class ReparentTaskExecutorTests: CloudTaskExecutorTestCase {
	private nonisolated static let targetParentID: Int64 = 3
	private let targetParentID = ReparentTaskExecutorTests.targetParentID
	private let oldFolderID: Int64 = 4
	private let dependencyFactory = WorkflowDependencyFactory()

	override func setUp() async throws {
		try await super.setUp()
		try metadataManagerMock.cacheMetadata(ItemMetadata(id: targetParentID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
	}

	func testMoveFileInCloud() async throws {
		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Folder/Test.txt")
		let itemMetadata = ItemMetadata(id: 2, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: targetParentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		seed(reparentTask)
		let taskExecutor = createExecutor(provider: cloudProviderMock, moveLeftoverLock: nil)

		let item = try await taskExecutor.execute(task: reparentTask)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetParentID), item.parentItemIdentifier)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(cloudProviderMock.movedFiles[sourceCloudPath.path], targetCloudPath.path)
		assertFinished(reparentTask, returning: item)
	}

	func testMoveFolderInCloud() async throws {
		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Test")
		let itemMetadata = ItemMetadata(id: 2, name: "Test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: targetParentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		seed(reparentTask)
		let taskExecutor = createExecutor(provider: cloudProviderMock, moveLeftoverLock: nil)

		let item = try await taskExecutor.execute(task: reparentTask)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: targetParentID), item.parentItemIdentifier)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(cloudProviderMock.movedFolders[sourceCloudPath.path], targetCloudPath.path)
		assertFinished(reparentTask, returning: item)
	}

	func testMoveStillSucceedsWhenTheCachedFileLookupFails() async throws {
		let reparentTask = try createReparentTask(type: .file)
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = CloudTaskTestError.correctPassthrough

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertNil(item.localURL)
		assertFinished(reparentTask, returning: item)
	}

	func testRefusedMoveIsPutBackWhenTheCachedFileLookupFails() async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFile = { _, _ in
			throw CloudProviderError.itemAlreadyExists
		}
		let reparentTask = try createReparentTask(type: .file)
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = CloudTaskTestError.correctPassthrough

		let item = try await createExecutor(provider: provider, moveLeftoverLock: nil).execute(task: reparentTask)
		assertPutBackAtSource(item)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
	}

	/// The failed move of a folder above it can put the item back as well.
	func testMoveThatWasAlreadySettledDoesNothing() async throws {
		let reparentTask = try createReparentTask(type: .file, oldParentID: 4)
		_ = try reparentTaskManagerMock.restoreItem(afterFailedMove: reparentTask.taskRecord)
		_ = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[4]), cloudPath: CloudPath("/Old"))
		let provider = VaultProviderMock()

		let item = try await createExecutor(provider: provider, moveLeftoverLock: nil).execute(task: reparentTask)

		XCTAssertEqual(ItemPlace(parentID: 4, name: "Test"), item.metadata.place)
		XCTAssertEqual([], provider.calls)
		XCTAssertNotNil(deletionTaskManagerMock.deletionTasks[4])
	}

	func testMoveStartsFromTheNameThatTheItemGotMeanwhile() async throws {
		let reparentTask = try createReparentTask(type: .file)
		try metadataManagerMock.setCloudName(to: "Test (1)", forItemWithID: 2)
		let provider = VaultProviderMock()

		let item = try await createExecutor(provider: provider, moveLeftoverLock: nil).execute(task: reparentTask)

		XCTAssertEqual(["moveFile /Test (1) /Folder/Moved"], provider.calls)
		XCTAssertEqual(ItemPlace(parentID: targetParentID, name: "Moved"), item.metadata.place)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
	}

	func testMoveStillSucceedsWhenTheUploadRecordLookupFails() async throws {
		let reparentTask = try createReparentTask(type: .file)
		uploadTaskManagerMock.getTaskRecordForThrowableError = CloudTaskTestError.correctPassthrough
		let localURL = URL(fileURLWithPath: "/cached/Moved")
		cachedFileManagerMock.cachedLocalFileInfo[2] = LocalCachedFileInfo(lastModifiedDate: nil, correspondingItem: 2, localLastModifiedDate: Date(), localURL: localURL)

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertNil(item.error)
		XCTAssertEqual(localURL, item.localURL, "Dropped the cached file info it could read")
		assertFinished(reparentTask, returning: item)
	}

	func testMovedItemCarriesItsUploadErrorWhenTheCachedFileLookupFails() async throws {
		let reparentTask = try createReparentTask(type: .file)
		cachedFileManagerMock.getLocalCachedFileInfoForThrowableError = CloudTaskTestError.correctPassthrough
		let uploadError = NSFileProviderError(.serverUnreachable) as NSError
		uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: uploadError.code, uploadErrorDomain: uploadError.domain, uploadStartedAt: nil)

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(uploadError, item.error as NSError?)
		XCTAssertNil(item.localURL)
	}

	func testMovedItemCarriesItsRecordedUploadError() async throws {
		let reparentTask = try createReparentTask(type: .file)
		let uploadError = NSFileProviderError(.serverUnreachable) as NSError
		uploadTaskManagerMock.getTaskRecordForReturnValue = UploadTaskRecord(correspondingItem: 2, lastFailedUploadDate: Date(), uploadErrorCode: uploadError.code, uploadErrorDomain: uploadError.domain, uploadStartedAt: nil)

		let item = try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)
		XCTAssertEqual(uploadError, item.error as NSError?)
	}

	/// The cloud still holds the item in the folder that it was to leave.
	func testMoveWhoseItemIsGoneThrowsNoSuchItemAndRefusesTheWaitingDeletionOfItsFolder() async throws {
		let waitingDeletions = dependencyFactory.waitingDeletions
		let waitingDeletionID = waitingDeletions.add(ofItemWithID: 4)
		let reparentTask = try createReparentTask(type: .file, oldParentID: 4)
		reparentTaskManagerMock.reparentTasks[2] = nil
		metadataManagerMock.cachedMetadata[2] = nil
		reparentTaskManagerMock.writeFailureCount = 3

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: VaultProviderMock(), moveLeftoverLock: nil).execute(task: reparentTask)) { error in
			XCTAssertEqual(NSFileProviderError(.noSuchItem), error as? NSFileProviderError)
		}

		XCTAssert(waitingDeletions.remove(waitingDeletionID))
	}

	func testMoveFileFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.moveFileResponse = { _, _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let sourceCloudPath = CloudPath("/Test.txt")
		let targetCloudPath = CloudPath("/Folder/Test.txt")
		let itemMetadata = ItemMetadata(id: 2, name: "Test.txt", type: .file, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: targetParentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		seed(reparentTask)
		let taskExecutor = createExecutor(provider: errorCloudProviderMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: reparentTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
	}

	func testMoveFolderFailWithSameErrorAsProvider() async throws {
		let errorCloudProviderMock = CloudProviderErrorMock()
		errorCloudProviderMock.moveFolderResponse = { _, _ in
			throw CloudTaskTestError.correctPassthrough
		}

		let sourceCloudPath = CloudPath("/Test")
		let targetCloudPath = CloudPath("/Folder/Test")
		let itemMetadata = ItemMetadata(id: 2, name: "Test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		try metadataManagerMock.cacheMetadata(itemMetadata)

		let reparentTaskRecord = try ReparentTaskRecord(correspondingItem: XCTUnwrap(itemMetadata.id), sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: itemMetadata.parentID, newParentID: targetParentID)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath)
		seed(reparentTask)
		let taskExecutor = createExecutor(provider: errorCloudProviderMock, moveLeftoverLock: nil)
		await XCTAssertThrowsAsyncError(try await taskExecutor.execute(task: reparentTask)) { error in
			guard case CloudTaskTestError.correctPassthrough = error else {
				XCTFail("Threw the wrong error: \(error)")
				return
			}
		}
		XCTAssert(metadataManagerMock.removedMetadataID.isEmpty, "Unexpected removal of ItemMetadata")
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
	}

	// MARK: - Outcome

	func testMoveOfAnItemThatWasNeverCreatedSendsNothing() async throws {
		for isInterrupted in [false, true] {
			let cloud = CloudStub()
			let reparentTask = try createReparentTask(type: .file, isPlaceholderItem: true, isInterrupted: isInterrupted)

			let item = try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask)

			XCTAssertEqual([], cloud.requests)
			XCTAssertEqual(ItemPlace(parentID: targetParentID, name: "Moved"), item.metadata.place)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		}
	}

	func testMoveToANameHeldByAnotherItemGetsASuffixBeforeItsFirstRequest() async throws {
		let cloud = createCloud(holding: ["/Test"])
		metadataManagerMock.store(Self.makeItemThatHoldsTheTargetName())
		let reparentTask = try createReparentTask(type: .file)

		let item = try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask)

		assertHasSuffix(item)
		XCTAssertEqual(["move /Test /Folder/\(item.metadata.name)"], cloud.requests)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
	}

	func testMoveRefusedForATakenNameIsTriedOnceMoreWithASuffix() async throws {
		for isSuffixTaken in [false, true] {
			let cloud = createCloud(holding: ["/Test"])
			cloud.onRequest { request in
				if request.hasPrefix("move"), isSuffixTaken || request.hasSuffix("Moved") {
					throw CloudProviderError.itemAlreadyExists
				}
			}
			let reparentTask = try createReparentTask(type: .file)

			let item = try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask)

			let requests = cloud.requests
			XCTAssertEqual(["move /Test /Folder/Moved", "fetch /Test"], Array(requests.prefix(2)))
			if isSuffixTaken {
				XCTAssertEqual(4, requests.count)
				XCTAssertEqual("fetch /Test", requests.last)
				assertPutBackAtSource(item)
			} else {
				assertHasSuffix(item)
				XCTAssertEqual(["move /Test /Folder/\(item.metadata.name)"], Array(requests.dropFirst(2)))
			}
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		}
	}

	func testMoveThatLandedWithoutASuccessfulAnswerIsFinished() async throws {
		for (type, error) in [(CloudItemType.file, CloudProviderError.noInternetConnection), (.file, CloudProviderError.itemAlreadyExists), (.folder, CloudProviderError.noInternetConnection)] {
			let cloud = createCloud(holding: ["/Folder/Moved"], type: type)
			let provider = VaultProviderMock()
			provider.responses.fetchItemMetadata = { try await cloud.provider.fetchItemMetadata(at: $0) }
			provider.responses.moveFile = { _, _ in throw error }
			provider.responses.moveFolder = { _, _, onCommit in
				try await onCommit(VaultProviderMock.receipt())
				throw error
			}
			let reparentTask = try createReparentTask(type: type)
			let deletionTask = try deletionTaskManagerMock.createTask(for: reparentTask.itemMetadata, cloudPath: CloudPath("/Folder/Moved"))
			let cancelledDeletions = OSAllocatedUnfairLock(initialState: [[DeletionTaskRecord]]())
			let taskExecutor = createExecutor(provider: provider, moveLeftoverLock: type == .folder ? createMoveLeftoverLockGeneration(provider: provider) : nil) { taskRecords in
				cancelledDeletions.withLock { $0.append(taskRecords) }
			}

			let item = try await taskExecutor.execute(task: reparentTask)

			XCTAssertEqual(type == .folder ? ["fetch /Folder/Moved"] : ["fetch /Test", "fetch /Folder/Moved"], cloud.requests)
			XCTAssertEqual(ItemPlace(parentID: targetParentID, name: "Moved"), item.metadata.place)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
			XCTAssertEqual([[deletionTask.taskRecord]], cancelledDeletions.withLock { $0 }, "The item at the target can be another one")
			XCTAssertNil(deletionTaskManagerMock.deletionTasks[2])
		}
	}

	/// S3 copies the objects of a folder one by one, so the folder can be there without the files that hold its name and refer to its contents.
	func testFolderMoveWhoseTargetCanBeIncompleteIsPutBack() async throws {
		for cleanupError in [nil, CloudProviderError.noInternetConnection] {
			moveLeftoverLockManagerMock.clearEntries()
			let cloud = createCloud(holding: ["/Test", "/Folder/Moved"], type: .folder)
			let provider = VaultProviderMock()
			provider.responses.fetchItemMetadata = { try await cloud.provider.fetchItemMetadata(at: $0) }
			provider.responses.moveFolder = { _, _, onCommit in
				try await onCommit(VaultProviderMock.receipt())
				throw CloudProviderError.noInternetConnection
			}
			provider.responses.cleanupMoveSource = { _ in
				if let cleanupError = cleanupError {
					throw cleanupError
				}
				return .unresolved
			}
			let reparentTask = try createReparentTask(type: .folder)
			_ = try deletionTaskManagerMock.createTask(for: reparentTask.itemMetadata, cloudPath: CloudPath("/Folder/Moved"))

			await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)) { error in
				XCTAssertEqual(.noInternetConnection, error as? CloudProviderError)
			}

			XCTAssertNil(deletionTaskManagerMock.deletionTasks[2], "The move can have landed")

			XCTAssertEqual("Test", metadataManagerMock.cachedMetadata[2]?.name)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		}
	}

	func testFailedMoveIsPutBackUnlessOnlyItsOwnItemIsAtTheTarget() async throws {
		for paths in [["/Test"], ["/Test", "/Folder/Moved"], []] {
			try await assertFailedMoveIsPutBack(with: createCloud(holding: paths), cancellingDeletion: paths.isEmpty)
		}
		let cloudWithFolder = createCloud(holding: ["/Folder/Moved"], type: .folder)
		try await assertFailedMoveIsPutBack(with: cloudWithFolder, cancellingDeletion: true)
		let cloudWithOtherFile = createCloud(holding: ["/Folder/Moved"])
		try await assertFailedMoveIsPutBack(with: cloudWithOtherFile, size: 1, cancellingDeletion: true)
		let unreachableCloud = createCloud(holding: ["/Folder/Moved"])
		unreachableCloud.onRequest { _ in throw CloudProviderError.noInternetConnection }
		try await assertFailedMoveIsPutBack(with: unreachableCloud, cancellingDeletion: true)
	}

	/// Another item can be listed under the name while the move runs.
	func testFailedMoveIsPutBackWhenAnotherItemHoldsTheNameOfTheTarget() async throws {
		let cloud = createCloud(holding: ["/Folder/Moved"])
		let metadataManagerMock = try XCTUnwrap(metadataManagerMock)
		cloud.onRequest { request in
			if request == "fetch /Folder/Moved" {
				metadataManagerMock.store(Self.makeItemThatHoldsTheTargetName())
			}
		}
		try await assertFailedMoveIsPutBack(with: cloud, cancellingDeletion: true)
	}

	/// - Parameter isDeletionCancelled: Whether nothing shows the item at its source, so that its deletion could hit another one there.
	private func assertFailedMoveIsPutBack(with cloud: CloudStub, size: Int? = nil, cancellingDeletion isDeletionCancelled: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
		cloud.provider.moveFileResponse = { _, _ in throw CloudTaskTestError.correctPassthrough }
		let reparentTask = try createReparentTask(type: .file, size: size)
		_ = try deletionTaskManagerMock.createTask(for: reparentTask.itemMetadata, cloudPath: CloudPath("/Folder/Moved"))

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask), file: file, line: line) { error in
			XCTAssertEqual(.correctPassthrough, error as? CloudTaskTestError, file: file, line: line)
		}

		XCTAssertEqual(isDeletionCancelled, deletionTaskManagerMock.deletionTasks[2] == nil, file: file, line: line)

		XCTAssertEqual(ItemPlace(parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Test"), metadataManagerMock.cachedMetadata[2]?.place, file: file, line: line)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2], file: file, line: line)
	}

	func testMoveIntoAFolderThatIsStillBelowTheItemInTheCloudIsRefused() async throws {
		let cloud = createCloud(holding: ["/Test"], type: .folder)
		let reparentTask = try createReparentTask(type: .folder)
		reparentTaskManagerMock.reparentTasks[targetParentID] = ReparentTaskRecord(correspondingItem: targetParentID, sourceCloudPath: CloudPath("/Test/Folder"), targetCloudPath: CloudPath("/Folder"), oldParentID: 2, newParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue)

		let item = try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask)

		assertPutBackAtSource(item)
		XCTAssertEqual([], cloud.requests)
	}

	func testMoveWhosePlacesCannotBeReadIsPutBack() async throws {
		for error in [FileProviderAdapterError.itemNotFound as Error, CloudTaskTestError.correctPassthrough] {
			let cloud = createCloud(holding: ["/Test"])
			let reparentTask = try createReparentTask(type: .file)
			metadataManagerMock.getCloudPositionThrowableError = error

			await XCTAssertThrowsAsyncError(try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask))

			XCTAssertEqual("Test", metadataManagerMock.cachedMetadata[2]?.name)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
			XCTAssertEqual([], cloud.requests)
		}
	}

	func testMoveWhoseEndCannotBeWrittenKeepsItsRecord() async throws {
		for isMoved in [true, false] {
			let cloud = createCloud(holding: ["/Test"])
			if !isMoved {
				cloud.provider.moveFileResponse = { _, _ in throw CloudProviderError.invalidPath }
			}
			let reparentTask = try createReparentTask(type: .file)
			reparentTaskManagerMock.writeFailureCount = 4

			await XCTAssertThrowsAsyncError(try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask))

			XCTAssertEqual(reparentTask.taskRecord, reparentTaskManagerMock.reparentTasks[2])
			XCTAssertEqual(ItemPlace(parentID: targetParentID, name: "Moved"), metadataManagerMock.cachedMetadata[2]?.place)
		}
	}

	func testMoveWhoseEndIsWrittenOnlyAtTheLastTryIsSettled() async throws {
		for isMoved in [true, false] {
			let cloud = createCloud(holding: ["/Test"])
			if !isMoved {
				cloud.provider.moveFileResponse = { _, _ in throw CloudProviderError.invalidPath }
			}
			let reparentTask = try createReparentTask(type: .file)
			reparentTaskManagerMock.writeFailureCount = 3

			let item = try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask)

			XCTAssertEqual(isMoved ? "/Folder/Moved" : "/Test", try getPath(of: item))
			XCTAssertEqual(isMoved ? ["move /Test /Folder/Moved"] : [], cloud.requests)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		}
	}

	func testPutBackReportsTheCancelledDeletionOfItsFolder() async throws {
		let cloud = createCloud(holding: ["/Old/Test"])
		cloud.provider.moveFileResponse = { _, _ in throw CloudProviderError.noInternetConnection }
		let reparentTask = try createReparentTask(type: .file, oldParentID: 4)
		let deletionTask = try deletionTaskManagerMock.createTask(for: XCTUnwrap(metadataManagerMock.cachedMetadata[4]), cloudPath: CloudPath("/Old"))
		let cancelledDeletions = OSAllocatedUnfairLock(initialState: [[DeletionTaskRecord]]())

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil) { taskRecords in
			cancelledDeletions.withLock { $0.append(taskRecords) }
		}.execute(task: reparentTask))

		XCTAssertEqual([[deletionTask.taskRecord]], cancelledDeletions.withLock { $0 })
	}

	// MARK: - Interrupted Move

	func testInterruptedMoveIsSentOnlyIfTheItemIsStillAtItsSource() async throws {
		for (paths, isNumbered, movedTo) in [
			(["/Test"], true, "/Folder/Moved"),
			(["/Test"], false, "/Test"),
			(["/Folder/Moved"], true, "/Folder/Moved"),
			(["/Folder/Moved"], false, "/Folder/Moved"),
			(["/Test", "/Folder/Moved"], true, "/Test"),
			([], true, "/Test")
		] {
			let cloud = createCloud(holding: paths)
			let reparentTask = try createReparentTask(type: .file, admissionOrder: isNumbered ? 1 : nil, isInterrupted: true)

			let item = try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask)

			let message = "\(paths), \(isNumbered)"
			let isSent = paths == ["/Test"] && isNumbered
			XCTAssertEqual(["fetch /Test", "fetch /Folder/Moved"] + (isSent ? ["move /Test /Folder/Moved"] : []), cloud.requests, message)
			XCTAssertEqual(movedTo, try getPath(of: item), message)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2], message)
		}
	}

	private enum LookupFailure: CaseIterable {
		case cloud, record, position
	}

	func testInterruptedMoveIsPutBackWhenItsPlacesCannotBeLookedUp() async throws {
		for failure in LookupFailure.allCases {
			let cloud = createCloud(holding: ["/Test"])
			let reparentTask = try createReparentTask(type: .file, isInterrupted: true)
			_ = try deletionTaskManagerMock.createTask(for: reparentTask.itemMetadata, cloudPath: CloudPath("/Folder/Moved"))
			switch failure {
			case .cloud:
				cloud.onRequest { _ in throw CloudTaskTestError.correctPassthrough }
			case .record:
				reparentTaskManagerMock.getTaskRecordThrowableError = CloudTaskTestError.correctPassthrough
			case .position:
				metadataManagerMock.getCloudPositionThrowableError = CloudTaskTestError.correctPassthrough
			}

			await XCTAssertThrowsAsyncError(try await createExecutor(provider: cloud.provider, moveLeftoverLock: nil).execute(task: reparentTask)) { error in
				XCTAssertEqual(.correctPassthrough, error as? CloudTaskTestError, "\(failure)")
			}

			XCTAssertEqual("Test", metadataManagerMock.cachedMetadata[2]?.name)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
			XCTAssertNil(deletionTaskManagerMock.deletionTasks[2], "\(failure): The move can have landed")
			reparentTaskManagerMock.getTaskRecordThrowableError = nil
			metadataManagerMock.getCloudPositionThrowableError = nil
		}
	}

	/// Another folder can then be where the folder was. The order of the records doesn't tell which move ran first, because a move can be recorded long after it was requested.
	func testInterruptedMoveIsNotSentThroughAFolderThatCanBeAtItsTargetAlready() async throws {
		let rootID = NSFileProviderItemIdentifier.rootContainerDatabaseValue
		metadataManagerMock.store(ItemMetadata(id: rootID, name: "Home", type: .folder, size: nil, parentID: rootID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false))
		for folderID in [oldFolderID, targetParentID] {
			for admissionOrder in [Int64(1), 3] {
				for (isAtTarget, isWaiting, isSent) in [(true, false, false), (false, false, true), (true, true, true)] {
					let cloud = createCloud(holding: ["/Old/Test"] + (isAtTarget ? ["/Renamed"] : []))
					let reparentTask = try createReparentTask(type: .file, oldParentID: oldFolderID, admissionOrder: 2, isInterrupted: true)
					let folder = try XCTUnwrap(metadataManagerMock.cachedMetadata[folderID])
					let folderRecord = ReparentTaskRecord(correspondingItem: folderID, sourceCloudPath: CloudPath("/\(folder.name)"), targetCloudPath: CloudPath("/Renamed"), oldParentID: folder.parentID, newParentID: folder.parentID, admissionOrder: admissionOrder)
					reparentTaskManagerMock.reparentTasks = [2: reparentTask.taskRecord, folderID: folderRecord]
					let taskExecutor = createExecutor(provider: cloud.provider, moveLeftoverLock: nil)
					if isWaiting {
						// Registered after the executor's move, so it waits for that one.
						_ = createDependency(forMoveOfItemWithID: folderID, in: [])
					}

					let item = try await taskExecutor.execute(task: reparentTask)

					let message = "folder \(folderID), admission \(admissionOrder), at its target: \(isAtTarget), waiting: \(isWaiting)"
					XCTAssertEqual(["fetch /Old/Test", "fetch /Folder/Moved"] + (isWaiting ? [] : ["fetch /Renamed"]) + (isSent ? ["move /Old/Test /Folder/Moved"] : []), cloud.requests, message)
					XCTAssertEqual(isSent ? "Moved" : "Test", item.metadata.name, message)
				}
			}
		}
	}

	/// The cleanup removes what a folder move that landed left at its source.
	func testInterruptedFolderMoveIsLookedUpAfterTheCleanup() async throws {
		for isResolved in [true, false] {
			let cloud = createCloud(holding: ["/Test", "/Folder/Moved"], type: .folder)
			let provider = VaultProviderMock()
			provider.responses.fetchItemMetadata = { try await cloud.provider.fetchItemMetadata(at: $0) }
			provider.responses.cleanupMoveSource = { _ in
				guard isResolved else {
					return .unresolved
				}
				cloud[CloudPath("/Test")] = nil
				return .resolved
			}
			moveLeftoverLockManagerMock.clearEntries()
			moveLeftoverLockManagerMock.seedEntry()
			let reparentTask = try createReparentTask(type: .folder, isInterrupted: true)
			let child = ItemMetadata(id: 5, name: "Child", type: .file, size: nil, parentID: 2, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			metadataManagerMock.store(child)
			_ = try deletionTaskManagerMock.createTask(for: child, cloudPath: CloudPath("/Folder/Moved/Child"))

			let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)

			XCTAssertEqual(isResolved ? "/Folder/Moved" : "/Test", try getPath(of: item))
			XCTAssertEqual(["cleanupMoveSource"], provider.calls)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
			XCTAssertNil(deletionTaskManagerMock.deletionTasks[5], "The folder in the cloud can be another one")
		}
	}

	func testInterruptedFolderMoveIsSentThroughTheLockOnceTheCleanupIsDone() async throws {
		let cloud = createCloud(holding: ["/Test"], type: .folder)
		let provider = VaultProviderMock()
		provider.responses.fetchItemMetadata = { try await cloud.provider.fetchItemMetadata(at: $0) }
		moveLeftoverLockManagerMock.seedEntry()
		let reparentTask = try createReparentTask(type: .folder, isInterrupted: true)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)

		XCTAssertEqual("/Folder/Moved", try getPath(of: item))
		XCTAssertEqual(["cleanupMoveSource", "moveFolder /Test /Folder/Moved"], provider.calls)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	// MARK: - Move Leftover Lock

	func testFileMoveNeverTouchesTheLock() async throws {
		let provider = VaultProviderMock()
		let reparentTask = try createReparentTask(type: .file)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(["moveFile /Test /Folder/Moved"], provider.calls)
		XCTAssert(moveLeftoverLockManagerMock.calls.isEmpty)
	}

	func testCleanFolderMoveRemovesItsEntry() async throws {
		let provider = VaultProviderMock()
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(["addEntry", "removeEntry"], moveLeftoverLockManagerMock.calls)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	func testCleanFolderMoveKeepsEntryWhoseRemovalFailedAndSchedulesCleanup() async throws {
		let provider = VaultProviderMock()
		let cleanupScheduled = XCTestExpectation(description: "Cleanup scheduled")
		provider.responses.cleanupMoveSource = { _ in
			cleanupScheduled.fulfill()
			return .unresolved
		}
		moveLeftoverLockManagerMock.failRemoveEntry(with: CloudTaskTestError.correctPassthrough)
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
		await fulfillment(of: [cleanupScheduled], timeout: 120.0)
	}

	func testFileMoveWithSourceRemainingFinalizes() async throws {
		try await assertMoveWithSourceRemainingFinalizesWithoutLock(type: .file, bound: true)
	}

	func testUnboundFolderMoveWithSourceRemainingFinalizes() async throws {
		try await assertMoveWithSourceRemainingFinalizesWithoutLock(type: .folder, bound: false)
	}

	func testFolderMoveRefusedBeforeCommitPutsItemBack() async throws {
		try await assertFolderMoveRefusedBeforeCommitPutsItemBack(with: .itemAlreadyExists)
	}

	func testFolderMoveIntoAliasRefusedBeforeCommitPutsItemBack() async throws {
		try await assertFolderMoveRefusedBeforeCommitPutsItemBack(with: .invalidPath)
	}

	func testMoveIntoAFolderFoundLostMeanwhilePutsItemBack() async throws {
		for (type, bound) in [(CloudItemType.file, false), (.folder, false), (.folder, true)] {
			let provider = VaultProviderMock()
			let targetParent = ItemMetadata(id: targetParentID, name: "Folder", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			metadataManagerMock.cachedMetadata[targetParentID] = targetParent
			let reparentTask = try createReparentTask(type: type)
			let taskExecutor = createExecutor(provider: provider, moveLeftoverLock: bound ? createMoveLeftoverLockGeneration(provider: provider) : nil)
			targetParent.isGoneFromTheCloud = true

			let item = try await taskExecutor.execute(task: reparentTask)

			assertPutBackAtSource(item)
			XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
			XCTAssertEqual([], provider.calls)
		}
	}

	func testFolderMoveTakenAfterCommitPutsItemBackAndKeepsEntry() async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.itemAlreadyExists
		}
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let reparentTask = try createReparentTask(type: .folder)
		let moveLeftoverLock = createMoveLeftoverLockGeneration(provider: provider)

		await XCTAssertThrowsAsyncError(try await createExecutor(provider: provider, moveLeftoverLock: moveLeftoverLock).execute(task: reparentTask)) { error in
			XCTAssertEqual(.itemAlreadyExists, error as? CloudProviderError)
		}
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		XCTAssertEqual(ItemPlace(parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, name: "Test"), reparentTask.itemMetadata.place)
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	func testFolderMoveRefusedAtExecutionPutsItemBack() async throws {
		let provider = VaultProviderMock()
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		moveLeftoverLockManagerMock.seedEntry()
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		assertPutBackAtSource(item)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2])
		XCTAssertEqual(["cleanupMoveSource"], provider.calls)
	}

	func testCommittedConnectionLossReachesErrorMapperUnwrapped() async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, onCommit in
			try await onCommit(VaultProviderMock.receipt())
			throw CloudProviderError.noInternetConnection
		}
		provider.responses.cleanupMoveSource = { _ in .unresolved }
		let reparentTask = try createReparentTask(type: .folder)
		let workflowFactory = WorkflowFactory(provider: provider, uploadTaskManager: uploadTaskManagerMock, cachedFileManager: cachedFileManagerMock, itemMetadataManager: metadataManagerMock, reparentTaskManager: reparentTaskManagerMock, deletionTaskManager: deletionTaskManagerMock, downloadTaskManager: downloadTaskManagerMock, maxParallelUploads: 1, maxParallelDownloads: 1, domainIdentifier: .test, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider))

		await XCTAssertThrowsAsyncError(try await WorkflowScheduler().schedule(workflowFactory.createWorkflow(for: reparentTask))) { error in
			XCTAssertEqual(NSFileProviderErrorDomain, (error as NSError).domain)
			XCTAssertEqual(NSFileProviderError.serverUnreachable.rawValue, (error as NSError).code)
		}
		XCTAssertEqual(1, moveLeftoverLockManagerMock.storedOperationIDs.count)
	}

	private func assertFolderMoveRefusedBeforeCommitPutsItemBack(with refusal: CloudProviderError, file: StaticString = #filePath, line: UInt = #line) async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFolder = { _, _, _ in
			throw refusal
		}
		provider.responses.fetchItemMetadata = { cloudPath in
			CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .folder, lastModifiedDate: nil, size: nil)
		}
		let reparentTask = try createReparentTask(type: .folder)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: createMoveLeftoverLockGeneration(provider: provider)).execute(task: reparentTask)
		assertPutBackAtSource(item, file: file, line: line)
		XCTAssertEqual(refusal == .itemAlreadyExists ? 2 : 1, provider.calls.count, file: file, line: line)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[2], file: file, line: line)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty, file: file, line: line)
	}

	private func assertPutBackAtSource(_ item: FileProviderItem, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode, file: file, line: line)
		XCTAssertEqual("Test", item.metadata.name, file: file, line: line)
		XCTAssertEqual(NSFileProviderItemIdentifier.rootContainerDatabaseValue, item.metadata.parentID, file: file, line: line)
	}

	private func assertMoveWithSourceRemainingFinalizesWithoutLock(type: CloudItemType, bound: Bool) async throws {
		let provider = VaultProviderMock()
		provider.responses.moveFile = { _, _ in
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		provider.responses.moveFolder = { _, _, _ in
			throw CloudProviderError.moveCompletedWithSourceRemaining
		}
		let reparentTask = try createReparentTask(type: type)

		let item = try await createExecutor(provider: provider, moveLeftoverLock: bound ? createMoveLeftoverLockGeneration(provider: provider) : nil).execute(task: reparentTask)
		XCTAssertEqual(ItemStatus.isUploaded, item.metadata.statusCode)
		assertFinished(reparentTask, returning: item)
		XCTAssert(moveLeftoverLockManagerMock.storedOperationIDs.isEmpty)
	}

	/// Asserts against the row `finishMove` returned, not against the task's captured metadata.
	private func assertFinished(_ reparentTask: ReparentTask, returning item: FileProviderItem, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual([reparentTask.taskRecord], reparentTaskManagerMock.finishMoveReceivedInvocations, file: file, line: line)
		XCTAssertNil(reparentTaskManagerMock.reparentTasks[reparentTask.taskRecord.correspondingItem], file: file, line: line)
		XCTAssert(item.metadata === reparentTaskManagerMock.associatedItemMetadata[reparentTask.taskRecord.correspondingItem], "Returned an item that isn't built from the finished row", file: file, line: line)
		XCTAssertEqual(reparentTask.taskRecord.targetCloudPath.lastPathComponent, item.metadata.name, file: file, line: line)
		XCTAssertEqual(reparentTask.taskRecord.newParentID, item.metadata.parentID, file: file, line: line)
	}

	private func seed(_ reparentTask: ReparentTask) {
		reparentTaskManagerMock.reparentTasks[reparentTask.taskRecord.correspondingItem] = reparentTask.taskRecord
		reparentTaskManagerMock.associatedItemMetadata[reparentTask.taskRecord.correspondingItem] = reparentTask.itemMetadata
	}

	/// The item 2 moves from "Test" in the old parent to "Moved" in "Folder".
	private func createReparentTask(type: CloudItemType, size: Int? = nil, oldParentID: Int64 = NSFileProviderItemIdentifier.rootContainerDatabaseValue, isPlaceholderItem: Bool = false, admissionOrder: Int64? = 1, isInterrupted: Bool = false) throws -> ReparentTask {
		if oldParentID != NSFileProviderItemIdentifier.rootContainerDatabaseValue {
			metadataManagerMock.cachedMetadata[oldParentID] = ItemMetadata(id: oldParentID, name: "Old", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
		}
		let sourceCloudPath = try metadataManagerMock.getCloudPath(for: oldParentID).appendingPathComponent("Test")
		let targetCloudPath = CloudPath("/Folder/Moved")
		let itemMetadata = ItemMetadata(id: 2, name: "Moved", type: type, size: size, parentID: targetParentID, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: isPlaceholderItem)
		metadataManagerMock.store(itemMetadata)
		let reparentTaskRecord = ReparentTaskRecord(correspondingItem: 2, sourceCloudPath: sourceCloudPath, targetCloudPath: targetCloudPath, oldParentID: oldParentID, newParentID: targetParentID, admissionOrder: admissionOrder)
		let reparentTask = ReparentTask(taskRecord: reparentTaskRecord, itemMetadata: itemMetadata, cloudPath: sourceCloudPath, isInterrupted: isInterrupted)
		seed(reparentTask)
		return reparentTask
	}

	/// Each file has the size 0.
	private func createCloud(holding paths: [String], type: CloudItemType = .file) -> CloudStub {
		let cloud = CloudStub()
		for path in paths {
			cloud[CloudPath(path)] = CloudStub.File(itemType: type)
		}
		cloud.provider.moveFileResponse = { [unowned cloud] sourceCloudPath, targetCloudPath in
			try await cloud.receive("move \(sourceCloudPath.path) \(targetCloudPath.path)")
		}
		return cloud
	}

	private nonisolated static func makeItemThatHoldsTheTargetName() -> ItemMetadata {
		return ItemMetadata(id: 5, name: "Moved", type: .file, size: nil, parentID: targetParentID, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
	}

	private func assertHasSuffix(_ item: FileProviderItem, file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertEqual(targetParentID, item.metadata.parentID, file: file, line: line)
		XCTAssertNotNil(item.metadata.name.wholeMatch(of: /Moved \([0-9A-F]{5}\)/), item.metadata.name, file: file, line: line)
	}

	private func getPath(of item: FileProviderItem) throws -> String {
		return try metadataManagerMock.getCloudPath(for: item.metadata.parentID).appendingPathComponent(item.metadata.name).path
	}

	private func createDependency(forMoveOfItemWithID id: Int64, in folderIDs: Set<Int64>, changeKind: ItemChange.Kind = .move) -> WorkflowDependency {
		return dependencyFactory.createDependencies(for: LockScope(itemID: id, itemPlaces: [], folderIDs: folderIDs), lockType: .write, changeKind: changeKind)
	}

	private func createExecutor(provider: CloudProvider, moveLeftoverLock: MoveLeftoverLockGeneration?, onDeletionsCancelled: (@Sendable ([DeletionTaskRecord]) -> Void)? = nil) -> ReparentTaskExecutor {
		return ReparentTaskExecutor(domainIdentifier: .test, provider: provider, reparentTaskManager: reparentTaskManagerMock, itemMetadataManager: metadataManagerMock, cachedFileManager: cachedFileManagerMock, uploadTaskManager: uploadTaskManagerMock, moveLeftoverLock: moveLeftoverLock, dependency: createDependency(forMoveOfItemWithID: 2, in: [1, targetParentID, oldFolderID]), onDeletionsCancelled: onDeletionsCancelled)
	}
}
