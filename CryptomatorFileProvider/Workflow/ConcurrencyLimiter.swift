//
//  ConcurrencyLimiter.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 12.10.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Foundation

/// Queues work beyond the limit in FIFO order instead of blocking a thread.
@MainActor
final class ConcurrencyLimiter {
	private let label: String
	private let maxConcurrentOperations: Int
	private var inFlightOperations = 0
	private var waitingAcquisitions = [(id: UUID, continuation: CheckedContinuation<Void, Error>)]()

	nonisolated init(label: String, maxConcurrentOperations: Int) {
		self.label = label
		self.maxConcurrentOperations = maxConcurrentOperations
	}

	func withPermit<Value>(_ work: @MainActor () async throws -> Value) async throws -> Value {
		try await acquire()
		defer { release() }
		try Task.checkCancellation()
		return try await work()
	}

	private func acquire() async throws {
		if inFlightOperations < maxConcurrentOperations {
			inFlightOperations += 1
		} else {
			let id = UUID()
			try await withTaskCancellationHandler {
				try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
					if Task.isCancelled {
						continuation.resume(throwing: CancellationError())
					} else {
						waitingAcquisitions.append((id: id, continuation: continuation))
					}
				}
			} onCancel: {
				Task { @MainActor in
					self.cancelAcquisition(id)
				}
			}
		}
		DDLogDebug("\(label): acquired permit, \(inFlightOperations) in flight")
	}

	private func cancelAcquisition(_ id: UUID) {
		guard let index = waitingAcquisitions.firstIndex(where: { $0.id == id }) else {
			return
		}
		waitingAcquisitions.remove(at: index).continuation.resume(throwing: CancellationError())
	}

	private func release() {
		if waitingAcquisitions.isEmpty {
			inFlightOperations -= 1
		} else {
			waitingAcquisitions.removeFirst().continuation.resume()
		}
		DDLogDebug("\(label): released permit, \(inFlightOperations) in flight")
	}
}
