//
//  RecoveryKeyViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Dependencies
import PDFKit
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class RecoveryKeyViewModelTests: XCTestCase {
	func testReturnedSaveEndsSaveReminder() async throws {
		let passwordSaverMock = PasswordSaverMock()
		let viewModel = createViewModel(remindsToSave: true, pasteboard: .general, passwordSaver: passwordSaverMock)

		try await viewModel.save(in: UIWindow())

		XCTAssertFalse(viewModel.needsSaveReminder)
		XCTAssert(viewModel.isSaved)
		XCTAssertFalse(viewModel.isSaving)
		XCTAssertEqual(["ad at assume"], passwordSaverMock.saveReceivedInvocations.map(\.password))
		XCTAssertEqual([entry], passwordSaverMock.saveReceivedInvocations.map(\.entry))
	}

	func testFailedSaveKeepsSaveReminder() async {
		let passwordSaverMock = PasswordSaverMock()
		passwordSaverMock.saveThrowableError = CocoaError(.featureUnsupported)
		let viewModel = createViewModel(remindsToSave: true, pasteboard: .general, passwordSaver: passwordSaverMock)

		await XCTAssertThrowsAsyncError(try await viewModel.save(in: UIWindow()))

		XCTAssert(viewModel.needsSaveReminder)
		XCTAssertFalse(viewModel.isSaved)
		XCTAssertFalse(viewModel.isSaving)
	}

	func testFailedSecondSaveRestoresSaveReminder() async throws {
		let passwordSaverMock = PasswordSaverMock()
		let viewModel = createViewModel(remindsToSave: true, pasteboard: .general, passwordSaver: passwordSaverMock)
		try await viewModel.save(in: UIWindow())
		passwordSaverMock.saveThrowableError = CocoaError(.featureUnsupported)

		await XCTAssertThrowsAsyncError(try await viewModel.save(in: UIWindow()))

		XCTAssert(viewModel.needsSaveReminder)
		XCTAssertFalse(viewModel.isSaved)
	}

	func testCopyingEndsSaveReminder() {
		let pasteboard = UIPasteboard.withUniqueName()
		defer {
			UIPasteboard.remove(withName: pasteboard.name)
		}
		let viewModel = createViewModel(remindsToSave: true, pasteboard: pasteboard)
		XCTAssert(viewModel.needsSaveReminder)

		viewModel.copy()

		XCTAssertFalse(viewModel.needsSaveReminder)
		XCTAssertEqual("ad at assume", pasteboard.string)
	}

	func testCopiedRecoveryKeyExpires() throws {
		let pasteboard = PasteboardSpy()
		let viewModel = createViewModel(remindsToSave: true, pasteboard: pasteboard)

		let earliestExpirationDate = Date(timeIntervalSinceNow: 5 * 60)
		viewModel.copy()

		let expirationDate = try XCTUnwrap(pasteboard.expirationDate)
		XCTAssert(expirationDate >= earliestExpirationDate && expirationDate <= Date(timeIntervalSinceNow: 5 * 60))
	}

	func testOnlyCompletedPrintEndsSaveReminder() throws {
		let printController = PrintControllerSpy()
		let viewModel = createViewModel(remindsToSave: true, pasteboard: .general, printController: printController)

		viewModel.printRecoveryKey()
		let completionHandler = try XCTUnwrap(printController.completionHandler)
		completionHandler(printController, false, nil)
		XCTAssert(viewModel.needsSaveReminder)

		completionHandler(printController, true, nil)
		XCTAssertFalse(viewModel.needsSaveReminder)

		viewModel.printRecoveryKey()
		try XCTUnwrap(printController.completionHandler)(printController, false, nil)
		XCTAssertFalse(viewModel.needsSaveReminder)
	}

	func testPrintoutContainsRecoveryKeyAndVaultName() throws {
		let printController = PrintControllerSpy()
		createViewModel(remindsToSave: true, pasteboard: .general, printController: printController).printRecoveryKey()

		let pageRenderer = A4PageRenderer()
		try pageRenderer.addPrintFormatter(XCTUnwrap(printController.printFormatter), startingAtPageAt: 0)
		let pdf = UIGraphicsPDFRenderer(bounds: pageRenderer.paperRect).pdfData { context in
			context.beginPage()
			pageRenderer.drawPage(at: 0, in: pageRenderer.paperRect)
		}
		let printout = try XCTUnwrap(PDFDocument(data: pdf)?.string)
		XCTAssert(printout.contains("ad at assume"))
		XCTAssert(printout.contains("Vault"))
	}

	func testNoSaveReminderUnlessRequested() {
		let viewModel = createViewModel(remindsToSave: false, pasteboard: .general)
		XCTAssertFalse(viewModel.needsSaveReminder)
	}

	func testFooterMentionsResetOnlyIfPossible() {
		XCTAssertEqual(LocalizedString.getValue("recoveryKey.footer"), createViewModel(remindsToSave: false, canResetPassword: true, pasteboard: .general).footer)
		XCTAssertEqual(LocalizedString.getValue("recoveryKey.footer.notResettable"), createViewModel(remindsToSave: false, canResetPassword: false, pasteboard: .general).footer)
	}

	private let entry = PasswordManagerEntry.recoveryKey(vaultName: "Vault", vaultID: "3F2A")

	private func createViewModel(remindsToSave: Bool, canResetPassword: Bool = true, pasteboard: UIPasteboard, printController: UIPrintInteractionController = .shared, passwordSaver: PasswordSaving = PasswordSaverMock()) -> RecoveryKeyViewModel {
		return withDependencies {
			$0.passwordSaver = passwordSaver
		} operation: {
			RecoveryKeyViewModel(vaultName: "Vault", recoveryKey: "ad at assume", passwordManagerEntry: entry, doneButtonTitle: "Next", remindsToSave: remindsToSave, canResetPassword: canResetPassword, pasteboard: pasteboard, printController: printController)
		}
	}
}

/// @unchecked Sendable: test double, never touched concurrently
private final class PasteboardSpy: UIPasteboard, @unchecked Sendable {
	private(set) var expirationDate: Date?

	override func setObjects(_ objects: [any NSItemProviderWriting], localOnly: Bool, expirationDate: Date?) {
		self.expirationDate = expirationDate
	}
}

/// @unchecked Sendable: test double, never touched concurrently
private final class PrintControllerSpy: UIPrintInteractionController, @unchecked Sendable {
	private(set) var completionHandler: UIPrintInteractionController.CompletionHandler?

	override func present(animated: Bool, completionHandler: UIPrintInteractionController.CompletionHandler? = nil) -> Bool {
		self.completionHandler = completionHandler
		return true
	}
}

private final class A4PageRenderer: UIPrintPageRenderer {
	override var paperRect: CGRect {
		return CGRect(x: 0, y: 0, width: 595, height: 842)
	}

	override var printableRect: CGRect {
		return paperRect
	}
}
