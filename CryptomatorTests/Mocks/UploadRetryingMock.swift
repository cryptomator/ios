//
//  UploadRetryingMock.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import FileProvider
import Foundation
import os
import XCTest
@testable import Cryptomator

/// @unchecked Sendable: mutable state guarded by `state`
final class UploadRetryingMock: UploadRetrying, @unchecked Sendable {
	struct State {
		/// `nil` never replies, as a hung service does.
		var summary: UploadSummary?
		/// Each replaces the summary before a call.
		var nextSummaries = [UploadSummary]()
		/// Replaces the summary after a call to continue with these options.
		var summaryAfterContinuing: ((UploadContinuationOptions) -> UploadSummary?)?
		var summaryCallsCount = 0
		var continuations = [UploadContinuationOptions]()
		/// By the calls in their order. A value of `nil` stands for an unknown number, and a missing one never replies.
		var unsentFiles = [Int?]()
	}

	let serviceName = NSFileProviderServiceName.uploadRetryingService
	private let state: OSAllocatedUnfairLock<State>

	init(summary: UploadSummary? = nil, unsentFiles: [Int?] = []) {
		self.state = OSAllocatedUnfairLock(uncheckedState: State(summary: summary, unsentFiles: unsentFiles))
	}

	func configure<T>(_ body: (inout State) -> T) -> T {
		return state.withLockUnchecked { body(&$0) }
	}

	func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
		throw MockError.notMocked
	}

	func retryUpload(for itemIdentifiers: [NSFileProviderItemIdentifier], reply: @escaping (Error?) -> Void) {
		reply(MockError.notMocked)
	}

	func getCurrentFractionalUploadProgress(for itemIdentifier: NSFileProviderItemIdentifier, reply: @escaping (NSNumber?) -> Void) {
		reply(nil)
	}

	func continueUploads(withOptions options: Int, reply: @escaping (Error?) -> Void) {
		configure { state in
			let options = UploadContinuationOptions(rawValue: options)
			state.continuations.append(options)
			if let summary = state.summaryAfterContinuing?(options) {
				state.summary = summary
			}
		}
		reply(nil)
	}

	func getUploadSummary(reply: @escaping (Data?) -> Void) {
		let summary = configure { state in
			state.summaryCallsCount += 1
			if !state.nextSummaries.isEmpty {
				state.summary = state.nextSummaries.removeFirst()
			}
			return state.summary
		}
		if let summary {
			reply(try? JSONEncoder().encode(summary))
		}
	}

	func countUnsentFiles(reply: @escaping (NSNumber?) -> Void) {
		let count = configure { $0.unsentFiles.isEmpty ? Int??.none : .some($0.unsentFiles.removeFirst()) }
		if let count {
			reply(count as NSNumber?)
		}
	}
}

@MainActor
extension XCTestCase {
	func setUnsentFilesReplyTimeout(_ timeout: Duration) {
		let replyTimeout = UnsentFiles.replyTimeout
		UnsentFiles.replyTimeout = timeout
		addTeardownBlock { @MainActor in
			UnsentFiles.replyTimeout = replyTimeout
		}
	}
}
