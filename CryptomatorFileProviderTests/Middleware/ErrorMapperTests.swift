//
//  ErrorMapperTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 01.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import os
import XCTest
@testable import CryptomatorCommonCore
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
		let logger = CapturingLogger()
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

	func testChangedServerKeyIsReportedAndLooksLikeADeniedLogin() async {
		let reports = OSAllocatedUnfairLock(initialState: [String]())
		await XCTAssertThrowsAsyncError(try await executeWorkflow(with: serverKeyChangedErrorMock, signInRequired: { reports.withLock { $0.append("sign in") } }, serverKeyChanged: { reports.withLock { $0.append("key") } })) { mappedError in
			XCTAssertEqual(NSFileProviderError(.notAuthenticated) as NSError, mappedError as NSError)
		}
		XCTAssertEqual(["key"], reports.withLock { $0 })
	}

	func testFileServerErrorKeepsItsText() async {
		await XCTAssertThrowsAsyncError(try await executeWorkflow(with: SMBError.status(0xC000_0022))) { error in
			XCTAssert(error.isReportedFileServerError)
			XCTAssertEqual(NSCocoaErrorDomain, (error as NSError).domain, "Files drops the text of other domains")
			XCTAssertEqual(LocalizedString.getValue("server.error.permissionDenied"), error.localizedDescription)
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

	func executeWorkflow(with error: Error, signInRequired: (@Sendable () -> Void)? = nil, serverKeyChanged: (@Sendable () -> Void)? = nil) async throws {
		let workflowMock = WorkflowMiddlewareMock<Void> { _ in
			throw error
		}
		let errorMapper = ErrorMapper<Void>(signInRequired: signInRequired, serverKeyChanged: serverKeyChanged)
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
