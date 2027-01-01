//
//  CloudTask.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 18.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

protocol CloudTask {
	var itemMetadata: ItemMetadata { get }
	/// The path that the task was created with. A pending move can still end differently, so an upload, a download, a folder creation and a listing get a new path once they hold their locks, see `CloudPositionResolver`. A move and a deletion look up the path themselves.
	var cloudPath: CloudPath { get }
	var onlineCollisionDisposition: OnlineCollisionDisposition { get }
}

extension CloudTask {
	var onlineCollisionDisposition: OnlineCollisionDisposition {
		return .renameAndRetry
	}
}

/**
 Whether a task may be renamed when the cloud reports that its path is already taken.

 A component inside an imported package may not: its name is user data that a manifest or an internal reference can depend on,
 so an interior collision has to fail the import instead.
 */
enum OnlineCollisionDisposition {
	case renameAndRetry
	case fail
}
