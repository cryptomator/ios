//
//  UploadRetryingServiceSource.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 03.05.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import FileProvider
import Foundation
import GRDB

public class UploadRetryingServiceSource: ServiceSource, UploadRetrying {
	private let adapterManager: FileProviderAdapterProviding
	private let domain: NSFileProviderDomain
	private let notificator: FileProviderNotificatorType
	private let dbPath: URL
	private let localURLProvider: LocalURLProviderType
	private let progressManager: ProgressManagerType
	private let taskRegistrator: SessionTaskRegistrator
	private let uploadTimeKeeper: UploadTimeKeeper
	private let databaseHelper: DatabaseHelping
	private let providerIdentifier: String
	/// Kept open between the summaries, because the app reads one every second.
	private lazy var database = Result { try databaseHelper.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier) }

	public convenience init(domain: NSFileProviderDomain, notificator: FileProviderNotificatorType, dbPath: URL, delegate: LocalURLProviderType, taskRegistrator: SessionTaskRegistrator) {
		self.init(domain: domain,
		          notificator: notificator,
		          dbPath: dbPath,
		          delegate: delegate,
		          adapterManager: FileProviderAdapterManager.shared,
		          taskRegistrator: taskRegistrator)
	}

	init(domain: NSFileProviderDomain, notificator: FileProviderNotificatorType, dbPath: URL, delegate: LocalURLProviderType, adapterManager: FileProviderAdapterProviding = FileProviderAdapterManager.shared, progressManager: ProgressManagerType = InMemoryProgressManager.shared, taskRegistrator: SessionTaskRegistrator, uploadTimeKeeper: UploadTimeKeeper = .shared, databaseHelper: DatabaseHelping = DatabaseHelper.default, providerIdentifier: String = NSFileProviderManager.default.providerIdentifier) {
		self.domain = domain
		self.notificator = notificator
		self.dbPath = dbPath
		self.localURLProvider = delegate
		self.adapterManager = adapterManager
		self.progressManager = progressManager
		self.taskRegistrator = taskRegistrator
		self.uploadTimeKeeper = uploadTimeKeeper
		self.databaseHelper = databaseHelper
		self.providerIdentifier = providerIdentifier
		super.init(serviceName: .uploadRetryingService, exportedInterface: NSXPCInterface(with: UploadRetrying.self))
	}

	public func retryUpload(for itemIdentifiers: [NSFileProviderItemIdentifier], reply: @escaping (Error?) -> Void) {
		let adapter: FileProviderAdapterType
		do {
			adapter = try adapterManager.getAdapter(forDomain: domain,
			                                        dbPath: dbPath,
			                                        delegate: localURLProvider,
			                                        notificator: notificator,
			                                        taskRegistrator: taskRegistrator)
		} catch {
			reply(XPCErrorHelper.bridgeError(error))
			return
		}
		for itemIdentifier in itemIdentifiers {
			adapter.retryUpload(for: itemIdentifier)
		}
		reply(nil)
	}

	public func getCurrentFractionalUploadProgress(for itemIdentifier: NSFileProviderItemIdentifier, reply: @escaping (NSNumber?) -> Void) {
		let progress = progressManager.getProgress(for: itemIdentifier)
		reply(progress?.fractionCompleted as NSNumber?)
	}

	public func continueUploads(withOptions options: Int, reply: @escaping (Error?) -> Void) {
		let isUnlocked = adapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier)
		do {
			let adapter: FileProviderAdapterType
			if isUnlocked, let cachedAdapter = adapterManager.cachedAdapter(forDomainIdentifier: domain.identifier) {
				adapter = cachedAdapter
			} else {
				adapter = try adapterManager.getAdapter(forDomain: domain, dbPath: dbPath, delegate: localURLProvider, notificator: notificator, taskRegistrator: taskRegistrator)
			}
			adapter.continueUploads(UploadContinuationOptions(rawValue: options))
			reply(nil)
		} catch {
			reply(XPCErrorHelper.bridgeError(error))
		}
	}

	public func getUploadSummary(reply: @escaping (Data?) -> Void) {
		let isUnlocked = adapterManager.vaultIsUnlocked(domainIdentifier: domain.identifier)
		// nonisolated(unsafe): XPC reply block, invoked once from any thread
		nonisolated(unsafe) let reply = reply
		// nonisolated(unsafe): only the main actor uses `database`
		nonisolated(unsafe) let serviceSource = self
		// On the main actor, so that no upload starts or ends between the two looks.
		DispatchQueue.main.async {
			do {
				try reply(JSONEncoder().encode(serviceSource.makeUploadSummary(isUnlocked: isUnlocked)))
			} catch {
				DDLogError("Reading the uploads of vault \(serviceSource.domain.identifier.rawValue) failed with \(error)")
				reply(nil)
			}
		}
	}

	@MainActor
	private func makeUploadSummary(isUnlocked: Bool) throws -> UploadSummary {
		let scheduledProgress = uploadTimeKeeper.scheduledProgress(in: domain.identifier)
		var summary = UploadSummary(isUnlocked: isUnlocked, scheduledCount: scheduledProgress.count, scheduledProgress: scheduledProgress.values.reduce(0, +))
		// An item that a pending deletion hides is left to that deletion.
		let taskRecords = try database.get().read { db in
			try UploadTaskRecord.fetchAll(db).filter { try scheduledProgress[$0.correspondingItem] == nil && !DeletionTaskDBManager.hasPendingDeletion(onItemOrAncestorOf: $0.correspondingItem, in: db) }
		}
		summary.pausedCount = taskRecords.count { $0.isPaused }
		summary.lostConnectionCount = taskRecords.count { $0.failed(with: .serverUnreachable) }
		summary.abandonedCount = taskRecords.count { $0.uploadErrorCode == nil }
		return summary
	}

	public func countUnsentFiles(reply: @escaping (NSNumber?) -> Void) {
		do {
			let database = try databaseHelper.getMigratedDB(at: dbPath, purposeIdentifier: providerIdentifier)
			let storageFolder = StorageFolder(databaseURL: dbPath)
			let fileManagerHelper = CachedFileManagerHelper(fileCoordinatorPurposeIdentifier: providerIdentifier)
			// A save can have no entry yet.
			let unreadableIDs = try CachedFileDBManager(database: database, fileManagerHelper: fileManagerHelper, storageFolder: storageFolder).trackFilesOnDisk()
			guard unreadableIDs.isEmpty else {
				reply(nil)
				return
			}
			let uploadTaskManager = UploadTaskDBManager(database: database, itemMetadataManager: ItemMetadataDBManager(database: database))
			try reply(uploadTaskManager.getIDsOfUnsentFiles().count as NSNumber)
		} catch {
			DDLogError("Counting the unsent files of vault \(domain.identifier.rawValue) failed with \(error)")
			reply(nil)
		}
	}
}
