//
//  UploadKeeper.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation
import UIKit

/// The uploads of a vault that the open app helps to finish.
struct PendingUploads: Equatable {
	let count: Int
	/// How many have been pending since the last time there were none.
	let totalCount: Int
	/// The share of `totalCount` that is done, from 0 to 1.
	let progress: Double
	let isUploading: Bool
	var isVaultUnlocked: Bool

	var countText: String {
		return String.localizedStringWithFormat(LocalizedString.getValue("vaultList.cell.uploadsLeft"), count)
	}
}

/**
 Lets the File Provider extension finish uploads that need a running process while the app is open, and continues those that the extension had to pause.

 The connection keeps iOS from suspending the extension, so it is held as long as uploads run or can be continued.
 */
@MainActor
final class UploadKeeper {
	struct Intervals {
		var poll = Duration.seconds(1)
		var lostConnection = Duration.seconds(30)
		var reconnection = Duration.seconds(2)
		var reply = Duration.seconds(10)
		var nextLook = Duration.seconds(30)
	}

	static let shared = UploadKeeper()

	/// By vault UID. Holds no entry for a vault without pending uploads.
	@Published private(set) var pendingUploads = [String: PendingUploads]()

	private let vaultAccountManager: VaultAccountManager
	private let cloudProviderAccountManager: CloudProviderAccountManager
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let intervals: Intervals
	private let isInForeground: () -> Bool
	private var runningVaults = [String: Task<Void, Never>]()
	/// What the screens were told last, by account UID. Outlasts the tasks in `runningVaults`, because the extension can change an account's marker while none runs.
	private var serverKeyChanges = [String: Bool]()
	private var subscriber: AnyCancellable?
	private var nextLook: Task<Void, Never>?
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	init(vaultAccountManager: VaultAccountManager = VaultAccountDBManager.shared,
	     cloudProviderAccountManager: CloudProviderAccountManager = CloudProviderAccountDBManager.shared,
	     signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(),
	     intervals: Intervals = Intervals(),
	     isInForeground: @escaping () -> Bool = { UIApplication.shared.applicationState != .background }) {
		self.vaultAccountManager = vaultAccountManager
		self.cloudProviderAccountManager = cloudProviderAccountManager
		self.signInStatusManager = signInStatusManager
		self.intervals = intervals
		self.isInForeground = isInForeground
		// The app also sets and clears the marker itself.
		self.subscriber = NotificationCenter.default.publisher(for: .accountAccessWasDenied).merge(with: NotificationCenter.default.publisher(for: .accountAccessDidRecover)).sink { [weak self] notification in
			guard let self, let accountUID = notification.object as? String else {
				return
			}
			serverKeyChanges[accountUID] = signInStatusManager.isServerKeyChanged(forAccountUID: accountUID)
		}
	}

	/// Call it whenever the app becomes active.
	func start() {
		do {
			for vaultAccount in try vaultAccountManager.getAllAccounts() where runningVaults[vaultAccount.vaultUID] == nil {
				guard try cloudProviderAccountManager.getAccount(for: vaultAccount.delegateAccountUID).cloudProviderType.uploadsNeedRunningProcess else {
					continue
				}
				runningVaults[vaultAccount.vaultUID] = Task {
					await finishUploads(of: vaultAccount)
					runningVaults[vaultAccount.vaultUID] = nil
				}
			}
		} catch {
			DDLogError("Looking for vaults with pending uploads failed with error: \(error)")
		}
		// Beside the app, Files can start or pause an upload, or unlock a vault, without another activation.
		nextLook?.cancel()
		nextLook = Task { [weak self, intervals] in
			guard (try? await Task.sleep(for: intervals.nextLook)) != nil, let self, isInForeground() else {
				return
			}
			start()
		}
	}

	private func finishUploads(of vaultAccount: VaultAccount) async {
		var connection: XPC<UploadRetrying>?
		var lastReconnection: ContinuousClock.Instant?
		var quietSummaryCount = 0
		defer {
			connection.map(fileProviderConnector.invalidateXPC)
		}
		while vaultExists(withUID: vaultAccount.vaultUID) {
			reportServerKeyChange(of: vaultAccount)
			do {
				let openConnection: XPC<UploadRetrying>
				if let connection {
					openConnection = connection
				} else {
					openConnection = try await connect(toVaultWithUID: vaultAccount.vaultUID)
					connection = openConnection
				}
				let summary = try await getSummary(from: openConnection)
				publish(summary, forVaultUID: vaultAccount.vaultUID)

				var options = Self.optionsForUploadsThatWait(in: summary)
				if summary.lostConnectionCount > 0, lastReconnection.map({ $0.duration(to: .now) >= intervals.lostConnection }) ?? true {
					options.insert(.lostConnection)
					lastReconnection = .now
				}
				if !options.isEmpty {
					try await continueUploads(options, through: openConnection)
				}

				let waitingCount = summary.pausedCount + summary.abandonedCount + (isInForeground() ? summary.lostConnectionCount : 0)
				let isQuiet = summary.scheduledCount == 0 && (waitingCount == 0 || !summary.isUnlocked)
				quietSummaryCount = isQuiet ? quietSummaryCount + 1 : 0
				// The first one can fall between a finished upload and one that it releases, or before the vault unlocked itself.
				if quietSummaryCount == 2 {
					return
				}
				try? await Task.sleep(for: intervals.poll)
			} catch {
				DDLogError("The connection for the uploads of vault \(vaultAccount.vaultUID) broke with error: \(error)")
				connection.map(fileProviderConnector.invalidateXPC)
				connection = nil
				try? await Task.sleep(for: intervals.reconnection)
				guard isInForeground() else {
					return
				}
			}
		}
		pendingUploads[vaultAccount.vaultUID] = nil
	}

	/// Leaves out those that lost the connection, because they have to wait between two tries.
	private static func optionsForUploadsThatWait(in summary: UploadSummary) -> UploadContinuationOptions {
		var options = UploadContinuationOptions()
		if summary.pausedCount > 0 {
			options.formUnion([.outOfTime, .needsOpenApp])
		}
		if summary.abandonedCount > 0 {
			options.insert(.abandoned)
		}
		return options
	}

	private func vaultExists(withUID vaultUID: String) -> Bool {
		do {
			_ = try vaultAccountManager.getAccount(with: vaultUID)
			return true
		} catch CloudProviderAccountError.accountNotFoundError {
			return false
		} catch {
			DDLogError("Looking for vault \(vaultUID) failed with error: \(error)")
			return true
		}
	}

	private func publish(_ summary: UploadSummary, forVaultUID vaultUID: String) {
		let previousUploads = pendingUploads[vaultUID]
		let remainingCount = summary.remainingCount
		guard remainingCount > 0 else {
			// Once more with the last lock state, which the screens take from the uploads.
			if let previousUploads, previousUploads.isVaultUnlocked != summary.isUnlocked {
				pendingUploads[vaultUID]?.isVaultUnlocked = summary.isUnlocked
			}
			if previousUploads != nil {
				pendingUploads[vaultUID] = nil
			}
			return
		}
		let totalCount = previousUploads.map { $0.totalCount + max(0, remainingCount - $0.count) } ?? remainingCount
		let progress = (Double(totalCount - remainingCount) + summary.scheduledProgress) / Double(totalCount)
		let uploads = PendingUploads(count: remainingCount, totalCount: totalCount, progress: progress, isUploading: summary.scheduledCount > 0, isVaultUnlocked: summary.isUnlocked)
		if previousUploads != uploads {
			pendingUploads[vaultUID] = uploads
		}
	}

	/// The extension only changes the account's marker, which the app doesn't notice on its own.
	private func reportServerKeyChange(of vaultAccount: VaultAccount) {
		let isChanged = signInStatusManager.isServerKeyChanged(forAccountUID: vaultAccount.delegateAccountUID)
		if let wasChanged = serverKeyChanges.updateValue(isChanged, forKey: vaultAccount.delegateAccountUID), wasChanged != isChanged {
			NotificationCenter.default.post(name: isChanged ? .accountAccessWasDenied : .accountAccessDidRecover, object: vaultAccount.delegateAccountUID)
		}
	}

	// MARK: - Connection

	private func connect(toVaultWithUID vaultUID: String) async throws -> XPC<UploadRetrying> {
		let result = OneShotSignal<Void>()
		var connection: XPC<UploadRetrying>?
		var isLate = false
		let connector = fileProviderConnector
		Task {
			do {
				let xpc: XPC<UploadRetrying> = try await connector.getXPC(serviceName: .uploadRetryingService, domainIdentifier: NSFileProviderDomainIdentifier(vaultUID))
				guard !isLate else {
					connector.invalidateXPC(xpc)
					return
				}
				connection = xpc
				result.fulfill(())
			} catch {
				result.reject(error)
			}
		}
		do {
			try await waitForReply(result)
		} catch {
			isLate = true
			throw error
		}
		guard let connection else {
			throw UploadKeeperError.noReply
		}
		return connection
	}

	private func getSummary(from connection: XPC<UploadRetrying>) async throws -> UploadSummary {
		let reply = OneShotSignal<Data?>()
		connection.proxy(onError: { reply.reject($0) }).getUploadSummary { reply.fulfill($0) }
		guard let data = try await waitForReply(reply) else {
			throw UploadKeeperError.noSummary
		}
		return try JSONDecoder().decode(UploadSummary.self, from: data)
	}

	/// A vault that stays locked refuses, which the next summary shows as well.
	private func continueUploads(_ options: UploadContinuationOptions, through connection: XPC<UploadRetrying>) async throws {
		let reply = OneShotSignal<Void>()
		connection.proxy(onError: { reply.reject($0) }).continueUploads(withOptions: options.rawValue) { _ in reply.fulfill(()) }
		try await waitForReply(reply)
	}

	@discardableResult
	private func waitForReply<Value: Sendable>(_ reply: OneShotSignal<Value>) async throws -> Value {
		let deadline = Task { [timeout = intervals.reply] in
			try await Task.sleep(for: timeout)
			reply.reject(UploadKeeperError.noReply)
		}
		defer {
			deadline.cancel()
		}
		return try await reply.value
	}
}

private enum UploadKeeperError: Error {
	case noReply
	case noSummary
}
