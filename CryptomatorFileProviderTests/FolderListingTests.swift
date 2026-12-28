//
//  FolderListingTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 25.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import GRDB
import os
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

/// Lists a folder through the real enumerator, notificator, adapter and database, with a client that asks as the system does.
@MainActor
class FolderListingTests: XCTestCase {
	private var cloud: PagedCloud!
	private var database: DatabaseQueue!
	private var itemMetadataManager: ItemMetadataDBManager!
	private var notificator: FileProviderNotificator!
	private var adapter: FileProviderAdapter!
	private var adapterProvidingMock: FileProviderAdapterProvidingMock!
	private var tmpDirectory: URL!

	override func setUp() async throws {
		try await super.setUp()
		tmpDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: tmpDirectory, withIntermediateDirectories: false)
		try setUpVault(names: [])
	}

	override func tearDown() async throws {
		await adapter.awaitWorkflows()
		try FileManager.default.removeItem(at: tmpDirectory)
		try await super.tearDown()
	}

	func testClientReceivesEveryItemAroundTheCap() async throws {
		for count in [0, 9999, 10000, 10001, 12000] {
			let names = Set((0 ..< count).map { "File \($0)" })
			try setUpVault(names: Array(names))

			let client = try await listFolder()

			XCTAssertEqual(names, client.names, "\(count) items")
			XCTAssertEqual(count, client.items.count, "\(count) items")
			XCTAssertEqual(count > 10000, client.receivedRest, "\(count) items")
		}
	}

	func testClientReceivesEveryItemOfUnevenPages() async throws {
		let names = Set((0 ..< 10400).map { "File \($0)" })
		try setUpVault(names: Array(names), pageSizes: [500, 1, 499, 37, 500, 500])

		let client = try await listFolder()

		XCTAssertEqual(names, client.names)
		XCTAssert(client.receivedRest)
	}

	func testTwoClientsReceiveEveryItem() async throws {
		let names = Set((0 ..< 10600).map { "File \($0)" })
		try setUpVault(names: Array(names))

		let listings = (1 ... 2).map { _ in
			Task { @MainActor in
				try await self.listFolder()
			}
		}
		var clients = [Client]()
		for listing in listings {
			try await clients.append(listing.value)
		}

		XCTAssertEqual([names, names], clients.map(\.names))
		XCTAssertEqual(clients[0].items.mapValues(\.name), clients[1].items.mapValues(\.name))
		XCTAssertEqual(names, try Set(itemMetadataManager.getVisibleCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue).map(\.name)))
	}

	func testListingKeepsTheRowsThatAnotherOneBegunDuringItsRestFlagged() async throws {
		try setUpVault(names: (0 ..< 11000).map { "File \($0)" })
		var otherEnumerator: FileProviderEnumerator?

		let client = try await listFolder { _ in
			guard otherEnumerator == nil else {
				return
			}
			let enumerator = self.createEnumerator()
			otherEnumerator = enumerator
			_ = try await self.requestPage(NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data), from: enumerator)
		}

		XCTAssertNotNil(otherEnumerator)
		let cachedNames = try Dictionary(uniqueKeysWithValues: itemMetadataManager.getVisibleCachedMetadata(withParentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue).map { (NSFileProviderItemIdentifier(domainIdentifier: .test, itemID: $0.id!), $0.name) })
		XCTAssertEqual(client.items.mapValues(\.name), cachedNames, "The listing removed rows of files that the cloud holds")
	}

	func testUploadAndDeletionDuringTheRestReachTheClient() async throws {
		let names = Set((0 ..< 11000).map { "File \($0)" })
		try setUpVault(names: Array(names))
		let fileURL = tmpDirectory.appendingPathComponent("Import")
		try Data("Import".utf8).write(to: fileURL)
		var deletedIdentifier: NSFileProviderItemIdentifier?

		let client = try await listFolder { client in
			guard deletedIdentifier == nil, let identifier = client.items.keys.first else {
				return
			}
			deletedIdentifier = identifier
			let adapter = try XCTUnwrap(self.adapter)
			let importedItem = try await adapter.importDocument(at: fileURL, toParentItemIdentifier: .rootContainer)
			try client.receive([XCTUnwrap(importedItem)])
			try await adapter.deleteItem(withIdentifier: identifier)
			client.items[identifier] = nil
			await adapter.awaitWorkflows()
		}

		let identifier = try XCTUnwrap(deletedIdentifier)
		XCTAssertNil(client.items[identifier], "The deleted item came back")
		XCTAssertEqual(11000, client.items.count)
		XCTAssertEqual([.isUploaded], client.items.values.filter { $0.name == "Import" }.map(\.statusCode))
	}

	func testClientReceivesTheErrorOfARefusedPageAndEveryItemAfterwards() async throws {
		let names = Set((0 ..< 11000).map { "File \($0)" })
		try setUpVault(names: Array(names))
		cloud.refuse(pageIndex: 21, with: .noInternetConnection)

		do {
			_ = try await listFolder()
			XCTFail("The refused page was not reported")
		} catch {
			XCTAssertEqual(.serverUnreachable, (error as? NSFileProviderError)?.code)
		}

		let client = try await listFolder()
		XCTAssertEqual(names, client.names)
	}

	func testFileRenamedByCaseArrivesOnceUnderItsOldIdentifier() async throws {
		for count in [1200, 10400] {
			let names = ["report"] + (1 ..< count).map { "File \($0)" }
			try setUpVault(names: names)
			let knownIdentifier = try await listFolder().items.first { $0.value.name == "report" }?.key
			cloud.rename("report", to: "Report")

			let client = try await listFolder()

			XCTAssertEqual(Set(["Report"] + names.dropFirst()), client.names, "\(count) items")
			let renamedIdentifier = try XCTUnwrap(client.items.first { $0.value.name == "Report" }?.key)
			XCTAssertEqual(knownIdentifier, renamedIdentifier, "\(count) items")
			XCTAssertEqual(1, client.receivedIdentifiers.filter { $0 == renamedIdentifier }.count, "\(count) items")
			XCTAssertEqual(count > 10000, client.receivedRest, "\(count) items")
		}
	}

	private func setUpVault(names: [String], pageSizes: [Int] = [500]) throws {
		cloud = PagedCloud(names: names, pageSizes: pageSizes)
		database = try DatabaseQueue()
		try DatabaseHelper.migrate(database)
		itemMetadataManager = ItemMetadataDBManager(database: database)
		notificator = FileProviderNotificator(manager: EnumerationSignalingMock())
		let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: "FolderListingTests")
		let localURLProviderMock = LocalURLProviderMock()
		localURLProviderMock.domainIdentifier = .test
		let itemDirectory = tmpDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: false)
		localURLProviderMock.itemIdentifierDirectoryURLForItemWithPersistentIdentifierClosure = { itemDirectory.appendingPathComponent($0.rawValue) }
		let fullVersionCheckerMock = FullVersionCheckerMock()
		fullVersionCheckerMock.isFullVersion = true
		adapter = try withDependencies {
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			try FileProviderAdapter(domainIdentifier: .test,
			                        uploadTaskManager: UploadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager),
			                        cachedFileManager: CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: itemDirectory)),
			                        itemMetadataManager: itemMetadataManager,
			                        reparentTaskManager: ReparentTaskDBManager(database: database),
			                        deletionTaskManager: DeletionTaskDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: StorageFolder(url: itemDirectory)),
			                        itemEnumerationTaskManager: ItemEnumerationTaskDBManager(database: database, itemMetadataManager: itemMetadataManager),
			                        downloadTaskManager: DownloadTaskDBManager(database: database, itemMetadataManager: itemMetadataManager),
			                        scheduler: WorkflowScheduler(),
			                        maxParallelUploads: 1,
			                        maxParallelDownloads: 1,
			                        provider: cloud.provider,
			                        fileCoordinatorPurposeIdentifier: "FolderListingTests",
			                        notificator: notificator,
			                        localURLProvider: localURLProviderMock,
			                        taskRegistrator: SessionTaskRegistratorMock(),
			                        moveLeftoverLock: nil)
		}
		adapterProvidingMock = FileProviderAdapterProvidingMock()
		adapterProvidingMock.unlockMonitor = UnlockMonitor()
		adapterProvidingMock.getAdapterForDomainDbPathDelegateNotificatorTaskRegistratorReturnValue = adapter
		adapterProvidingMock.performWhileUnlockedDomainIdentifierClosure = { _, body in
			body()
			return true
		}
	}

	// MARK: Client

	/// What Files shows, by the last state it received for each item.
	@MainActor
	private final class Client {
		var items = [NSFileProviderItemIdentifier: (name: String, statusCode: ItemStatus)]()
		var receivedIdentifiers = [NSFileProviderItemIdentifier]()
		var receivedRest = false

		var names: Set<String> {
			return Set(items.values.map(\.name))
		}

		func receive(_ receivedItems: [FileProviderItem]) {
			receivedIdentifiers += receivedItems.map(\.itemIdentifier)
			for item in receivedItems {
				items[item.itemIdentifier] = (name: item.metadata.name, statusCode: item.metadata.statusCode)
			}
		}
	}

	/**
	 Asks for an anchor before every page, but goes on with the first one. Asks for no page once 10,000 items arrived, and for changes until none are left.

	 - Parameter duringRest: Runs after each page of the rest.
	 */
	private func listFolder(duringRest: (Client) async throws -> Void = { _ in }) async throws -> Client {
		let enumerator = createEnumerator()
		let client = Client()
		var firstAnchor: NSFileProviderSyncAnchor?
		var receivedItemCount = 0
		var page: NSFileProviderPage? = NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
		while let currentPage = page, receivedItemCount < 10000 {
			enumerator.currentSyncAnchor { firstAnchor = firstAnchor ?? $0 }
			let answer = try await requestPage(currentPage, from: enumerator)
			client.receive(answer.items)
			receivedItemCount += answer.items.count
			page = answer.nextPage
		}
		var anchor = try XCTUnwrap(firstAnchor)
		var moreComing = true
		while moreComing {
			let answer = try await requestChanges(since: anchor, from: enumerator)
			client.receive(answer.items)
			(anchor, moreComing) = (answer.anchor, answer.moreComing)
			if moreComing {
				client.receivedRest = true
				try await duringRest(client)
			}
		}
		return client
	}

	private func createEnumerator() -> FileProviderEnumerator {
		return FileProviderEnumerator(enumeratedItemIdentifier: .rootContainer, notificator: notificator, domain: NSFileProviderDomain(vaultUID: "VaultUID-12345", displayName: "Test Vault"), dbPath: tmpDirectory, localURLProvider: LocalURLProviderMock(), adapterProvider: adapterProvidingMock, taskRegistrator: SessionTaskRegistratorMock())
	}

	private func requestPage(_ page: NSFileProviderPage, from enumerator: FileProviderEnumerator) async throws -> (items: [FileProviderItem], nextPage: NSFileProviderPage?) {
		let observer = NSFileProviderEnumerationObserverMock()
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			observer.finishEnumeratingUpToClosure = { _ in continuation.resume() }
			observer.finishEnumeratingWithErrorClosure = { continuation.resume(throwing: $0) }
			enumerator.enumerateItems(for: observer, startingAt: page)
		}
		return (items: observer.didEnumerateReceivedInvocations.flatMap { $0 }.compactMap { $0 as? FileProviderItem }, nextPage: observer.finishEnumeratingUpToReceivedNextPage)
	}

	private struct ChangesAnswer {
		let items: [FileProviderItem]
		let anchor: NSFileProviderSyncAnchor
		let moreComing: Bool
	}

	private func requestChanges(since anchor: NSFileProviderSyncAnchor, from enumerator: FileProviderEnumerator) async throws -> ChangesAnswer {
		let observer = NSFileProviderChangeObserverMock()
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			observer.finishEnumeratingChangesUpToMoreComingClosure = { _, _ in continuation.resume() }
			observer.finishEnumeratingWithErrorClosure = { continuation.resume(throwing: $0) }
			enumerator.enumerateChanges(for: observer, from: anchor)
		}
		let answer = try XCTUnwrap(observer.finishEnumeratingChangesUpToMoreComingReceivedArguments)
		return ChangesAnswer(items: observer.didUpdateReceivedInvocations.flatMap { $0 }.compactMap { $0 as? FileProviderItem }, anchor: answer.anchor, moreComing: answer.moreComing)
	}
}

/// Serves a folder's files as they were at the first page of each listing, with page sizes that repeat.
private final class PagedCloud: Sendable {
	private struct State {
		var names: [String]
		var listings = [[String]]()
		var refusedPageIndex: Int?
		var refusal: CloudProviderError?
	}

	let provider = CloudTaskExecutorTestCase.CloudProviderErrorMock()
	private let state: OSAllocatedUnfairLock<State>

	init(names: [String], pageSizes: [Int]) {
		let state = OSAllocatedUnfairLock(initialState: State(names: names))
		self.state = state
		provider.fetchItemListResponse = { cloudPath, pageToken in
			try state.withLock { state in
				let position: [Int]
				if let pageToken = pageToken {
					position = pageToken.split(separator: "/").compactMap { Int($0) }
				} else {
					state.listings.append(state.names)
					position = [state.listings.count - 1, 0, 0]
				}
				let (listing, pageIndex, offset) = (state.listings[position[0]], position[1], position[2])
				if pageIndex == state.refusedPageIndex, let refusal = state.refusal {
					state.refusedPageIndex = nil
					throw refusal
				}
				let end = min(offset + pageSizes[pageIndex % pageSizes.count], listing.count)
				let items = listing[offset ..< end].map { CloudItemMetadata(name: $0, cloudPath: cloudPath.appendingPathComponent($0), itemType: .file, lastModifiedDate: nil, size: 1) }
				return CloudItemList(items: items, nextPageToken: end < listing.count ? "\(position[0])/\(pageIndex + 1)/\(end)" : nil)
			}
		}
		provider.uploadFileResponse = { _, cloudPath, _ in
			state.withLock { $0.names.append(cloudPath.lastPathComponent) }
			return CloudItemMetadata(name: cloudPath.lastPathComponent, cloudPath: cloudPath, itemType: .file, lastModifiedDate: nil, size: 6)
		}
		provider.deleteFileResponse = { cloudPath in
			state.withLock { $0.names.removeAll { $0 == cloudPath.lastPathComponent } }
		}
	}

	func rename(_ name: String, to newName: String) {
		state.withLock { state in
			state.names = state.names.map { $0 == name ? newName : $0 }
		}
	}

	/// Refuses the page once.
	func refuse(pageIndex: Int, with error: CloudProviderError) {
		state.withLock { state in
			state.refusedPageIndex = pageIndex
			state.refusal = error
		}
	}
}
