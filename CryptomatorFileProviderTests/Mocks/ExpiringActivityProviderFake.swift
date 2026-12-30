//
//  ExpiringActivityProviderFake.swift
//  CryptomatorFileProviderTests
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation
@testable import CryptomatorFileProvider

@MainActor
final class ExpiringActivityProviderFake: ExpiringActivityProviding {
	private final class Activity: ExpiringActivity {
		let onExpiration: @MainActor () -> Void
		private(set) var hasEnded = false

		init(onExpiration: @escaping @MainActor () -> Void) {
			self.onExpiration = onExpiration
		}

		func end() {
			hasEnded = true
		}
	}

	nonisolated init() {}

	private var activities = [Activity]()
	var refusesActivities = false

	var requestCount: Int {
		return activities.count
	}

	var runningCount: Int {
		return activities.count { !$0.hasEnded }
	}

	func beginActivity(onExpiration: @escaping @MainActor () -> Void) -> ExpiringActivity {
		let activity = Activity(onExpiration: onExpiration)
		activities.append(activity)
		if refusesActivities {
			DispatchQueue.main.async {
				onExpiration()
			}
		}
		return activity
	}

	/// iOS ends all activities of a process at the same time.
	func expire() {
		for activity in activities where !activity.hasEnded {
			activity.onExpiration()
		}
	}
}
