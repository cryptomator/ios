//
//  ErrorMapperTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 01.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import os
import XCTest
@testable import CryptomatorFileProvider

@MainActor
class ErrorMapperTests: XCTestCase {
	func testMapCloudProviderErrors() async {
		await compareCloudProviderErrorMapping(for: .itemNotFound, expectedMappedError: NSFileProviderError(.noSuchItem) as Error)
		await compareCloudProviderErrorMapping(for: .itemAlreadyExists, expectedMappedError: NSFileProviderError(.filenameCollision) as Error)
		await compareCloudProviderErrorMapping(for: .parentFolderDoesNotExist, expectedMappedError: NSFileProviderError(.noSuchItem) as Error)
		await compareCloudProviderErrorMapping(for: .pageTokenInvalid, expectedMappedError: NSFileProviderError(.syncAnchorExpired) as Error)
		await compareCloudProviderErrorMapping(for: .quotaInsufficient, expectedMappedError: NSFileProviderError(.insufficientQuota) as Error)
		await compareCloudProviderErrorMapping(for: .unauthorized, expectedMappedError: NSFileProviderError(.notAuthenticated) as Error)
		await compareCloudProviderErrorMapping(for: .noInternetConnection, expectedMappedError: NSFileProviderError(.serverUnreachable) as Error)
		await compareCloudProviderErrorMapping(for: .invalidPath, expectedMappedError: NSFileProviderError(.noSuchItem) as Error)
	}

	func testInvalidPathIsNotLoggedAsProgrammingError() async {
		let logger = RecordingLogger()
		DDLog.add(logger)
		defer {
			DDLog.remove(logger)
		}
		await compareCloudProviderErrorMapping(for: .invalidPath, expectedMappedError: NSFileProviderError(.noSuchItem) as Error)
		DDLog.flushLog()
		let messages = logger.messages
		XCTAssert(messages.contains { $0.contains("invalidPath") }, "No line names the error: \(messages)")
		XCTAssertFalse(messages.contains { $0.contains("programming error") })
	}

	func testPartialFailureErrorsPassThrough() async {
		for error in [CloudProviderError.deletionIncomplete, .moveCompletedWithSourceRemaining, .uploadSourceSizeMismatch] {
			await XCTAssertThrowsAsyncError(try await executeWorkflow(with: error)) { actualError in
				XCTAssertEqual(error, actualError as? CloudProviderError)
			}
		}
	}

	func testCancellationErrorPassesThrough() async {
		await XCTAssertThrowsAsyncError(try await executeWorkflow(with: CancellationError())) { error in
			XCTAssert(error is CancellationError, "Expected CancellationError, got: \(error)")
		}
	}

	func testUnauthorizedErrorReportsSignInRequired() async {
		let signInRequiredCount = OSAllocatedUnfairLock(initialState: 0)
		await XCTAssertThrowsAsyncError(try await executeWorkflow(with: CloudProviderError.unauthorized, signInRequired: { signInRequiredCount.withLock { $0 += 1 } })) { mappedError in
			XCTAssertEqual(NSFileProviderError(.notAuthenticated) as NSError, mappedError as NSError)
		}
		XCTAssertEqual(1, signInRequiredCount.withLock { $0 })
	}

	func testOtherErrorsDoNotReportSignInRequired() async {
		// A locked vault throws `notAuthenticated` itself, which says nothing about the credential.
		for error in [CloudProviderError.itemNotFound, NSFileProviderError(.notAuthenticated)] as [Error] {
			let signInRequiredCount = OSAllocatedUnfairLock(initialState: 0)
			await XCTAssertThrowsAsyncError(try await executeWorkflow(with: error, signInRequired: { signInRequiredCount.withLock { $0 += 1 } }))
			XCTAssertEqual(0, signInRequiredCount.withLock { $0 })
		}
	}

	func compareErrorMapping(for error: Error, expectedMappedError: Error) async {
		await XCTAssertThrowsAsyncError(try await executeWorkflow(with: error), "Workflow succeeded, although expected mapped error: \(expectedMappedError) for original error: \(error)") { actualMappedError in
			XCTAssertEqual(expectedMappedError as NSError, actualMappedError as NSError)
		}
	}

	func compareCloudProviderErrorMapping(for error: CloudProviderError, expectedMappedError: Error) async {
		await compareErrorMapping(for: error, expectedMappedError: expectedMappedError)
	}

	func executeWorkflow(with error: Error, signInRequired: (@Sendable () -> Void)? = nil) async throws {
		let workflowMock = WorkflowMiddlewareMock<Void> { _ in
			throw error
		}
		let errorMapper = ErrorMapper<Void>(signInRequired: signInRequired)
		errorMapper.setNext(workflowMock.eraseToAnyWorkflowMiddleware())
		try await errorMapper.execute(task: DummyTask())
	}

	// MARK: - Helpers

	private struct DummyTask: CloudTask {
		var itemMetadata: ItemMetadata {
			fatalError("not implemented")
		}

		var cloudPath: CloudPath {
			fatalError("not implemented")
		}
	}
}

/// @unchecked Sendable: the only state it adds, `recordedMessages`, is an `OSAllocatedUnfairLock`
private final class RecordingLogger: DDAbstractLogger, @unchecked Sendable {
	private let recordedMessages = OSAllocatedUnfairLock(initialState: [String]())

	var messages: [String] {
		recordedMessages.withLock { $0 }
	}

	override func log(message logMessage: DDLogMessage) {
		recordedMessages.withLock { $0.append(logMessage.message) }
	}
}
