//
//  VaultMoveLeftoverLock.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 30.11.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import Foundation
import os

/**
 Locks folder deletes in a vault while a move may have left leftovers that refer to a moved folder's directory.

 Every folder move holds an entry from before it is dispatched until its outcome is known, so a crash in between leaves the vault locked. The entries of the moves this instance is still running don't lock, because their outcome is not known yet.
 */
final class VaultMoveLeftoverLock: Sendable {
	private let binding: MoveLeftoverLockBinding
	private let manager: MoveLeftoverLockManager
	private let inFlightOperationIDs = OSAllocatedUnfairLock(initialState: Set<String>())

	init(binding: MoveLeftoverLockBinding, manager: MoveLeftoverLockManager = MoveLeftoverLockDBManager()) {
		self.binding = binding
		self.manager = manager
	}

	func isLocked() -> Bool {
		do {
			let operationIDs = try manager.entries(accountUID: binding.accountUID, vaultPath: binding.vaultPath)
			let inFlightOperationIDs = inFlightOperationIDs.withLock { $0 }
			return operationIDs.contains { !inFlightOperationIDs.contains($0) }
		} catch {
			DDLogError("Reading the move leftover locks failed with error: \(error)")
			return true
		}
	}

	func beginFolderMove() throws -> String {
		let operationID = try manager.addEntry(accountUID: binding.accountUID, vaultPath: binding.vaultPath)
		inFlightOperationIDs.withLock { _ = $0.insert(operationID) }
		return operationID
	}

	func endFolderMove(_ operationID: String, leftoversRemain: Bool) {
		inFlightOperationIDs.withLock { _ = $0.remove(operationID) }
		guard !leftoversRemain else {
			return
		}
		do {
			try manager.removeEntry(operationID: operationID, accountUID: binding.accountUID, vaultPath: binding.vaultPath)
		} catch {
			DDLogError("Removing the move leftover lock \(operationID) failed with error: \(error), so it stays in place")
		}
	}

	/// A cached file can be a folder with the same shortened name in the cloud, so its leftovers lock as well.
	func recordFileMoveLeftovers() {
		do {
			_ = try manager.addEntry(accountUID: binding.accountUID, vaultPath: binding.vaultPath)
		} catch {
			DDLogError("Adding a move leftover lock for a file move failed with error: \(error)")
		}
	}
}

enum MoveLeftoverLockError: Error, LocalizedError {
	case folderDeletionLocked(name: String)

	var errorDescription: String? {
		switch self {
		case let .folderDeletionLocked(name):
			return String(format: LocalizedString.getValue("fileProvider.error.moveLeftoverLock"), name)
		}
	}
}
