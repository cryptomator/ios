//
//  FileProviderAdapterTypeMock.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 12.01.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import CryptomatorFileProvider
import FileProvider
import Foundation

// swiftlint:disable all

/// @unchecked Sendable: test double, never touched concurrently
final class FileProviderAdapterTypeMock: FileProviderAdapterType, @unchecked Sendable {
	// MARK: - lastUnlockedDate

	var lastUnlockedDate: Date {
		get { underlyingLastUnlockedDate }
		set(value) { underlyingLastUnlockedDate = value }
	}

	private var underlyingLastUnlockedDate: Date!

	// MARK: - persistentIdentifierForItem

	var persistentIdentifierForItemAtCallsCount = 0
	var persistentIdentifierForItemAtCalled: Bool {
		persistentIdentifierForItemAtCallsCount > 0
	}

	var persistentIdentifierForItemAtReceivedUrl: URL?
	var persistentIdentifierForItemAtReceivedInvocations: [URL] = []
	var persistentIdentifierForItemAtReturnValue: NSFileProviderItemIdentifier?
	var persistentIdentifierForItemAtClosure: ((URL) -> NSFileProviderItemIdentifier?)?

	func persistentIdentifierForItem(at url: URL) -> NSFileProviderItemIdentifier? {
		persistentIdentifierForItemAtCallsCount += 1
		persistentIdentifierForItemAtReceivedUrl = url
		persistentIdentifierForItemAtReceivedInvocations.append(url)
		return persistentIdentifierForItemAtClosure.map({ $0(url) }) ?? persistentIdentifierForItemAtReturnValue
	}

	// MARK: - item

	var itemForThrowableError: Error?
	var itemForCallsCount = 0
	var itemForCalled: Bool {
		itemForCallsCount > 0
	}

	var itemForReceivedIdentifier: NSFileProviderItemIdentifier?
	var itemForReceivedInvocations: [NSFileProviderItemIdentifier] = []
	var itemForReturnValue: NSFileProviderItem!
	var itemForClosure: ((NSFileProviderItemIdentifier) throws -> NSFileProviderItem)?

	func item(for identifier: NSFileProviderItemIdentifier) throws -> NSFileProviderItem {
		if let error = itemForThrowableError {
			throw error
		}
		itemForCallsCount += 1
		itemForReceivedIdentifier = identifier
		itemForReceivedInvocations.append(identifier)
		return try itemForClosure.map({ try $0(identifier) }) ?? itemForReturnValue
	}

	// MARK: - enumerateItems

	var enumerateItemsForWithPageTokenCallsCount = 0
	var enumerateItemsForWithPageTokenCalled: Bool {
		enumerateItemsForWithPageTokenCallsCount > 0
	}

	var enumerateItemsForWithPageTokenReceivedArguments: (identifier: NSFileProviderItemIdentifier, pageToken: String?)?
	var enumerateItemsForWithPageTokenReceivedInvocations: [(identifier: NSFileProviderItemIdentifier, pageToken: String?)] = []
	var enumerateItemsForWithPageTokenThrowableError: Error?
	var enumerateItemsForWithPageTokenReturnValue: FileProviderItemList!
	var enumerateItemsForWithPageTokenClosure: ((NSFileProviderItemIdentifier, String?) async throws -> FileProviderItemList)?

	func enumerateItems(for identifier: NSFileProviderItemIdentifier, withPageToken pageToken: String?) async throws -> FileProviderItemList {
		if let error = enumerateItemsForWithPageTokenThrowableError {
			throw error
		}
		enumerateItemsForWithPageTokenCallsCount += 1
		enumerateItemsForWithPageTokenReceivedArguments = (identifier: identifier, pageToken: pageToken)
		enumerateItemsForWithPageTokenReceivedInvocations.append((identifier: identifier, pageToken: pageToken))
		if let enumerateItemsForWithPageTokenClosure {
			return try await enumerateItemsForWithPageTokenClosure(identifier, pageToken)
		}
		return enumerateItemsForWithPageTokenReturnValue
	}

	// MARK: - importDocument

	var importDocumentAtToParentItemIdentifierCompletionHandlerCallsCount = 0
	var importDocumentAtToParentItemIdentifierCompletionHandlerCalled: Bool {
		importDocumentAtToParentItemIdentifierCompletionHandlerCallsCount > 0
	}

	var importDocumentAtToParentItemIdentifierCompletionHandlerReceivedArguments: (fileURL: URL, parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)?
	var importDocumentAtToParentItemIdentifierCompletionHandlerReceivedInvocations: [(fileURL: URL, parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)] = []
	var importDocumentAtToParentItemIdentifierCompletionHandlerClosure: ((URL, NSFileProviderItemIdentifier, @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) -> Void)?

	func importDocument(at fileURL: URL, toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		importDocumentAtToParentItemIdentifierCompletionHandlerCallsCount += 1
		importDocumentAtToParentItemIdentifierCompletionHandlerReceivedArguments = (fileURL: fileURL, parentItemIdentifier: parentItemIdentifier, completionHandler: completionHandler)
		importDocumentAtToParentItemIdentifierCompletionHandlerReceivedInvocations.append((fileURL: fileURL, parentItemIdentifier: parentItemIdentifier, completionHandler: completionHandler))
		importDocumentAtToParentItemIdentifierCompletionHandlerClosure?(fileURL, parentItemIdentifier, completionHandler)
	}

	// MARK: - itemChanged

	var itemChangedAtCallsCount = 0
	var itemChangedAtCalled: Bool {
		itemChangedAtCallsCount > 0
	}

	var itemChangedAtReceivedUrl: URL?
	var itemChangedAtReceivedInvocations: [URL] = []
	var itemChangedAtClosure: ((URL) -> Void)?

	func itemChanged(at url: URL) {
		itemChangedAtCallsCount += 1
		itemChangedAtReceivedUrl = url
		itemChangedAtReceivedInvocations.append(url)
		itemChangedAtClosure?(url)
	}

	// MARK: - createDirectory

	var createDirectoryWithNameInParentItemIdentifierCompletionHandlerCallsCount = 0
	var createDirectoryWithNameInParentItemIdentifierCompletionHandlerCalled: Bool {
		createDirectoryWithNameInParentItemIdentifierCompletionHandlerCallsCount > 0
	}

	var createDirectoryWithNameInParentItemIdentifierCompletionHandlerReceivedArguments: (directoryName: String, parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)?
	var createDirectoryWithNameInParentItemIdentifierCompletionHandlerReceivedInvocations: [(directoryName: String, parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)] = []
	var createDirectoryWithNameInParentItemIdentifierCompletionHandlerClosure: ((String, NSFileProviderItemIdentifier, @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) -> Void)?

	func createDirectory(withName directoryName: String, inParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		createDirectoryWithNameInParentItemIdentifierCompletionHandlerCallsCount += 1
		createDirectoryWithNameInParentItemIdentifierCompletionHandlerReceivedArguments = (directoryName: directoryName, parentItemIdentifier: parentItemIdentifier, completionHandler: completionHandler)
		createDirectoryWithNameInParentItemIdentifierCompletionHandlerReceivedInvocations.append((directoryName: directoryName, parentItemIdentifier: parentItemIdentifier, completionHandler: completionHandler))
		createDirectoryWithNameInParentItemIdentifierCompletionHandlerClosure?(directoryName, parentItemIdentifier, completionHandler)
	}

	// MARK: - stopProvidingItem

	var stopProvidingItemAtCallsCount = 0
	var stopProvidingItemAtCalled: Bool {
		stopProvidingItemAtCallsCount > 0
	}

	var stopProvidingItemAtReceivedUrl: URL?
	var stopProvidingItemAtReceivedInvocations: [URL] = []
	var stopProvidingItemAtClosure: ((URL) -> Void)?

	func stopProvidingItem(at url: URL) {
		stopProvidingItemAtCallsCount += 1
		stopProvidingItemAtReceivedUrl = url
		stopProvidingItemAtReceivedInvocations.append(url)
		stopProvidingItemAtClosure?(url)
	}

	// MARK: - renameItem

	var renameItemWithIdentifierToNameCompletionHandlerCallsCount = 0
	var renameItemWithIdentifierToNameCompletionHandlerCalled: Bool {
		renameItemWithIdentifierToNameCompletionHandlerCallsCount > 0
	}

	var renameItemWithIdentifierToNameCompletionHandlerReceivedArguments: (itemIdentifier: NSFileProviderItemIdentifier, itemName: String, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)?
	var renameItemWithIdentifierToNameCompletionHandlerReceivedInvocations: [(itemIdentifier: NSFileProviderItemIdentifier, itemName: String, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)] = []
	var renameItemWithIdentifierToNameCompletionHandlerClosure: ((NSFileProviderItemIdentifier, String, @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) -> Void)?

	func renameItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toName itemName: String, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		renameItemWithIdentifierToNameCompletionHandlerCallsCount += 1
		renameItemWithIdentifierToNameCompletionHandlerReceivedArguments = (itemIdentifier: itemIdentifier, itemName: itemName, completionHandler: completionHandler)
		renameItemWithIdentifierToNameCompletionHandlerReceivedInvocations.append((itemIdentifier: itemIdentifier, itemName: itemName, completionHandler: completionHandler))
		renameItemWithIdentifierToNameCompletionHandlerClosure?(itemIdentifier, itemName, completionHandler)
	}

	// MARK: - reparentItem

	var reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerCallsCount = 0
	var reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerCalled: Bool {
		reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerCallsCount > 0
	}

	var reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerReceivedArguments: (itemIdentifier: NSFileProviderItemIdentifier, parentItemIdentifier: NSFileProviderItemIdentifier, newName: String?, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)?
	var reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerReceivedInvocations: [(itemIdentifier: NSFileProviderItemIdentifier, parentItemIdentifier: NSFileProviderItemIdentifier, newName: String?, completionHandler: @Sendable (NSFileProviderItem?, Error?) -> Void)] = []
	var reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerClosure: ((NSFileProviderItemIdentifier, NSFileProviderItemIdentifier, String?, @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) -> Void)?

	func reparentItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier, newName: String?, completionHandler: @escaping @Sendable (NSFileProviderItem?, Error?) -> Void) {
		reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerCallsCount += 1
		reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerReceivedArguments = (itemIdentifier: itemIdentifier, parentItemIdentifier: parentItemIdentifier, newName: newName, completionHandler: completionHandler)
		reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerReceivedInvocations.append((itemIdentifier: itemIdentifier, parentItemIdentifier: parentItemIdentifier, newName: newName, completionHandler: completionHandler))
		reparentItemWithIdentifierToParentItemWithIdentifierNewNameCompletionHandlerClosure?(itemIdentifier, parentItemIdentifier, newName, completionHandler)
	}

	// MARK: - deleteItem

	var deleteItemWithIdentifierCompletionHandlerCallsCount = 0
	var deleteItemWithIdentifierCompletionHandlerCalled: Bool {
		deleteItemWithIdentifierCompletionHandlerCallsCount > 0
	}

	var deleteItemWithIdentifierCompletionHandlerReceivedArguments: (itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @Sendable (Error?) -> Void)?
	var deleteItemWithIdentifierCompletionHandlerReceivedInvocations: [(itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @Sendable (Error?) -> Void)] = []
	var deleteItemWithIdentifierCompletionHandlerClosure: ((NSFileProviderItemIdentifier, @escaping @Sendable (Error?) -> Void) -> Void)?

	func deleteItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: @escaping @Sendable (Error?) -> Void) {
		deleteItemWithIdentifierCompletionHandlerCallsCount += 1
		deleteItemWithIdentifierCompletionHandlerReceivedArguments = (itemIdentifier: itemIdentifier, completionHandler: completionHandler)
		deleteItemWithIdentifierCompletionHandlerReceivedInvocations.append((itemIdentifier: itemIdentifier, completionHandler: completionHandler))
		deleteItemWithIdentifierCompletionHandlerClosure?(itemIdentifier, completionHandler)
	}

	// MARK: - startProvidingItem

	var startProvidingItemAtKindCompletionHandlerCallsCount = 0
	var startProvidingItemAtKindCompletionHandlerCalled: Bool {
		startProvidingItemAtKindCompletionHandlerCallsCount > 0
	}

	var startProvidingItemAtKindCompletionHandlerReceivedArguments: (url: URL, kind: FileAccessKind, completionHandler: @Sendable (_ error: Error?) -> Void)?
	var startProvidingItemAtKindCompletionHandlerReceivedInvocations: [(url: URL, kind: FileAccessKind, completionHandler: @Sendable (_ error: Error?) -> Void)] = []
	var startProvidingItemAtKindCompletionHandlerClosure: ((URL, FileAccessKind, @escaping @Sendable (_ error: Error?) -> Void) -> Void)?

	func startProvidingItem(at url: URL, kind: FileAccessKind, completionHandler: @escaping @Sendable (_ error: Error?) -> Void) {
		startProvidingItemAtKindCompletionHandlerCallsCount += 1
		startProvidingItemAtKindCompletionHandlerReceivedArguments = (url: url, kind: kind, completionHandler: completionHandler)
		startProvidingItemAtKindCompletionHandlerReceivedInvocations.append((url: url, kind: kind, completionHandler: completionHandler))
		startProvidingItemAtKindCompletionHandlerClosure?(url, kind, completionHandler)
	}

	// MARK: - setFavoriteRank

	var setFavoriteRankForItemIdentifierCompletionHandlerCallsCount = 0
	var setFavoriteRankForItemIdentifierCompletionHandlerCalled: Bool {
		setFavoriteRankForItemIdentifierCompletionHandlerCallsCount > 0
	}

	var setFavoriteRankForItemIdentifierCompletionHandlerReceivedArguments: (favoriteRank: NSNumber?, itemIdentifier: NSFileProviderItemIdentifier)?
	var setFavoriteRankForItemIdentifierCompletionHandlerReceivedInvocations: [(favoriteRank: NSNumber?, itemIdentifier: NSFileProviderItemIdentifier)] = []
	var setFavoriteRankForItemIdentifierCompletionHandlerClosure: ((NSNumber?, NSFileProviderItemIdentifier, (NSFileProviderItem?, Error?) -> Void) -> Void)?

	func setFavoriteRank(_ favoriteRank: NSNumber?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: (NSFileProviderItem?, Error?) -> Void) {
		setFavoriteRankForItemIdentifierCompletionHandlerCallsCount += 1
		setFavoriteRankForItemIdentifierCompletionHandlerReceivedArguments = (favoriteRank: favoriteRank, itemIdentifier: itemIdentifier)
		setFavoriteRankForItemIdentifierCompletionHandlerReceivedInvocations.append((favoriteRank: favoriteRank, itemIdentifier: itemIdentifier))
		setFavoriteRankForItemIdentifierCompletionHandlerClosure?(favoriteRank, itemIdentifier, completionHandler)
	}

	// MARK: - setTagData

	var setTagDataForItemIdentifierCompletionHandlerCallsCount = 0
	var setTagDataForItemIdentifierCompletionHandlerCalled: Bool {
		setTagDataForItemIdentifierCompletionHandlerCallsCount > 0
	}

	var setTagDataForItemIdentifierCompletionHandlerReceivedArguments: (tagData: Data?, itemIdentifier: NSFileProviderItemIdentifier)?
	var setTagDataForItemIdentifierCompletionHandlerReceivedInvocations: [(tagData: Data?, itemIdentifier: NSFileProviderItemIdentifier)] = []
	var setTagDataForItemIdentifierCompletionHandlerClosure: ((Data?, NSFileProviderItemIdentifier, (NSFileProviderItem?, Error?) -> Void) -> Void)?

	func setTagData(_ tagData: Data?, forItemIdentifier itemIdentifier: NSFileProviderItemIdentifier, completionHandler: (NSFileProviderItem?, Error?) -> Void) {
		setTagDataForItemIdentifierCompletionHandlerCallsCount += 1
		setTagDataForItemIdentifierCompletionHandlerReceivedArguments = (tagData: tagData, itemIdentifier: itemIdentifier)
		setTagDataForItemIdentifierCompletionHandlerReceivedInvocations.append((tagData: tagData, itemIdentifier: itemIdentifier))
		setTagDataForItemIdentifierCompletionHandlerClosure?(tagData, itemIdentifier, completionHandler)
	}

	// MARK: - resumeInterruptedWork

	var resumeInterruptedWorkCallsCount = 0
	var resumeInterruptedWorkCalled: Bool {
		resumeInterruptedWorkCallsCount > 0
	}

	var resumeInterruptedWorkClosure: (() -> Void)?

	func resumeInterruptedWork() {
		resumeInterruptedWorkCallsCount += 1
		resumeInterruptedWorkClosure?()
	}

	// MARK: - continueUploads

	var continueUploadsReceivedInvocations: [UploadContinuationOptions] = []

	func continueUploads(_ options: UploadContinuationOptions) {
		continueUploadsReceivedInvocations.append(options)
	}

	// MARK: - signalUpdate

	var signalUpdateForItemWithIdentifierCallsCount = 0
	var signalUpdateForItemWithIdentifierCalled: Bool {
		signalUpdateForItemWithIdentifierCallsCount > 0
	}

	var signalUpdateForItemWithIdentifierReceivedIdentifier: NSFileProviderItemIdentifier?
	var signalUpdateForItemWithIdentifierReceivedInvocations: [NSFileProviderItemIdentifier] = []
	var signalUpdateForItemWithIdentifierClosure: ((NSFileProviderItemIdentifier) -> Void)?

	func signalUpdate(forItemWithIdentifier identifier: NSFileProviderItemIdentifier) {
		signalUpdateForItemWithIdentifierCallsCount += 1
		signalUpdateForItemWithIdentifierReceivedIdentifier = identifier
		signalUpdateForItemWithIdentifierReceivedInvocations.append(identifier)
		signalUpdateForItemWithIdentifierClosure?(identifier)
	}

	// MARK: - retryUpload

	var retryUploadForCallsCount = 0
	var retryUploadForCalled: Bool {
		retryUploadForCallsCount > 0
	}

	var retryUploadForReceivedItemIdentifier: NSFileProviderItemIdentifier?
	var retryUploadForReceivedInvocations: [NSFileProviderItemIdentifier] = []
	var retryUploadForClosure: ((NSFileProviderItemIdentifier) -> Void)?

	func retryUpload(for itemIdentifier: NSFileProviderItemIdentifier) {
		retryUploadForCallsCount += 1
		retryUploadForReceivedItemIdentifier = itemIdentifier
		retryUploadForReceivedInvocations.append(itemIdentifier)
		retryUploadForClosure?(itemIdentifier)
	}

	// MARK: - getItemIdentifier

	var getItemIdentifierForCallsCount = 0
	var getItemIdentifierForCalled: Bool {
		getItemIdentifierForCallsCount > 0
	}

	var getItemIdentifierForReceivedArguments: CloudPath?
	var getItemIdentifierForReceivedInvocations: [CloudPath] = []
	var getItemIdentifierForThrowableError: Error?
	var getItemIdentifierForReturnValue: NSFileProviderItemIdentifier!
	var getItemIdentifierForClosure: ((CloudPath) async throws -> NSFileProviderItemIdentifier)?

	func getItemIdentifier(for cloudPath: CloudPath) async throws -> NSFileProviderItemIdentifier {
		if let error = getItemIdentifierForThrowableError {
			throw error
		}
		getItemIdentifierForCallsCount += 1
		getItemIdentifierForReceivedArguments = cloudPath
		getItemIdentifierForReceivedInvocations.append(cloudPath)
		if let getItemIdentifierForClosure {
			return try await getItemIdentifierForClosure(cloudPath)
		}
		return getItemIdentifierForReturnValue
	}
}

// swiftlint:enable all
