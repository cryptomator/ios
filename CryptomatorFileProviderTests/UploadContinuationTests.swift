//
//  UploadContinuationTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import FileProvider
import GRDB
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

/// Which event continues which uploads.
@MainActor
class UploadContinuationTests: UploadTimeKeeperTestCase {
	private static let states: [(name: String, error: Error?)] = [
		("OutOfTime", UploadPauseError.outOfTime),
		("NeedsOpenApp", UploadPauseError.needsOpenApp),
		("LostConnection", NSFileProviderError(.serverUnreachable)),
		("Abandoned", nil),
		("Failed", NSFileProviderError(.insufficientQuota))
	]

	private func seedEveryState(in vault: TestVault) throws -> [File] {
		vault.provider.configure { $0.held = [] }
		return try Self.states.map { name, error in
			let file = try makeFile(name, in: vault)
			try seedRecord(of: file, error: error, in: vault)
			return file
		}
	}

	private func assertContinued(_ expectedNames: Set<String>, of files: [File], in vault: TestVault, _ message: String = "", line: UInt = #line) async throws {
		await awaitWorkflows(of: vault)
		let uploads = vault.provider.configure { $0.uploads.map(\.cloudPath.lastPathComponent) }.filter { name in files.contains { $0.name == name } }
		XCTAssertEqual(expectedNames, Set(uploads), message, line: line)
		XCTAssertEqual(expectedNames.count, uploads.count, "Sent a file twice. \(message)", line: line)
		for (file, state) in zip(files, Self.states) {
			if expectedNames.contains(file.name) {
				try assertUploaded(file, in: vault, line: line)
			} else {
				XCTAssertEqual(state.error as NSError?, try getError(of: file, in: vault), "\(file.name) \(message)", line: line)
			}
		}
	}

	func testContinuesOnlyWhatWasAskedFor() async throws {
		for (options, expectedName) in [(UploadContinuationOptions.outOfTime, "OutOfTime"), (.needsOpenApp, "NeedsOpenApp"), (.lostConnection, "LostConnection"), (.abandoned, "Abandoned")] {
			let vault = try makeVault(expectedName)
			let files = try seedEveryState(in: vault)

			vault.adapter.continueUploads(options)

			try await assertContinued([expectedName], of: files, in: vault, expectedName)
		}
	}

	func testUnlockContinuesAllButTheUploadsThatNeedTheApp() async throws {
		let vault = try makeVault()
		let files = try seedEveryState(in: vault)

		vault.adapter.recoverStuckUploads()

		try await assertContinued(["OutOfTime", "LostConnection", "Abandoned"], of: files, in: vault)
	}

	func testCallRightAfterARecoverySendsNothingTwice() async throws {
		let vault = try makeVault()
		let files = try seedEveryState(in: vault)

		vault.adapter.recoverStuckUploads()
		vault.adapter.continueUploads([.outOfTime, .needsOpenApp, .lostConnection, .abandoned])
		vault.adapter.continueUploads([.outOfTime, .needsOpenApp, .lostConnection, .abandoned])

		try await assertContinued(["OutOfTime", "NeedsOpenApp", "LostConnection", "Abandoned"], of: files, in: vault)
	}

	/// Each further upload of the same file would try again at once after a failure.
	func testCallsRightAfterEachOtherTryAFailingUploadOnce() async throws {
		let vault = try makeVault()
		vault.provider.configure { state in
			state.held = []
			state.uploadError = CloudProviderError.noInternetConnection
		}
		let file = try makeFile("File", in: vault)
		try seedRecord(of: file, error: NSFileProviderError(.serverUnreachable), in: vault)

		for _ in 0 ..< 3 {
			vault.adapter.continueUploads([.lostConnection, .abandoned])
		}
		await awaitSubmissions()
		await awaitWorkflows(of: vault)

		XCTAssertEqual([CloudPath("/File")], vault.provider.configure { $0.refusedUploads })
		XCTAssertEqual(NSFileProviderError(.serverUnreachable) as NSError, try getError(of: file, in: vault))
	}

	/// An editor that kept the file open during a rename saves under its old name.
	func testSaveUnderAnotherNameLeavesAnUploadThatNeedsTheAppAlone() async throws {
		for (error, isContinued) in [(UploadPauseError.outOfTime, true), (.needsOpenApp, false)] {
			let vault = try makeVault("\(error)")
			vault.provider.configure { $0.held = [] }
			let file = try makeFile("File", in: vault, baseDate: Date(timeIntervalSince1970: 100))
			try Data("Edit".utf8).write(to: file.url)
			try seedRecord(of: file, error: error, in: vault)
			let otherURL = file.url.deletingLastPathComponent().appendingPathComponent("Old Name")
			try Data("Later edit".utf8).write(to: otherURL)

			vault.adapter.itemChanged(at: otherURL)
			await awaitSubmissions()
			await awaitWorkflows(of: vault)

			XCTAssertEqual(isContinued, !vault.provider.uploads.isEmpty, "\(error)")
			if !isContinued {
				try assertPaused(file, with: error, in: vault)
			}
		}
	}

	func testSaveContinuesAllButTheUploadsThatNeedTheApp() async throws {
		let vault = try makeVault()
		let files = try seedEveryState(in: vault)

		try save(makeFile("Saved", in: vault), in: vault)

		try await assertContinued(["OutOfTime", "LostConnection", "Abandoned"], of: files, in: vault)
	}

	func testEverySaveContinuesTheUploadsThatWereCutOffBeforeIt() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.held = [] }
		for name in ["First", "Second"] {
			let cutOff = try makeFile("\(name) cut off", in: vault)
			try seedRecord(of: cutOff, error: UploadPauseError.outOfTime, in: vault)
			try save(makeFile("\(name) saved", in: vault), in: vault)
			await awaitSubmissions()
			await awaitWorkflows(of: vault)
			try assertUploaded(cutOff, in: vault)
		}
	}

	func testImportContinuesAllButTheUploadsThatNeedTheApp() async throws {
		for isPackage in [false, true] {
			let vault = try makeVault("\(isPackage)")
			let files = try seedEveryState(in: vault)
			let sourceURL = vault.folderURL.appendingPathComponent(isPackage ? "Imported.rtfd" : "Imported")
			if isPackage {
				try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
			} else {
				try Data("Import".utf8).write(to: sourceURL)
			}
			let imported = XCTestExpectation(description: "Imported")
			vault.adapter.importDocument(at: sourceURL, toParentItemIdentifier: .rootContainer) { _, error in
				XCTAssertNil(error)
				imported.fulfill()
			}
			await fulfillment(of: [imported], timeout: 120)

			try await assertContinued(["OutOfTime", "LostConnection", "Abandoned"], of: files, in: vault, "Package: \(isPackage)")
		}
	}

	/// Files can show the folder already.
	func testContinuedUploadIsReportedToFiles() async throws {
		let notificator = FileProviderItemUpdateDelegateMock()
		let vault = try makeVault(notificator: notificator)
		let file = try makeFile("File", in: vault)
		try seedRecord(of: file, error: UploadPauseError.outOfTime, in: vault)

		vault.adapter.continueUploads(.outOfTime)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		await awaitSubmissions()

		let item = try XCTUnwrap(notificator.signalUpdateForReceivedInvocations.last)
		XCTAssertEqual(NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: file.id), item.itemIdentifier)
		XCTAssertEqual(true, item.isUploading)
		XCTAssertNil(item.uploadingError ?? nil)
	}

	/// Files names the changed key only in a listing.
	func testUploadThatMeetsAChangedServerKeyListsItsFolderAgain() async throws {
		let database = try DatabaseQueue(configuration: .defaultCryptomatorConfiguration)
		try CryptomatorDatabase.migrator.migrate(database)
		let notificator = FileProviderItemUpdateDelegateMock()
		let vault = try withDependencies {
			$0.database = database
		} operation: {
			let vault = try makeVault(notificator: notificator)
			try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: "account", cloudProviderType: .sftp))
			try VaultAccountDBManager().saveNewAccount(VaultAccount(vaultUID: vault.domainIdentifier.rawValue, delegateAccountUID: "account", vaultPath: CloudPath("/Vault"), vaultName: "Vault"))
			return vault
		}
		vault.provider.configure { state in
			state.held = []
			state.uploadError = serverKeyChangedErrorMock
		}
		for name in ["File", "Other File"] {
			try save(makeFile(name, in: vault), in: vault)
			await awaitSubmissions()
			await awaitWorkflows(of: vault)
		}
		XCTAssertEqual([[.rootContainer]], notificator.requestRelistOfReceivedInvocations)
	}

	func testRetryStartsEveryUpload() async throws {
		let vault = try makeVault()
		let files = try seedEveryState(in: vault)

		for file in files {
			vault.adapter.retryUpload(for: NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: file.id))
		}

		try await assertContinued(Set(files.map(\.name)), of: files, in: vault)
	}

	func testRefusedDeletionContinuesAPausedUploadButNotOneThatNeedsTheApp() async throws {
		for (error, isContinued) in [(UploadPauseError.outOfTime, true), (.needsOpenApp, false)] {
			let vault = try makeVault("\(error)")
			let baseDate = Date(timeIntervalSince1970: 100)
			vault.provider.configure { state in
				state.held = [.delete]
				state.deletionError = CloudProviderError.unauthorized
				state.cloudFiles[CloudPath("/File")] = ("Cloud", baseDate)
			}
			let file = try makeFile("File", in: vault, baseDate: baseDate)
			try Data("Edit".utf8).write(to: file.url)
			try seedRecord(of: file, error: error, in: vault)
			vault.adapter.deleteItem(withIdentifier: NSFileProviderItemIdentifier(domainIdentifier: vault.domainIdentifier, itemID: file.id)) { _ in }
			await waitUntil("the deletion runs") { vault.provider.runningCount(.delete) == 1 }

			vault.adapter.continueUploads([.outOfTime, .needsOpenApp, .lostConnection, .abandoned])
			await awaitSubmissions()
			try assertPaused(file, with: error, in: vault, "Continued an upload whose item is hidden")
			XCTAssertEqual([], vault.provider.uploads)

			vault.provider.configure { $0.held = [] }
			await awaitWorkflows(of: vault)
			XCTAssertEqual(isContinued ? ["/File Edit"] : [], vault.provider.uploads, "\(error)")
		}
	}

	func testEditThatWasRegisteredButNeverScheduledIsContinued() async throws {
		let vault = try makeVault()
		let file = try makeFile("File", in: vault)
		try save(file, in: vault)
		await waitUntil("the upload runs") { vault.provider.runningCount(.upload) == 1 }
		try Data("Later edit".utf8).write(to: file.url)
		XCTAssertNotNil(try vault.uploadTaskManager.registerUpload(forItemWithID: file.id, localURL: file.url, lastModifiedDate: nil))

		vault.adapter.continueUploads(.abandoned)
		await waitUntil("the upload is scheduled") { (try? getRecord(of: file, in: vault)).flatMap { $0 }.map { timeKeeper.isScheduled($0, in: vault.domainIdentifier) } ?? false }
		vault.provider.configure { $0.held = [] }
		await awaitWorkflows(of: vault)

		XCTAssertEqual("/File Later edit", vault.provider.uploads.last)
		try assertUploaded(file, in: vault)
	}

	/// Such a file counts as edited until it was sent, so every unlock would send it again.
	func testUnlockLeavesAMappedFileThatNeedsTheAppAlone() async throws {
		let vault = try makeVault()
		let file = try makeFile("7 Bytes", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		let mapping = try WritableMapping(of: file.url)
		defer { mapping.unmap() }
		mapping.write("Mapped!")
		try seedRecord(of: file, error: UploadPauseError.needsOpenApp, in: vault)
		mapping.write("Again!!")

		for _ in 0 ..< 2 {
			let adapter = try vault.makeAdapter()
			adapter.recoverStuckUploads()
			await adapter.awaitWorkflows()
		}

		XCTAssertEqual(0, activityProvider.requestCount)
		try assertPaused(file, with: .needsOpenApp, in: vault)
	}

	func testUnlockUploadsAnEditBesideAMappedFileThatNeedsTheApp() async throws {
		let vault = try makeVault()
		vault.provider.configure { $0.held = [] }
		let mappedFile = try makeFile("Mapped", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		let mapping = try WritableMapping(of: mappedFile.url)
		defer { mapping.unmap() }
		mapping.write("Edited")
		try seedRecord(of: mappedFile, error: UploadPauseError.needsOpenApp, in: vault)
		mapping.write("Again!")
		// The unlock goes through the items in the order of their IDs.
		let editedFile = try makeFile("Saved", in: vault, baseDate: Date(timeIntervalSince1970: 100))
		try editedFile.url.saveEdit()
		XCTAssertEqual([mappedFile.id, editedFile.id], try vault.uploadTaskManager.getIDsOfItemsWithUnreportedEdits())

		let adapter = try vault.makeAdapter()
		adapter.recoverStuckUploads()
		await adapter.awaitWorkflows()

		XCTAssertEqual([editedFile.name], vault.provider.configure { $0.uploads.map(\.cloudPath.lastPathComponent) })
		try assertPaused(mappedFile, with: .needsOpenApp, in: vault)
	}
}
