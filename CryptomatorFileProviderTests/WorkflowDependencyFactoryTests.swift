//
//  WorkflowDependencyFactoryTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 30.03.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

@MainActor
class WorkflowDependencyFactoryTests: XCTestCase {
	var factory: WorkflowDependencyFactory!
	private let folder = LockScope(itemID: 2, itemPlaces: [ItemPlace(parentID: 1, name: "a")], folderIDs: [1])
	private let file = LockScope(itemID: 3, itemPlaces: [ItemPlace(parentID: 2, name: "b")], folderIDs: [2, 1])

	override func setUp() async throws {
		try await super.setUp()
		factory = WorkflowDependencyFactory()
	}

	func testSingleDependency() async throws {
		let foo = factory.createDependencies(for: file, lockType: .write)

		try await foo.awaitPreconditions()

		XCTAssertEqual([LockRegistration(3, .write), LockRegistration("b", in: 2, .write), LockRegistration(2, .read), LockRegistration(1, .read)], foo.registrations)

		foo.notifyDependents()

		// once notified, the workflow no longer blocks a new writer on its item
		let bar = factory.createDependencies(for: file, lockType: .write)
		try await bar.awaitPreconditions()
	}

	func testLogLinesTieAWaitingWorkflowToTheOneItWaitsFor() async throws {
		let itemMetadata = ItemMetadata(id: 42, name: "Secret", type: .file, size: nil, parentID: 1, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
		let task = DownloadTask(taskRecord: DownloadTaskRecord(correspondingItem: 42, localURL: URL(fileURLWithPath: "/Secret")), itemMetadata: itemMetadata, cloudPath: CloudPath("/Secret"), onURLSessionTaskCreation: nil)
		let writeDependency = factory.createDependencies(for: LockScope(itemID: 42, itemPlaces: [itemMetadata.place], folderIDs: [1]), lockType: .write)
		let readDependency = factory.createDependencies(for: LockScope(itemID: 42, itemPlaces: [itemMetadata.place], folderIDs: [1]), lockType: .read)

		let logger = try await CapturingLogger.capture {
			for dependency in [writeDependency, readDependency] {
				let middleware = WorkflowDependencyMiddleware<Void>(dependency: dependency)
				middleware.setNext(WorkflowMiddlewareMock<Void> { _ in }.eraseToAnyWorkflowMiddleware())
				try await middleware.execute(task: task)
			}
		}

		let (first, second) = (writeDependency.lockNumber, readDependency.lockNumber)
		let expectedMessages = [
			"Lock \(first) (write, DownloadTask, item 42) waits for nothing",
			"Lock \(first) acquired",
			"Lock \(first) released",
			"Lock \(second) (read, DownloadTask, item 42) waits for \(first)",
			"Lock \(second) acquired",
			"Lock \(second) released"
		]
		XCTAssertEqual(expectedMessages, logger.messages.filter { $0.hasPrefix("Lock ") })
	}

	// MARK: Write / Write

	func testWriteTaskDependentsOnExistingWriteTask() async throws {
		let firstWriteTask = factory.createDependencies(for: file, lockType: .write)
		let secondWriteTask = factory.createDependencies(for: folder, lockType: .write)
		// check if first tasks starts immediately (but isn't completed yet, blocking the second task)
		try await firstWriteTask.awaitPreconditions()
		await assertStaysBlocked { try await secondWriteTask.awaitPreconditions() }

		// when the first task completes, check if the dependent second task starts
		firstWriteTask.notifyDependents()
		try await secondWriteTask.awaitPreconditions()
		secondWriteTask.notifyDependents()

		XCTAssertEqual([LockRegistration(3, .write), LockRegistration("b", in: 2, .write), LockRegistration(2, .read), LockRegistration(1, .read)], firstWriteTask.registrations)
		XCTAssertEqual([LockRegistration(2, .write), LockRegistration("a", in: 1, .write), LockRegistration(1, .read)], secondWriteTask.registrations)
	}

	// MARK: Read / Read

	func testParallelReadTasks() async throws {
		let firstReadTask = factory.createDependencies(for: file, lockType: .read)
		let secondReadTask = factory.createDependencies(for: folder, lockType: .read)
		let writeTask = factory.createDependencies(for: folder, lockType: .write)
		// check if both read tasks start immediately (but aren't completed yet, blocking the write task)
		try await firstReadTask.awaitPreconditions()
		try await secondReadTask.awaitPreconditions()
		await assertStaysBlocked { try await writeTask.awaitPreconditions() }

		// when the first read task completes, the second one still blocks the write task
		firstReadTask.notifyDependents()
		await assertStaysBlocked { try await writeTask.awaitPreconditions() }

		// when the second read task completes, the write task starts
		secondReadTask.notifyDependents()
		try await writeTask.awaitPreconditions()

		XCTAssertEqual([LockRegistration(3, .read), LockRegistration("b", in: 2, .read), LockRegistration(2, .read), LockRegistration(1, .read)], firstReadTask.registrations)
		XCTAssertEqual([LockRegistration(2, .read), LockRegistration("a", in: 1, .read), LockRegistration(1, .read)], secondReadTask.registrations)
		XCTAssertEqual([LockRegistration(2, .write), LockRegistration("a", in: 1, .write), LockRegistration(1, .read)], writeTask.registrations)
	}

	// MARK: Read / Write

	func testWriteTaskDependentOnExistingReadTask() async throws {
		let dependenciesForReadTask = factory.createDependencies(for: file, lockType: .read)
		let dependenciesForWriteTask = factory.createDependencies(for: folder, lockType: .write)
		// check if read tasks starts immediately (but isn't completed yet, blocking the write task)
		try await dependenciesForReadTask.awaitPreconditions()
		await assertStaysBlocked { try await dependenciesForWriteTask.awaitPreconditions() }

		// when the read task completes, check if the dependent write task starts
		dependenciesForReadTask.notifyDependents()
		try await dependenciesForWriteTask.awaitPreconditions()
		dependenciesForWriteTask.notifyDependents()

		XCTAssertEqual([LockRegistration(3, .read), LockRegistration("b", in: 2, .read), LockRegistration(2, .read), LockRegistration(1, .read)], dependenciesForReadTask.registrations)
		XCTAssertEqual([LockRegistration(2, .write), LockRegistration("a", in: 1, .write), LockRegistration(1, .read)], dependenciesForWriteTask.registrations)
	}

	// MARK: Write / Read

	func testReadTaskDependentOnExistingWriteTask() async throws {
		let dependenciesForWriteTask = factory.createDependencies(for: folder, lockType: .write)
		let dependenciesForReadTask = factory.createDependencies(for: file, lockType: .read)
		// check if write tasks starts immediately (but isn't completed yet, blocking the read task)
		try await dependenciesForWriteTask.awaitPreconditions()
		await assertStaysBlocked { try await dependenciesForReadTask.awaitPreconditions() }

		// when the write task completes, check if the dependent read task starts
		dependenciesForWriteTask.notifyDependents()
		try await dependenciesForReadTask.awaitPreconditions()
		dependenciesForReadTask.notifyDependents()

		XCTAssertEqual([LockRegistration(2, .write), LockRegistration("a", in: 1, .write), LockRegistration(1, .read)], dependenciesForWriteTask.registrations)
		XCTAssertEqual([LockRegistration(3, .read), LockRegistration("b", in: 2, .read), LockRegistration(2, .read), LockRegistration(1, .read)], dependenciesForReadTask.registrations)
	}

	// MARK: Move Task

	func testDependencyForMoveTask() async throws {
		let dependenciesForMoveTask = factory.createDependencies(for: LockScope(itemID: 3, itemPlaces: [ItemPlace(parentID: 2, name: "b"), ItemPlace(parentID: 4, name: "c")], folderIDs: [2, 4, 1]), lockType: .write)
		// check if move task starts immediately
		try await dependenciesForMoveTask.awaitPreconditions()
		dependenciesForMoveTask.notifyDependents()

		XCTAssertEqual([LockRegistration(3, .write),
		                LockRegistration("b", in: 2, .write),
		                LockRegistration("c", in: 4, .write),
		                LockRegistration(2, .read),
		                LockRegistration(4, .read),
		                LockRegistration(1, .read)], dependenciesForMoveTask.registrations)
	}

	func testWriteTaskDependentOnExistingMoveTask() async throws {
		let dependenciesForMoveTask = factory.createDependencies(for: LockScope(itemID: 3, itemPlaces: [ItemPlace(parentID: 2, name: "b"), ItemPlace(parentID: 4, name: "b")], folderIDs: [2, 4, 1]), lockType: .write)
		let dependenciesForWriteTask = factory.createDependencies(for: LockScope(itemID: 5, itemPlaces: [ItemPlace(parentID: 4, name: "b")], folderIDs: [4, 1]), lockType: .write)
		// check if move task starts immediately (but isn't completed yet, blocking the write task of another item on the move target)
		try await dependenciesForMoveTask.awaitPreconditions()
		await assertStaysBlocked { try await dependenciesForWriteTask.awaitPreconditions() }

		// when the move task completes, check if the dependent write task starts
		dependenciesForMoveTask.notifyDependents()
		try await dependenciesForWriteTask.awaitPreconditions()
		dependenciesForWriteTask.notifyDependents()
	}

	func testWriteTaskOnDescendantDependentOnExistingMoveTask() async throws {
		let dependenciesForMoveTask = factory.createDependencies(for: LockScope(itemID: 2, itemPlaces: [ItemPlace(parentID: 1, name: "a"), ItemPlace(parentID: 1, name: "c")], folderIDs: [1]), lockType: .write)
		let dependenciesForWriteTask = factory.createDependencies(for: file, lockType: .write)
		// check if move task starts immediately (but isn't completed yet, blocking the write task below the moved folder)
		try await dependenciesForMoveTask.awaitPreconditions()
		await assertStaysBlocked { try await dependenciesForWriteTask.awaitPreconditions() }

		// when the move task completes, check if the dependent write task starts
		dependenciesForMoveTask.notifyDependents()
		try await dependenciesForWriteTask.awaitPreconditions()
		dependenciesForWriteTask.notifyDependents()
	}

	func testDeletionIsKnownUntilItReleasesItsLocks() {
		let move = factory.createDependencies(for: file, lockType: .write, changeKind: .move)
		XCTAssertFalse(factory.hasDeletion(ofItemWithID: 3), "The move of the item is no deletion")

		let deletion = factory.createDependencies(for: file, lockType: .write, changeKind: .deletion)
		XCTAssert(factory.hasDeletion(ofItemWithID: 3))
		XCTAssertFalse(factory.hasDeletion(ofItemWithID: 2), "The folder isn't deleted")

		move.notifyDependents()
		deletion.notifyDependents()
		XCTAssertFalse(factory.hasDeletion(ofItemWithID: 3))
	}

	func testMoveIsKnownUntilItReleasesItsLocks() {
		_ = factory.createDependencies(for: file, lockType: .write)
		XCTAssertFalse(factory.hasMove(ofItemWithID: 3), "Another task of the item is no move")

		let firstMove = factory.createDependencies(for: file, lockType: .write, changeKind: .move)
		let secondMove = factory.createDependencies(for: file, lockType: .write, changeKind: .move)
		XCTAssert(factory.hasMove(ofItemWithID: 3))
		XCTAssertFalse(factory.hasMove(ofItemWithID: 2), "The folder isn't moved")

		firstMove.notifyDependents()
		XCTAssert(factory.hasMove(ofItemWithID: 3), "The second move still waits")
		secondMove.notifyDependents()
		XCTAssertFalse(factory.hasMove(ofItemWithID: 3))
	}

	func testOnlyEarlierMovesOfItemsAreReturned() {
		let move = factory.createDependencies(for: file, lockType: .write, changeKind: .move)
		let deletion = factory.createDependencies(for: folder, lockType: .write, changeKind: .deletion)
		_ = factory.createDependencies(for: LockScope(itemID: 4, itemPlaces: [], folderIDs: [2, 1]), lockType: .write, changeKind: .move)
		let laterDependency = factory.createDependencies(for: folder, lockType: .read)

		XCTAssertEqual([3], factory.getIDsOfItems(withMoveRegisteredBefore: deletion.lockNumber))
		XCTAssertEqual([3, 4], factory.getIDsOfItems(withMoveRegisteredBefore: laterDependency.lockNumber))
		move.notifyDependents()
		XCTAssertEqual([], factory.getIDsOfItems(withMoveRegisteredBefore: deletion.lockNumber))
	}

	func testOnlyAMoveThatWroteItsRecordAndWaitsForTheLockProvesItsSource() throws {
		func move(_ id: Int64, changeKind: ItemChange.Kind = .move) -> WorkflowDependency {
			return factory.createDependencies(for: LockScope(itemID: id, itemPlaces: [], folderIDs: []), lockType: .write, changeKind: changeKind)
		}
		let reparentTaskManager = CloudTaskExecutorTestCase.ReparentTaskManagerMock()
		for id in Int64(1) ... 6 {
			reparentTaskManager.reparentTasks[id] = ReparentTaskRecord(correspondingItem: id, sourceCloudPath: CloudPath("/Old"), targetCloudPath: CloudPath("/New"), oldParentID: 1, newParentID: 1)
		}
		_ = move(5)
		let deletion = factory.createDependencies(for: LockScope(itemID: 3, itemPlaces: [], folderIDs: [1, 2, 4]), lockType: .write, changeKind: .deletion)
		let waitingMove = move(2)
		_ = move(4, changeKind: .moveWithoutOwnRecord)
		_ = move(6)
		_ = factory.createDependencies(for: LockScope(itemID: 1, itemPlaces: [], folderIDs: []), lockType: .write, changeKind: .deletion)

		// 7 has no record. 4 settles or follows another move, 5 was there before, 6 shares no lock with the deletion, 1 is being deleted.
		XCTAssertEqual([2, 7], try (1 ... 7).filter { try deletion.provesMoveSources(ofItemsWithIDs: [$0], recordedIn: reparentTaskManager) })
		XCTAssert(try deletion.provesMoveSources(ofItemsWithIDs: [7, 2], recordedIn: reparentTaskManager))
		XCTAssertFalse(try deletion.provesMoveSources(ofItemsWithIDs: [2, 5], recordedIn: reparentTaskManager))

		waitingMove.notifyDependents()
		XCTAssertFalse(try deletion.provesMoveSources(ofItemsWithIDs: [2], recordedIn: reparentTaskManager))
	}

	// MARK: Waiting Deletions

	func testOnlyDeletionsThatWaitAreRefused() {
		let waitingDeletions = factory.waitingDeletions
		let deletionID = waitingDeletions.add(ofItemWithID: 2)
		let otherDeletionID = waitingDeletions.add(ofItemWithID: 3)

		waitingDeletions.refuse(ofItemsWithIDs: [1, 2])

		let laterDeletionID = waitingDeletions.add(ofItemWithID: 2)
		XCTAssert(waitingDeletions.remove(deletionID))
		XCTAssertFalse(waitingDeletions.remove(otherDeletionID))
		XCTAssertFalse(waitingDeletions.remove(laterDeletionID), "Files asked for it after the item was back")
	}

	// MARK: Release

	func testReleasingTwiceKeepsTheLocksOfOthers() {
		let releasedDependency = factory.createDependencies(for: file, lockType: .read)
		let dependency = factory.createDependencies(for: file, lockType: .read)

		releasedDependency.notifyDependents()
		releasedDependency.notifyDependents()

		XCTAssertFalse(factory.holdsNoLocks)
		dependency.notifyDependents()
		XCTAssert(factory.holdsNoLocks)
	}
}

private extension LockRegistration {
	init(_ itemID: Int64, _ lockType: LockType) {
		self.init(key: .item(itemID), lockType: lockType)
	}

	init(_ name: String, in parentID: Int64, _ lockType: LockType) {
		self.init(key: .place(ItemPlace(parentID: parentID, name: name)), lockType: lockType)
	}
}
