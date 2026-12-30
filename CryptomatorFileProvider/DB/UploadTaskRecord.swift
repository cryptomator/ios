//
//  UploadTaskRecord.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 01.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import FileProvider
import Foundation
import GRDB

struct UploadTaskRecord: Decodable, FetchableRecord, TableRecord {
	static let databaseTableName = "uploadTasks"
	/// The `baseContentHash` of a placeholder once a name collision was recorded. No file has this hash.
	static let collidedContentHash = ""

	let correspondingItem: Int64
	var lastFailedUploadDate: Date?
	var uploadErrorCode: Int?
	var uploadErrorDomain: String?
	var uploadStartedAt: Date?
	/// `nil` only for an attempt that an app version without attempt IDs started.
	var attemptID: UUID?
	/// The date of the cloud version that the edit is based on. `nil` if it is unknown or the cloud refused the edit. The upload then compares the contents instead.
	var baseCloudDate: Date?
	/**
	 For a file that is in the cloud, the hash of the version that the edit is based on. `nil` if it is unknown.

	 For a placeholder, the hash of what an attempt was about to send. It is the only proof that a file which is already in the cloud is the item's own. `nil` if no attempt got that far. `collidedContentHash` once a name collision was recorded, because the name belonged to something else then. Such an item never takes a file that is already in the cloud for its own.
	 */
	var baseContentHash: String?
	var failedWithError: Error? {
		guard let errorCode = uploadErrorCode, let errorDomain = uploadErrorDomain else {
			return nil
		}
		switch errorDomain {
		case NSFileProviderErrorDomain:
			if let fileProviderErrorCode = NSFileProviderError.Code(rawValue: errorCode) {
				return NSFileProviderError(fileProviderErrorCode)
			}
			return NSError(domain: errorDomain, code: errorCode, userInfo: nil)
		case NSCocoaErrorDomain:
			return CocoaError(CocoaError.Code(rawValue: errorCode))
		case UploadPauseError.errorDomain:
			return UploadPauseError(rawValue: errorCode) ?? NSError(domain: errorDomain, code: errorCode, userInfo: nil)
		default:
			return NSError(domain: errorDomain, code: errorCode, userInfo: nil)
		}
	}

	var itemStatus: ItemStatus {
		return uploadErrorCode == nil ? .isUploading : .uploadError
	}

	func failed(with code: NSFileProviderError.Code) -> Bool {
		return uploadErrorDomain == NSFileProviderErrorDomain && uploadErrorCode == code.rawValue
	}

	var isPaused: Bool {
		return uploadErrorDomain == UploadPauseError.errorDomain
	}

	func isSameAttempt(as other: UploadTaskRecord) -> Bool {
		return correspondingItem == other.correspondingItem && attemptID == other.attemptID
	}

	enum Columns: String, ColumnExpression {
		case correspondingItem, lastFailedUploadDate, uploadErrorCode, uploadErrorDomain, uploadStartedAt, attemptID, baseCloudDate, baseContentHash
	}
}

extension UploadTaskRecord: PersistableRecord {
	func encode(to container: inout PersistenceContainer) throws {
		container[Columns.correspondingItem] = correspondingItem
		container[Columns.lastFailedUploadDate] = lastFailedUploadDate
		container[Columns.uploadErrorCode] = uploadErrorCode
		container[Columns.uploadErrorDomain] = uploadErrorDomain
		container[Columns.uploadStartedAt] = uploadStartedAt
		container[Columns.attemptID] = attemptID
		container[Columns.baseCloudDate] = baseCloudDate
		container[Columns.baseContentHash] = baseContentHash
	}
}

extension UploadTaskRecord {
	static let itemMetadata = belongsTo(ItemMetadata.self)
	var itemMetadata: QueryInterfaceRequest<ItemMetadata> {
		request(for: UploadTaskRecord.itemMetadata)
	}
}
