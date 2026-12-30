//
//  UploadRetrying.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 03.05.22.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation

@objc public protocol UploadRetrying: NSFileProviderServiceSource {
	/**
	 Retries the upload for the given item identifiers.
	  */
	func retryUpload(for itemIdentifiers: [NSFileProviderItemIdentifier], reply: @escaping (Error?) -> Void)

	func getCurrentFractionalUploadProgress(for itemIdentifier: NSFileProviderItemIdentifier, reply: @escaping (NSNumber?) -> Void)

	/**
	 Continues uploads that stopped. It doesn't count as a use of the vault, unless the vault is locked and unlocks itself.

	 - Parameter options: The raw value of `UploadContinuationOptions`.
	 */
	func continueUploads(withOptions options: Int, reply: @escaping (Error?) -> Void)

	/// Replies with an encoded `UploadSummary`, or `nil` if it can't be read. Never unlocks the vault.
	func getUploadSummary(reply: @escaping (Data?) -> Void)

	/// Counts the files whose current contents never reached the cloud and would be deleted with the vault. Replies with `nil` if the number is unknown. It can take long, because it can read whole files.
	func countUnsentFiles(reply: @escaping (NSNumber?) -> Void)
}

/// The uploads of a vault whose provider needs a running process.
public struct UploadSummary: Codable, Equatable, Sendable {
	public var isUnlocked: Bool
	/// Uploads that run or wait for their turn.
	public var scheduledCount: Int
	/// The sum of the fractions that the scheduled uploads completed.
	public var scheduledProgress: Double
	public var pausedCount: Int
	public var lostConnectionCount: Int
	public var abandonedCount: Int

	public init(isUnlocked: Bool, scheduledCount: Int = 0, scheduledProgress: Double = 0, pausedCount: Int = 0, lostConnectionCount: Int = 0, abandonedCount: Int = 0) {
		self.isUnlocked = isUnlocked
		self.scheduledCount = scheduledCount
		self.scheduledProgress = scheduledProgress
		self.pausedCount = pausedCount
		self.lostConnectionCount = lostConnectionCount
		self.abandonedCount = abandonedCount
	}

	public var remainingCount: Int {
		return scheduledCount + pausedCount + lostConnectionCount + abandonedCount
	}
}

public extension UploadRetrying {
	func retryUpload(for itemIdentifiers: [NSFileProviderItemIdentifier]) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.retryUpload(for: itemIdentifiers, reply: { error in
				if let error = error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			})
		}
	}

	/**
	 Throws `CancellationError` as soon as the task is cancelled, even while the reply is outstanding.
	 */
	func getCurrentFractionalUploadProgress(for itemIdentifier: NSFileProviderItemIdentifier) async throws -> Double? {
		let fractionalProgress = OneShotSignal<Double?>()
		getCurrentFractionalUploadProgress(for: itemIdentifier, reply: { number in
			fractionalProgress.fulfill(number?.doubleValue)
		})
		return try await fractionalProgress.value
	}
}

/// Which uploads to continue. Those that failed for another reason wait for the user.
public struct UploadContinuationOptions: OptionSet, Sendable {
	public let rawValue: Int

	/// Paused, but another try can finish them.
	public static let outOfTime = UploadContinuationOptions(rawValue: 1 << 0)
	/// Paused, and only the open app gives them enough time.
	public static let needsOpenApp = UploadContinuationOptions(rawValue: 1 << 1)
	public static let lostConnection = UploadContinuationOptions(rawValue: 1 << 2)
	/// Left behind by a process that ended.
	public static let abandoned = UploadContinuationOptions(rawValue: 1 << 3)

	public init(rawValue: Int) {
		self.rawValue = rawValue
	}
}

public extension NSFileProviderServiceName {
	static let uploadRetryingService = NSFileProviderServiceName("org.cryptomator.ios.upload-retrying")
}
