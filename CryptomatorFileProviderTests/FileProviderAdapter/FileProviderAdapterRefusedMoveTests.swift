//
//  FileProviderAdapterRefusedMoveTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 01.01.27.
//  Copyright © 2027 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import XCTest
@testable import CryptomatorFileProvider

/// The folder `/Old` is renamed to `/New`, which the cloud holds already as a folder unknown to this device, with items of the same names. Work that waits for the rename must only reach what belongs to the renamed folder.
class FileProviderAdapterRefusedMoveTests: FileProviderAdapterDatabaseTestCase {
	private enum RenameOutcome: CaseIterable {
		/// The name with a collision suffix is refused as well.
		case refused
		case suffixed
		case failedWithoutClearAnswer

		/// Where the cloud holds the folder afterwards.
		var folderPath: String {
			switch self {
			case .refused, .failedWithoutClearAnswer:
				return "/Old"
			case .suffixed:
				return "/New (suffix)"
			}
		}

		var renameRequests: [String] {
			switch self {
			case .refused:
				return ["moveFolder /Old /New", "fetch /Old", "moveFolder /Old /New (suffix)", "fetch /Old"]
			case .suffixed:
				return ["moveFolder /Old /New", "fetch /Old", "moveFolder /Old /New (suffix)"]
			case .failedWithoutClearAnswer:
				return ["moveFolder /Old /New", "fetch /Old"]
			}
		}

		/// Answers both tries. Without it, the cloud only refuses the first one, because the name is taken.
		var error: Error? {
			switch self {
			case .refused:
				return CloudProviderError.itemAlreadyExists
			case .suffixed:
				return nil
			case .failedWithoutClearAnswer:
				return CloudProviderError.noInternetConnection
			}
		}
	}

	private struct HeldRequest {
		let arrived = OneShotSignal<Void>()
		let release = OneShotSignal<Void>()
	}

	/// As in `CloudStub.contents`.
	private static let foreignFiles = ["/New": "", "/New/File": "Foreign", "/New/Arriving": "Foreign", "/New/Import": "Foreign", "/New/Created": "", "/New/Package.rtfd": "", "/New/Package.rtfd/File": "Foreign"]
	private let baseDate = Date(timeIntervalSince1970: 10)
	private var cloud: CloudStub!
	private var databaseAdapter: FileProviderAdapter!
	private var folderID: Int64!
	private var fileID: Int64!
	private var otherFolderID: Int64!
	private var arrivingFileID: Int64!
	private var heldRename: HeldRequest!

	// MARK: - Work in the Folder

	func testSaveReplacesTheFileInTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)
			let localURL = try cacheLocalFile()

			try await startRename()
			try saveEdit(to: localURL)
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["fetch \(folderPath)/File", "replace \(folderPath)/File Edit"], outcome)
			assertCloudHolds([folderPath: "", "\(folderPath)/File": "Edit"], outcome)
			XCTAssertNil(try uploadTaskManager.getTaskRecord(for: fileID))
		}
	}

	func testImportCreatesItsFileInTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)
			let importedURL = tmpDirectory.appendingPathComponent("Import")
			try Data("Imported".utf8).write(to: importedURL)

			try await startRename()
			_ = try await databaseAdapter.importDocument(at: importedURL, toParentItemIdentifier: identifier(folderID))
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["create \(folderPath)/Import Imported"], outcome)
			assertCloudHolds([folderPath: "", "\(folderPath)/File": "Own", "\(folderPath)/Import": "Imported"], outcome)
		}
	}

	func testNewFolderIsCreatedInTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)

			try await startRename()
			_ = try await databaseAdapter.createDirectory(withName: "Created", inParentItemIdentifier: identifier(folderID))
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["createFolder \(folderPath)/Created"], outcome)
			assertCloudHolds([folderPath: "", "\(folderPath)/File": "Own", "\(folderPath)/Created": ""], outcome)
		}
	}

	func testPackageIsCreatedInTheRenamedFolder() async throws {
		let packageURL = tmpDirectory.appendingPathComponent("Package.rtfd", isDirectory: true)
		try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: false)
		try Data("Inner".utf8).write(to: packageURL.appendingPathComponent("File"))
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)

			try await startRename()
			_ = try await databaseAdapter.importDocument(at: packageURL, toParentItemIdentifier: identifier(folderID))
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["createFolder \(folderPath)/Package.rtfd", "create \(folderPath)/Package.rtfd/File Inner"], outcome)
			assertCloudHolds([folderPath: "", "\(folderPath)/File": "Own", "\(folderPath)/Package.rtfd": "", "\(folderPath)/Package.rtfd/File": "Inner"], outcome)
		}
	}

	func testDownloadGetsTheFileOfTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			try setUpVault(endingRenameAs: outcome)
			let localURL = try XCTUnwrap(localURLProviderMock.urlForItem(withPersistentIdentifier: identifier(fileID), itemName: "File"))

			try await startRename()
			let download = Task { [databaseAdapter] in
				try await databaseAdapter!.startProvidingItem(at: localURL)
			}
			try await finishRename(endingAs: outcome)
			try await download.value

			assertCloud(got: outcome.renameRequests + ["download \(outcome.folderPath)/File"], outcome)
			assertCloudHolds([outcome.folderPath: "", "\(outcome.folderPath)/File": "Own"], outcome)
			XCTAssertEqual("Own", try readLocalFile(ofItemWithID: fileID), "\(outcome)")
		}
	}

	func testListingShowsTheContentsOfTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			try setUpVault(endingRenameAs: outcome)

			try await startRename()
			let listing = Task { [databaseAdapter, folderIdentifier = identifier(folderID)] in
				try await databaseAdapter!.enumerateItems(for: folderIdentifier, withPageToken: nil).items.map(\.itemIdentifier)
			}
			try await finishRename(endingAs: outcome)
			let listedIdentifiers = try await listing.value

			assertCloud(got: outcome.renameRequests + ["list \(outcome.folderPath)"], outcome)
			assertCloudHolds([outcome.folderPath: "", "\(outcome.folderPath)/File": "Own"], outcome)
			XCTAssertEqual([identifier(fileID)], listedIdentifiers, "\(outcome)")
		}
	}

	func testDeletionRemovesTheFileFromTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)

			try await startRename()
			try await databaseAdapter.deleteItem(withIdentifier: identifier(fileID))
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["delete \(folderPath)/File"], outcome)
			assertCloudHolds([folderPath: ""], outcome)
			XCTAssertNil(try itemMetadataManager.getCachedMetadata(for: fileID))
		}
	}

	// MARK: - Moves out of and into the Folder

	func testMoveTakesTheFileOutOfTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)

			try await startRename()
			_ = try await databaseAdapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(otherFolderID))
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["moveFile \(folderPath)/File /Other/File"], outcome)
			assertCloudHolds([folderPath: "", "/Other/File": "Own"], outcome)
		}
	}

	func testMoveTakesTheFileIntoTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)

			try await startRename()
			_ = try await databaseAdapter.reparentItem(withIdentifier: identifier(arrivingFileID), toParentItemWithIdentifier: identifier(folderID))
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["moveFile /Other/Arriving \(folderPath)/Arriving"], outcome)
			assertCloudHolds([folderPath: "", "\(folderPath)/File": "Own", "\(folderPath)/Arriving": "Own"], includingArrivingFile: false, outcome)
		}
	}

	func testDeletionOfAFolderWaitsForTheMoveOutOfItIntoTheRenamedFolder() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)

			try await startRename()
			_ = try await databaseAdapter.reparentItem(withIdentifier: identifier(arrivingFileID), toParentItemWithIdentifier: identifier(folderID))
			try await databaseAdapter.deleteItem(withIdentifier: identifier(otherFolderID))
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["moveFile /Other/Arriving \(folderPath)/Arriving", "deleteFolder /Other"], outcome)
			XCTAssertEqual(Self.foreignFiles.merging([folderPath: "", "\(folderPath)/File": "Own", "\(folderPath)/Arriving": "Own"]) { $1 }, contents, "\(outcome)")
		}
	}

	/// The move still waits for another deletion once the rename has ended, so only its locks on the folder that it leaves hold the folder's deletion back.
	func testDeletionOfTheRenamedFolderWaitsForTheMoveOutOfIt() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			let heldDeletion = HeldRequest()
			try setUpVault(endingRenameAs: outcome, holding: ["delete /Other/File": heldDeletion])
			cloud[CloudPath("/Other/File")] = CloudStub.File(content: "Replaced")
			let replacedFileID = try cacheItem(named: "File", type: .file, parentID: otherFolderID)
			try await databaseAdapter.deleteItem(withIdentifier: identifier(replacedFileID))
			await assertFinishes { try await heldDeletion.arrived.value }

			try await startRename()
			_ = try await databaseAdapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(otherFolderID))
			heldRename.release.fulfill(())
			await assertFinishes { [reparentTaskManager, folderID] in
				while try reparentTaskManager!.getTaskRecord(for: folderID!) != nil {
					try await Task.sleep(for: .milliseconds(5))
				}
			}
			try await databaseAdapter.deleteItem(withIdentifier: identifier(folderID))
			await assertCloudGetsNoRequest()
			heldDeletion.release.fulfill(())
			await databaseAdapter.awaitWorkflows()

			assertCloud(got: ["delete /Other/File"] + outcome.renameRequests + ["moveFile \(folderPath)/File /Other/File", "deleteFolder \(folderPath)"], outcome)
			assertCloudHolds(["/Other/File": "Own"], outcome)
		}
	}

	// MARK: - Several Changes in a Row

	func testFileThatIsSavedAndThenDeletedStaysDeletedWhenItsFolderIsRenamedAgain() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)
			let localURL = try cacheLocalFile()

			try await startRename()
			try saveEdit(to: localURL)
			try await databaseAdapter.deleteItem(withIdentifier: identifier(fileID))
			databaseAdapter.renameItem(withIdentifier: identifier(folderID), toName: "Third") { item, error in
				XCTAssertEqual("Third", item?.filename)
				XCTAssertNil(error)
			}
			try await finishRename(endingAs: outcome)

			assertCloud(got: outcome.renameRequests + ["fetch \(folderPath)/File", "replace \(folderPath)/File Edit", "delete \(folderPath)/File", "moveFolder \(folderPath) /Third"], outcome)
			assertCloudHolds(["/Third": ""], outcome)
		}
	}

	func testDeletionDoesNotReachAnotherFolderThatTakesTheOldName() async throws {
		for outcome in RenameOutcome.allCases {
			let folderPath = outcome.folderPath
			try setUpVault(endingRenameAs: outcome)
			cloud[CloudPath("/Other/File")] = CloudStub.File(content: "Other")

			try await startRename()
			_ = try await databaseAdapter.renameItem(withIdentifier: identifier(otherFolderID), toName: "Old")
			try await databaseAdapter.deleteItem(withIdentifier: identifier(fileID))
			try await finishRename(endingAs: outcome)

			// The old name is free only if the rename got its suffix.
			let otherFolderPath = outcome == .suffixed ? "/Old" : "/Old (suffix)"
			// Nothing orders the last two requests, because they share neither an item nor a name.
			XCTAssertEqual(outcome.renameRequests, requests.dropLast(2), "\(outcome)")
			XCTAssertEqual(["delete \(folderPath)/File", "moveFolder /Other \(otherFolderPath)"], requests.suffix(2).sorted(), "\(outcome)")
			XCTAssertEqual(Self.foreignFiles.merging([folderPath: "", otherFolderPath: "", "\(otherFolderPath)/File": "Other", "\(otherFolderPath)/Arriving": "Own"]) { $1 }, contents, "\(outcome)")
		}
	}

	/// The old name is vacant in the cloud then, although the folder counts as being there.
	func testDeletionDoesNotReachAnotherFolderThatTakesTheOldNameAfterTheRenameLandedUnseen() async throws {
		try setUpVault(endingRenameAs: .failedWithoutClearAnswer)
		for path in Self.foreignFiles.keys {
			cloud[CloudPath(path)] = nil
		}
		cloud[CloudPath("/Other/File")] = CloudStub.File(content: "Other")
		let heldRename = try XCTUnwrap(heldRename)
		cloud.onRequest { [unowned cloud] request in
			switch request {
			case "moveFolder /Old /New":
				heldRename.arrived.fulfill(())
				try await heldRename.release.value
				for name in ["", "/File"] {
					cloud![CloudPath("/New\(name)")] = cloud![CloudPath("/Old\(name)")]
					cloud![CloudPath("/Old\(name)")] = nil
				}
				throw CloudProviderError.noInternetConnection
			case "fetch /Old":
				throw CloudProviderError.noInternetConnection
			default:
				break
			}
		}

		try await startRename()
		_ = try await databaseAdapter.renameItem(withIdentifier: identifier(otherFolderID), toName: "Old")
		try await databaseAdapter.deleteItem(withIdentifier: identifier(fileID))
		await assertCloudGetsNoRequest()
		heldRename.release.fulfill(())
		await databaseAdapter.awaitWorkflows()

		XCTAssertEqual(["moveFolder /Old /New", "fetch /Old", "moveFolder /Other /Old (suffix)"], requests)
		try assertFileWasNotDeleted(from: "/New", "Nothing shows which folder is at the old name")
		XCTAssertEqual(["/New": "", "/New/File": "Own", "/Old (suffix)": "", "/Old (suffix)/File": "Other", "/Old (suffix)/Arriving": "Own"], contents)
	}

	func testDeletionAndMovesInAFolderRunBeforeItsRenameThatWasRequestedLater() async throws {
		let heldUpload = HeldRequest()
		try setUpVault(endingRenameAs: .suffixed, holding: ["replace /Old/File Edit": heldUpload])
		let localURL = try cacheLocalFile()
		let deletedFileID = try cacheItem(named: "Deleted", type: .file, parentID: folderID)
		cloud[CloudPath("/Old/Deleted")] = CloudStub.File(content: "Own", lastModifiedDate: baseDate)
		try saveEdit(to: localURL)
		await assertFinishes { try await heldUpload.arrived.value }

		_ = try await databaseAdapter.renameItem(withIdentifier: identifier(fileID), toName: "Renamed")
		_ = try await databaseAdapter.reparentItem(withIdentifier: identifier(arrivingFileID), toParentItemWithIdentifier: identifier(folderID))
		try await databaseAdapter.deleteItem(withIdentifier: identifier(deletedFileID))
		_ = try await databaseAdapter.renameItem(withIdentifier: identifier(folderID), toName: "Third")
		heldUpload.release.fulfill(())
		await databaseAdapter.awaitWorkflows()

		XCTAssertEqual("moveFolder /Old /Third", requests.last)
		XCTAssertEqual(["delete /Old/Deleted", "moveFile /Old/File /Old/Renamed", "moveFile /Other/Arriving /Old/Arriving"], requests.filter { $0.hasPrefix("delete") || $0.hasPrefix("moveFile") }.sorted())
		XCTAssertNil(try reparentTaskManager.getTaskRecord(for: folderID))
	}

	/// The folder is at its new name in the cloud, although its record still says otherwise. Work on the folder that waits for the deletion doesn't change that.
	func testDeletionInAFolderWhoseRenameLeftItsRecordBehindSendsNothing() async throws {
		enum LaterWork: CaseIterable {
			case none, rename, recovery
		}
		for laterWork in LaterWork.allCases {
			try setUpVault(endingRenameAs: .suffixed)
			try await refuseEndOfMoves()

			try await startRename()
			try await databaseAdapter.deleteItem(withIdentifier: identifier(fileID))
			switch laterWork {
			case .none:
				break
			case .rename:
				databaseAdapter.renameItem(withIdentifier: identifier(folderID), toName: "Third") { _, _ in }
			case .recovery:
				databaseAdapter.resumeInterruptedMoves()
			}
			await assertCloudGetsNoRequest()
			heldRename.release.fulfill(())
			await databaseAdapter.awaitWorkflows()

			XCTAssertNotNil(try reparentTaskManager.getTaskRecord(for: folderID), "\(laterWork)")
			try assertFileWasNotDeleted(from: "/New (suffix)", "\(laterWork)")
		}
	}

	/// At /Old, another device can have put a folder with a file of the same name, which the edit must not reach.
	func testSaveInAFolderWhoseRenameLeftItsRecordBehindWaitsForTheNextUnlock() async throws {
		try setUpVault(endingRenameAs: .suffixed)
		let localURL = try cacheLocalFile()
		try await refuseEndOfMoves()

		try await startRename()
		try saveEdit(to: localURL)
		await assertCloudGetsNoRequest()
		heldRename.release.fulfill(())
		await databaseAdapter.awaitWorkflows()

		assertCloud(got: RenameOutcome.suffixed.renameRequests, .suffixed)
		XCTAssertNotNil(try uploadTaskManager.getTaskRecord(for: fileID))

		try await database.write { try $0.execute(sql: "DROP TRIGGER refuseEnd") }
		databaseAdapter.resumeInterruptedWork()
		await databaseAdapter.awaitWorkflows()

		assertCloudHolds(["/New (suffix)": "", "/New (suffix)/File": "Edit"], .suffixed)
		XCTAssertNil(try uploadTaskManager.getTaskRecord(for: fileID))
	}

	/// At /Old, another device can have put a folder with items of the same names.
	func testMovesOutOfAndIntoAFolderWhoseRenameLeftItsRecordBehindSendNothing() async throws {
		try setUpVault(endingRenameAs: .suffixed)
		try await refuseEndOfMoves(ofItemWithID: folderID)

		try await startRename()
		_ = try await databaseAdapter.reparentItem(withIdentifier: identifier(fileID), toParentItemWithIdentifier: identifier(otherFolderID))
		_ = try await databaseAdapter.reparentItem(withIdentifier: identifier(arrivingFileID), toParentItemWithIdentifier: identifier(folderID))
		heldRename.release.fulfill(())
		await databaseAdapter.awaitWorkflows()

		XCTAssertNotNil(try reparentTaskManager.getTaskRecord(for: folderID))
		assertCloud(got: RenameOutcome.suffixed.renameRequests, .suffixed)
		XCTAssertEqual(ItemPlace(parentID: folderID, name: "File"), try itemMetadataManager.getCachedMetadata(for: fileID)?.place)
		XCTAssertEqual(ItemPlace(parentID: otherFolderID, name: "Arriving"), try itemMetadataManager.getCachedMetadata(for: arrivingFileID)?.place)
	}

	/// The folder's second move was still waiting when Files asked for the deletion. So the deletion and the rename of that move's target folder don't wait for each other, whichever comes first.
	func testDeletionInAFolderSendsNothingWhileTheFolderThatItWasMovedToIsRenamed() async throws {
		for deletesFirst in [true, false] {
			let heldTargetRename = HeldRequest()
			try setUpVault(endingRenameAs: .suffixed, holding: ["moveFolder /Other /Renamed": heldTargetRename])

			try await startRename()
			databaseAdapter.reparentItem(withIdentifier: identifier(folderID), toParentItemWithIdentifier: identifier(otherFolderID), newName: nil) { _, error in
				XCTAssertNil(error)
			}
			if deletesFirst {
				try await databaseAdapter.deleteItem(withIdentifier: identifier(fileID))
			}
			_ = try await databaseAdapter.renameItem(withIdentifier: identifier(otherFolderID), toName: "Renamed")
			if !deletesFirst {
				try await databaseAdapter.deleteItem(withIdentifier: identifier(fileID))
			}
			heldRename.release.fulfill(())
			await assertFinishes { try await heldTargetRename.arrived.value }
			try await waitUntil { try deletionTaskManager.getTaskRecord(for: fileID) == nil }
			heldTargetRename.release.fulfill(())
			await databaseAdapter.awaitWorkflows()

			XCTAssertEqual(["moveFolder /New (suffix) /Other/New", "moveFolder /Other /Renamed"], requests.suffix(2), "\(deletesFirst)")
			try assertFileWasNotDeleted(from: "/Renamed/New", "\(deletesFirst)")
		}
	}

	// MARK: - Helpers

	private func setUpVault(endingRenameAs outcome: RenameOutcome, holding otherHeldRequests: [String: HeldRequest] = [:]) throws {
		try setUpDatabase()
		cloud = CloudStub()
		for (path, content) in Self.foreignFiles {
			cloud[CloudPath(path)] = content.isEmpty ? CloudStub.File(itemType: .folder) : CloudStub.File(content: content, lastModifiedDate: baseDate)
		}
		cloud[CloudPath("/Old")] = CloudStub.File(itemType: .folder)
		cloud[CloudPath("/Old/File")] = CloudStub.File(content: "Own", lastModifiedDate: baseDate)
		cloud[CloudPath("/Other")] = CloudStub.File(itemType: .folder)
		cloud[CloudPath("/Other/Arriving")] = CloudStub.File(content: "Own", lastModifiedDate: baseDate)
		folderID = try cacheItem(named: "Old", type: .folder, parentID: rootID)
		fileID = try cacheItem(named: "File", type: .file, parentID: folderID, lastModifiedDate: baseDate)
		otherFolderID = try cacheItem(named: "Other", type: .folder, parentID: rootID)
		arrivingFileID = try cacheItem(named: "Arriving", type: .file, parentID: otherFolderID, lastModifiedDate: baseDate)

		heldRename = HeldRequest()
		let heldRequests = otherHeldRequests.merging(["moveFolder /Old /New": heldRename]) { $1 }
		cloud.onRequest { request in
			if let heldRequest = heldRequests[request] {
				heldRequest.arrived.fulfill(())
				try await heldRequest.release.value
			}
			if request.hasPrefix("moveFolder /Old /New"), let error = outcome.error {
				throw error
			}
		}
		databaseAdapter = try createDatabaseAdapter(provider: cloud.provider)
	}

	/// As after an earlier open.
	private func cacheLocalFile() throws -> URL {
		let localURL = try writeLocalFile(ofItemWithID: fileID, named: "File", content: "Own")
		try cachedFileManager.cacheLocalFileInfo(for: fileID, localURL: localURL, lastModifiedDate: baseDate)
		return localURL
	}

	private func saveEdit(to localURL: URL) throws {
		try Data("Edit".utf8).write(to: localURL)
		databaseAdapter.itemChanged(at: localURL)
	}

	/// Makes the write fail that ends a move, for every item by default. Its record then stays behind.
	private func refuseEndOfMoves(ofItemWithID itemID: Int64? = nil) async throws {
		let condition = itemID.map { "WHEN OLD.correspondingItem = \($0) " } ?? ""
		try await database.write { try $0.execute(sql: "CREATE TRIGGER refuseEnd BEFORE DELETE ON reparentTasks \(condition)BEGIN SELECT RAISE(ABORT, 'Disk full'); END") }
	}

	/// Returns once the cloud got the rename, which it holds.
	private func startRename() async throws {
		_ = try await databaseAdapter.renameItem(withIdentifier: identifier(folderID), toName: "New")
		await assertFinishes { [heldRename] in try await heldRename!.arrived.value }
	}

	private func finishRename(endingAs outcome: RenameOutcome, line: UInt = #line) async throws {
		await assertCloudGetsNoRequest()
		heldRename.release.fulfill(())
		await databaseAdapter.awaitWorkflows()
		XCTAssertNil(try reparentTaskManager.getTaskRecord(for: folderID), "\(outcome)", line: line)
	}

	private func assertCloudGetsNoRequest() async {
		let requestCount = cloud.requests.count
		await assertStaysBlocked { [cloud] in
			while cloud!.requests.count == requestCount {
				try await Task.sleep(for: .milliseconds(5))
			}
		}
	}

	private func assertFileWasNotDeleted(from folderPath: String, _ message: String, line: UInt = #line) throws {
		XCTAssertEqual([], requests.filter { $0.hasPrefix("delete") }, message, line: line)
		XCTAssertEqual("Own", contents["\(folderPath)/File"], message, line: line)
		XCTAssertNil(try deletionTaskManager.getTaskRecord(for: fileID), message, line: line)
		XCTAssertNotNil(try itemMetadataManager.getVisibleCachedMetadata(for: fileID), message, line: line)
	}

	private func assertCloud(got expectedRequests: [String], _ outcome: RenameOutcome, line: UInt = #line) {
		XCTAssertEqual(expectedRequests, requests, "\(outcome)", line: line)
	}

	/// - Parameter files: Everything besides the foreign folder and `/Other` with its file.
	private func assertCloudHolds(_ files: [String: String], includingArrivingFile includesArrivingFile: Bool = true, _ outcome: RenameOutcome, line: UInt = #line) {
		var expectedContents = Self.foreignFiles.merging(files) { $1 }
		expectedContents["/Other"] = ""
		if includesArrivingFile {
			expectedContents["/Other/Arriving"] = "Own"
		}
		XCTAssertEqual(expectedContents, contents, "\(outcome)", line: line)
	}

	private var requests: [String] {
		return cloud.requests.map(replaceRandomSuffix)
	}

	private var contents: [String: String] {
		return Dictionary(uniqueKeysWithValues: cloud.contents.map { (replaceRandomSuffix(in: $0.key), $0.value) })
	}

	private func replaceRandomSuffix(in text: String) -> String {
		return text.replacingOccurrences(of: " \\([0-9A-F]{5}\\)", with: " (suffix)", options: .regularExpression)
	}
}
