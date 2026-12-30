//
//  UploadTimeKeeper.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import FileProvider
import Foundation
import os

/**
 Gets the extension time to finish the uploads of vaults whose provider can't hand them to the system, and pauses those that don't finish in time.

 Every upload record of such a vault has an upload that is scheduled here, has an error, which is a pause or a failure, or is abandoned, because the process ended.
 */
@MainActor
final class UploadTimeKeeper {
	nonisolated static let shared = UploadTimeKeeper()
	/// iOS gives the extension about 30 s.
	static let expectedRunningTime = Duration.seconds(25)

	let now: @Sendable () -> ContinuousClock.Instant
	private let activityProvider: ExpiringActivityProviding
	private var scheduledUploads = [ScheduledUpload]()
	private var runningChangeCount = 0
	private lazy var uploadActivity = HeldActivity(provider: activityProvider) { [unowned self] in pauseUploads() }
	private lazy var changeActivity = HeldActivity(provider: activityProvider) {}
	private nonisolated let endingUploadCounts = OSAllocatedUnfairLock(initialState: [NSFileProviderDomainIdentifier: Int]())

	nonisolated init(activityProvider: ExpiringActivityProviding = ProcessActivityProvider(), now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
		self.activityProvider = activityProvider
		self.now = now
	}

	/// Has to be called in the same synchronous stretch that creates the task.
	func didStart(_ upload: ScheduledUpload, in task: Task<Void, Never>) {
		upload.task = task
		scheduledUploads.append(upload)
		uploadActivity.hold()
	}

	func didEnd(_ upload: ScheduledUpload) {
		guard let index = scheduledUploads.firstIndex(where: { $0 === upload }) else {
			endingUploadCounts.withLock { $0[upload.vault.domainIdentifier, default: 1] -= 1 }
			return
		}
		scheduledUploads.remove(at: index)
		if scheduledUploads.isEmpty {
			uploadActivity.giveUp()
		}
	}

	/// A change can't be paused, so it runs on even if iOS gives it no time.
	func performChange<T>(_ change: () async throws -> T) async rethrows -> T {
		runningChangeCount += 1
		changeActivity.hold()
		defer {
			runningChangeCount -= 1
			if runningChangeCount == 0 {
				changeActivity.giveUp()
			}
		}
		return try await change()
	}

	func isScheduled(_ taskRecord: UploadTaskRecord, in domainIdentifier: NSFileProviderDomainIdentifier) -> Bool {
		return scheduledUploads.contains { $0.vault.domainIdentifier == domainIdentifier && $0.taskRecord.isSameAttempt(as: taskRecord) }
	}

	func getAttemptsWithoutScheduledUpload(among taskRecords: [UploadTaskRecord], in domainIdentifier: NSFileProviderDomainIdentifier) -> [UploadTaskRecord] {
		let uploads = Dictionary(grouping: scheduledUploads.filter { $0.vault.domainIdentifier == domainIdentifier }, by: \.taskRecord.correspondingItem)
		return taskRecords.filter { taskRecord in
			!uploads[taskRecord.correspondingItem, default: []].contains { $0.taskRecord.isSameAttempt(as: taskRecord) }
		}
	}

	/// The progress of each item with a scheduled upload.
	func scheduledProgress(in domainIdentifier: NSFileProviderDomainIdentifier) -> [Int64: Double] {
		let uploads = scheduledUploads.filter { $0.vault.domainIdentifier == domainIdentifier }
		return Dictionary(uploads.map { ($0.taskRecord.correspondingItem, $0.progress?.fractionCompleted ?? 0) }, uniquingKeysWith: max)
	}

	/// Whether a cancelled upload can still change the vault. Its record no longer tells, because it already holds the pause.
	nonisolated func hasEndingUploads(in domainIdentifier: NSFileProviderDomainIdentifier) -> Bool {
		return endingUploadCounts.withLock { $0[domainIdentifier, default: 0] > 0 }
	}

	/// Waits for nothing, because an upload that waits for a permit could start meanwhile.
	private func pauseUploads() {
		let uploads = scheduledUploads
		scheduledUploads = []
		uploadActivity.giveUp()
		DDLogInfo("UploadTimeKeeper: pausing \(uploads.count) upload(s), because the time ran out")
		var signals = [() -> Void]()
		for (domainIdentifier, uploads) in Dictionary(grouping: uploads, by: \.vault.domainIdentifier) {
			// Before the pauses are stored, because the maintenance mode then no longer sees these uploads in the database.
			endingUploadCounts.withLock { $0[domainIdentifier, default: 0] += uploads.count }
			let uploadsOfItems = Dictionary(grouping: uploads, by: \.taskRecord.correspondingItem)
			for upload in uploads {
				let needsOpenApp = uploadsOfItems[upload.taskRecord.correspondingItem, default: []].contains { $0.taskRecord.isSameAttempt(as: upload.taskRecord) && $0.needsMoreTimeThanTheExtensionGets }
				upload.pause = needsOpenApp ? .needsOpenApp : .outOfTime
			}
			let vault = uploads[0].vault
			do {
				let pausedItems = try vault.uploadTaskManager.pauseUploads(uploads.map { (taskRecord: $0.taskRecord, error: $0.pause!) })
				signals += pausedItems.map { item in { vault.signalPause(item) } }
			} catch {
				// Each upload stores its pause once it ended.
				DDLogError("UploadTimeKeeper: pausing \(uploads.count) upload(s) in vault \(domainIdentifier.rawValue) failed with \(error)")
			}
		}
		for upload in uploads {
			upload.task?.cancel()
		}
		for signal in signals {
			signal()
		}
	}
}

/// One activity for everything that needs time at the moment. After one that expired, `hold()` asks for another.
@MainActor
private final class HeldActivity {
	private let provider: ExpiringActivityProviding
	private let onExpiration: () -> Void
	private var current: (id: UUID, activity: ExpiringActivity)?

	init(provider: ExpiringActivityProviding, onExpiration: @escaping () -> Void) {
		self.provider = provider
		self.onExpiration = onExpiration
	}

	func hold() {
		guard current == nil else {
			return
		}
		let id = UUID()
		current = (id, provider.beginActivity { [weak self] in self?.didExpire(id) })
	}

	func giveUp() {
		current?.activity.end()
		current = nil
	}

	private func didExpire(_ id: UUID) {
		guard current?.id == id else {
			return
		}
		giveUp()
		onExpiration()
	}
}

/// An upload that runs only while the process does. `UploadTimeKeeper` pauses it before iOS suspends the process.
@MainActor
final class ScheduledUpload {
	enum Transfer {
		case download, upload

		/// The vault provider reports the encryption of an upload as the first 20 % of its progress.
		var fractionBeforeStart: Double {
			switch self {
			case .download:
				return 0
			case .upload:
				return 0.2
			}
		}
	}

	let vault: Vault
	/// The attempt that the upload claimed, or until then the one that it was scheduled for.
	private(set) var taskRecord: UploadTaskRecord
	/// The progress of the item's own upload.
	private(set) var progress: Progress?
	private var claimDate: ContinuousClock.Instant?
	private var transfers = [(progress: Progress, kind: Transfer)]()
	private let timeKeeper: UploadTimeKeeper
	/// Set once the time keeper cancelled the upload.
	fileprivate(set) var pause: UploadPauseError?
	fileprivate var task: Task<Void, Never>?

	struct Vault {
		let domainIdentifier: NSFileProviderDomainIdentifier
		let uploadTaskManager: UploadTaskManager
		let signalPause: @MainActor (ItemMetadata) -> Void
	}

	init(taskRecord: UploadTaskRecord, vault: Vault, timeKeeper: UploadTimeKeeper) {
		self.taskRecord = taskRecord
		self.vault = vault
		self.timeKeeper = timeKeeper
	}

	/// An upload that starts over under another name claims the same attempt again.
	func didClaim(_ taskRecord: UploadTaskRecord, progress: Progress) {
		if claimDate == nil || !self.taskRecord.isSameAttempt(as: taskRecord) {
			claimDate = timeKeeper.now()
			transfers = []
		}
		self.taskRecord = taskRecord
		self.progress = progress
		transfers.append((progress, .upload))
	}

	/// For the transfers that precede the upload of the item itself.
	func makeProgress(for transfer: Transfer) -> Progress {
		let progress = Progress(totalUnitCount: 1)
		transfers.append((progress, transfer))
		return progress
	}

	/// Whether an upload that wasn't cancelled sends the same attempt, so that its state is not this upload's to record.
	var isContinuedByAnotherUpload: Bool {
		return pause != nil && timeKeeper.isScheduled(taskRecord, in: vault.domainIdentifier)
	}

	/// An upload that transferred nothing yet can be faster the next time. One that transferred something in that time needs more time than iOS gives the extension.
	fileprivate var needsMoreTimeThanTheExtensionGets: Bool {
		guard let claimDate, claimDate.duration(to: timeKeeper.now()) >= UploadTimeKeeper.expectedRunningTime else {
			return false
		}
		return transfers.contains { $0.progress.fractionCompleted > $0.kind.fractionBeforeStart }
	}
}
