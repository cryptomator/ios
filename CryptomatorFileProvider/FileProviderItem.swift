//
//  FileProviderItem.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 25.06.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation
import MobileCoreServices

/// @unchecked Sendable: not mutated after construction
public class FileProviderItem: NSObject, NSFileProviderItem, @unchecked Sendable {
	static let readOnlyCapabilities: NSFileProviderItemCapabilities = .allowsReading

	let metadata: ItemMetadata
	let error: Error?
	let newestVersionLocallyCached: Bool
	let localURL: URL?
	private let unsentSave: UnsentSave?
	let domainIdentifier: NSFileProviderDomainIdentifier
	@Dependency(\.fullVersionChecker) private var fullVersionChecker
	@Dependency(\.permissionProvider) private var permissionProvider

	init(metadata: ItemMetadata, domainIdentifier: NSFileProviderDomainIdentifier, newestVersionLocallyCached: Bool = false, localURL: URL? = nil, unsentSave: UnsentSave? = nil, error: Error? = nil) {
		self.metadata = metadata
		self.domainIdentifier = domainIdentifier
		self.error = error
		self.newestVersionLocallyCached = newestVersionLocallyCached
		self.localURL = localURL
		self.unsentSave = unsentSave
	}

	convenience init(metadata: ItemMetadata, domainIdentifier: NSFileProviderDomainIdentifier, localCachedFileInfo: LocalCachedFileInfo?, uploadTask: UploadTaskRecord?) {
		let newestVersionLocallyCached = localCachedFileInfo?.isCurrentVersion(lastModifiedDateInCloud: metadata.lastModifiedDate) ?? false
		let localURL = localCachedFileInfo?.localURL
		// Goes by the upload task, because a pending move marks its item as uploading as well.
		let unsentSave = metadata.type == .file && uploadTask != nil ? localURL.flatMap(UnsentSave.init) : nil
		self.init(metadata: metadata, domainIdentifier: domainIdentifier, newestVersionLocallyCached: newestVersionLocallyCached, localURL: localURL, unsentSave: unsentSave, error: uploadTask?.failedWithError)
	}

	static func items(
		from metadataList: [ItemMetadata],
		domainIdentifier: NSFileProviderDomainIdentifier,
		uploadTaskManager: UploadTaskManager,
		cachedFileManager: CachedFileManager
	) throws -> [FileProviderItem] {
		let uploadTasks = try uploadTaskManager.getTaskRecords(for: metadataList)
		let cachedFileInfos = try cachedFileManager.getLocalCachedFileInfo(for: metadataList)
		assert(metadataList.count == uploadTasks.count)
		assert(metadataList.count == cachedFileInfos.count)
		return metadataList.enumerated().map { index, metadata in
			FileProviderItem(
				metadata: metadata,
				domainIdentifier: domainIdentifier,
				localCachedFileInfo: cachedFileInfos[index],
				uploadTask: uploadTasks[index]
			)
		}
	}

	/// Leaves out what it cannot read instead of throwing, for a caller that has already saved an outcome or is about to report another error.
	/// Carries a failed upload's error, because Files offers Retry on an `.uploadError` item only together with the error.
	static func item(
		from metadata: ItemMetadata,
		domainIdentifier: NSFileProviderDomainIdentifier,
		uploadTaskManager: UploadTaskManager,
		cachedFileManager: CachedFileManager
	) -> FileProviderItem {
		var localCachedFileInfo: LocalCachedFileInfo?
		do {
			localCachedFileInfo = try cachedFileManager.getLocalCachedFileInfo(for: metadata)
		} catch {
			DDLogError("Getting the cached file info of item \(metadata.id ?? -1) failed with error: \(error)")
		}
		var uploadTask: UploadTaskRecord?
		do {
			uploadTask = try uploadTaskManager.getTaskRecord(for: metadata)
		} catch {
			DDLogError("Getting the upload task of item \(metadata.id ?? -1) failed with error: \(error)")
		}
		return FileProviderItem(metadata: metadata, domainIdentifier: domainIdentifier, localCachedFileInfo: localCachedFileInfo, uploadTask: uploadTask)
	}

	public var itemIdentifier: NSFileProviderItemIdentifier {
		assert(metadata.id != nil)

		guard let id = metadata.id, id != NSFileProviderItemIdentifier.rootContainerDatabaseValue else {
			return .rootContainer
		}
		return NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: id)
	}

	public var parentItemIdentifier: NSFileProviderItemIdentifier {
		if metadata.parentID == NSFileProviderItemIdentifier.rootContainerDatabaseValue {
			return .rootContainer
		}
		return NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: metadata.parentID)
	}

	public var capabilities: NSFileProviderItemCapabilities {
		return permissionProvider.getPermissions(for: metadata, at: domainIdentifier)
	}

	public var filename: String {
		return metadata.name
	}

	public var typeIdentifier: String {
		switch metadata.type {
		case .folder:
			return kUTTypeFolder as String
		default:
			if let typeIdentifier = UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, (metadata.name as NSString).pathExtension as CFString, nil) {
				let uti = typeIdentifier.takeRetainedValue() as String
				// Reject dynamic created UTI and use generic UTI (kUTTypeData) instead. See: https://github.com/cryptomator/ios/issues/67#issuecomment-898371262
				if uti.hasPrefix("dyn.") {
					return kUTTypeData as String
				} else {
					return uti
				}
			} else {
				return kUTTypeData as String
			}
		}
	}

	public var documentSize: NSNumber? {
		return (unsentSave?.size ?? metadata.size) as NSNumber?
	}

	public var isDownloaded: Bool {
		if metadata.type == .folder {
			// Needs to return true for folders in order to allow browsing while offline
			// Otherwise Files app will bring up an alert "You're not connected to the Internet"
			return true
		}
		guard let localURL = localURL else {
			return false
		}
		return FileManager.default.fileExists(atPath: localURL.path)
	}

	public var isDownloading: Bool {
		return metadata.statusCode == .isDownloading
	}

	public var isUploading: Bool {
		return metadata.statusCode == .isUploading && !metadata.isGoneFromTheCloud
	}

	public var isUploaded: Bool {
		if metadata.statusCode == .uploadError || metadata.isPlaceholderItem || metadata.isGoneFromTheCloud {
			return false
		}
		return metadata.statusCode != .isUploading
	}

	/// Files refreshes an item's thumbnail only when this date changes. A new `versionIdentifier` alone has no effect (iOS 27.3), although its documentation promises one.
	public var contentModificationDate: Date? {
		return unsentSave?.modificationDate ?? metadata.lastModifiedDate
	}

	public var isTrashed: Bool {
		return false
	}

	public var childItemCount: NSNumber? {
		return nil
	}

	public var isMostRecentVersionDownloaded: Bool {
		return newestVersionLocallyCached
	}

	public var uploadingError: Error? {
		if metadata.statusCode != .uploadError, !metadata.isGoneFromTheCloud {
			return nil
		}
		// A folder keeps its failure only in memory, because only a file has an upload task record to save it in. A folder that is gone from the cloud has no failure of its own.
		if metadata.type == .folder {
			return (error ?? CocoaError(.fileWriteUnknown)).displayableUploadError
		}
		return error?.displayableUploadError
	}

	public var downloadingError: Error? {
		if metadata.statusCode != .downloadError {
			return nil
		}
		return error
	}

	public var favoriteRank: NSNumber? {
		return metadata.favoriteRank as NSNumber?
	}

	public var tagData: Data? {
		return metadata.tagData
	}

	/**
	 Dictionary to add state information to the item. Entries are accessible to
	 user interaction predicates via the `Info.plist` of the FileProviderExtensionUI

	 Used to enable the customized FileProviderExtensionUI actions.
	 */
	public var userInfo: [AnyHashable: Any]? {
		let isFolder = typeIdentifier == kUTTypeFolder as String
		return ["enableRetryWaitingUploadAction": uploadingError == nil && isUploading && !isFolder,
		        "enableRetryFailedUploadAction": uploadingError != nil && !isFolder,
		        "enableEvictFileFromCacheAction": isUploaded && !isDownloading && isDownloaded && !isFolder]
	}
}

private extension Error {
	/// Files says "Couldn't communicate with a helper application." for an error outside the Cocoa and File Provider domains, even if the error has a description (iOS 27.3).
	var displayableUploadError: Error {
		guard ![NSCocoaErrorDomain, NSFileProviderErrorDomain].contains((self as NSError).domain) else {
			return self
		}
		let description = (self as? UploadPauseError)?.errorDescription ?? LocalizedString.getValue("fileProvider.error.uploadFailed")
		return CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: description])
	}
}

/// The size and date of the cached file of an item with an upload task. The item's metadata can still describe the version before the save.
struct UnsentSave {
	let size: Int
	let modificationDate: Date

	init?(fileAt url: URL) {
		guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path), let size = attributes[.size] as? Int, let modificationDate = attributes[.modificationDate] as? Date else {
			return nil
		}
		self.size = size
		self.modificationDate = modificationDate
	}
}
