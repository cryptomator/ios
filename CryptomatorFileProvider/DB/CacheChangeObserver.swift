//
//  CacheChangeObserver.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 26.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import GRDB

/// Observes the upload tasks as well, because a file with a pending or failed upload doesn't count towards the cache size.
final class CacheChangeObserver: TransactionObserver {
	private var hasChanges = false

	func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
		return [LocalCachedFileInfo.databaseTableName, OtherLocalFile.databaseTableName, UploadTaskRecord.databaseTableName].contains(eventKind.tableName)
	}

	func databaseDidChange(with event: DatabaseEvent) {
		hasChanges = true
		stopObservingDatabaseChangesUntilNextTransaction()
	}

	func databaseDidCommit(_ db: Database) {
		if hasChanges {
			CacheChangeNotification.post()
		}
		hasChanges = false
	}

	func databaseDidRollback(_ db: Database) {
		hasChanges = false
	}
}
