//
//  ExpiringActivity.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

@MainActor
protocol ExpiringActivity: AnyObject {
	func end()
}

protocol ExpiringActivityProviding: Sendable {
	/// - Parameter onExpiration: Called at most once and not before this function returned, also if iOS refuses the activity. The process is suspended a few seconds later.
	@MainActor
	func beginActivity(onExpiration: @escaping @MainActor () -> Void) -> ExpiringActivity
}

struct ProcessActivityProvider: ExpiringActivityProviding {
	var performExpiringActivity: @Sendable (_ reason: String, _ block: @escaping @Sendable (_ isExpired: Bool) -> Void) -> Void = { ProcessInfo.processInfo.performExpiringActivity(withReason: $0, using: $1) }

	func beginActivity(onExpiration: @escaping @MainActor () -> Void) -> ExpiringActivity {
		let activity = ProcessActivity()
		performExpiringActivity("Finishing changes in a vault") { isExpired in
			guard isExpired else {
				activity.waitUntilEnd()
				return
			}
			// iOS counts on everything being wound up once this block returns.
			DispatchQueue.main.sync {
				MainActor.assumeIsolated {
					guard !activity.hasEnded else {
						return
					}
					onExpiration()
					activity.end()
				}
			}
		}
		return activity
	}
}

@MainActor
private final class ProcessActivity: ExpiringActivity {
	private(set) var hasEnded = false
	private nonisolated let semaphore = DispatchSemaphore(value: 0)

	func end() {
		guard !hasEnded else {
			return
		}
		hasEnded = true
		semaphore.signal()
	}

	/// The activity lasts as long as its block runs.
	nonisolated func waitUntilEnd() {
		semaphore.wait()
	}
}
