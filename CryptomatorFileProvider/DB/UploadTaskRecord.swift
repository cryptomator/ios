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

	let correspondingItem: Int64
	var lastFailedUploadDate: Date?
	var uploadErrorCode: Int?
	var uploadErrorDomain: String?
	var uploadStartedAt: Date?
	/// `nil` only for an attempt that an app version without attempt IDs started.
	var attemptID: UUID?
	/// Whether the upload has to compare the cloud's version with `baseCloudDate` before it sends the edit.
	var comparesWithCloud = false
	/// The date of the cloud version that the edit is based on. `nil` if it is unknown, which counts as another version than the cloud's.
	var baseCloudDate: Date?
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

	func isSameAttempt(as other: UploadTaskRecord) -> Bool {
		return correspondingItem == other.correspondingItem && attemptID == other.attemptID
	}

	enum Columns: String, ColumnExpression {
		case correspondingItem, lastFailedUploadDate, uploadErrorCode, uploadErrorDomain, uploadStartedAt, attemptID, comparesWithCloud, baseCloudDate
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
		container[Columns.comparesWithCloud] = comparesWithCloud
		container[Columns.baseCloudDate] = baseCloudDate
	}
}

extension UploadTaskRecord {
	static let itemMetadata = belongsTo(ItemMetadata.self)
	var itemMetadata: QueryInterfaceRequest<ItemMetadata> {
		request(for: UploadTaskRecord.itemMetadata)
	}
}
