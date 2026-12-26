//
//  CacheManagerMock.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 10.05.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import Foundation
@testable import CryptomatorFileProvider

// swiftlint:disable all
/// @unchecked Sendable: test double, never touched concurrently
final class CachedFileManagerMock: CachedFileManager, @unchecked Sendable {
	// MARK: - getLocalCachedFileInfo

	var getLocalCachedFileInfoForThrowableError: Error?
	var getLocalCachedFileInfoForCallsCount = 0
	var getLocalCachedFileInfoForCalled: Bool {
		getLocalCachedFileInfoForCallsCount > 0
	}

	var getLocalCachedFileInfoForReceivedId: Int64?
	var getLocalCachedFileInfoForReceivedInvocations: [Int64] = []
	var getLocalCachedFileInfoForReturnValue: LocalCachedFileInfo?
	var getLocalCachedFileInfoForClosure: ((Int64) throws -> LocalCachedFileInfo?)?

	func getLocalCachedFileInfo(for id: Int64) throws -> LocalCachedFileInfo? {
		if let error = getLocalCachedFileInfoForThrowableError {
			throw error
		}
		getLocalCachedFileInfoForCallsCount += 1
		getLocalCachedFileInfoForReceivedId = id
		getLocalCachedFileInfoForReceivedInvocations.append(id)
		return try getLocalCachedFileInfoForClosure.map({ try $0(id) }) ?? getLocalCachedFileInfoForReturnValue
	}

	// MARK: - getLocalCachedFileInfo (batch)

	var getLocalCachedFileInfoForIdsThrowableError: Error?
	var getLocalCachedFileInfoForIdsCallsCount = 0
	var getLocalCachedFileInfoForIdsCalled: Bool {
		getLocalCachedFileInfoForIdsCallsCount > 0
	}

	var getLocalCachedFileInfoForIdsReceivedIds: [Int64]?
	var getLocalCachedFileInfoForIdsReceivedInvocations: [[Int64]] = []
	var getLocalCachedFileInfoForIdsReturnValue: [LocalCachedFileInfo?]!
	var getLocalCachedFileInfoForIdsClosure: (([Int64]) throws -> [LocalCachedFileInfo?])?

	func getLocalCachedFileInfo(forIds ids: [Int64]) throws -> [LocalCachedFileInfo?] {
		if let error = getLocalCachedFileInfoForIdsThrowableError {
			throw error
		}
		getLocalCachedFileInfoForIdsCallsCount += 1
		getLocalCachedFileInfoForIdsReceivedIds = ids
		getLocalCachedFileInfoForIdsReceivedInvocations.append(ids)
		return try getLocalCachedFileInfoForIdsClosure.map({ try $0(ids) }) ?? getLocalCachedFileInfoForIdsReturnValue
	}

	// MARK: - cacheLocalFileInfo

	var cacheLocalFileInfoForLocalURLLastModifiedDateThrowableError: Error?
	var cacheLocalFileInfoForLocalURLLastModifiedDateCallsCount = 0
	var cacheLocalFileInfoForLocalURLLastModifiedDateCalled: Bool {
		cacheLocalFileInfoForLocalURLLastModifiedDateCallsCount > 0
	}

	var cacheLocalFileInfoForLocalURLLastModifiedDateReceivedArguments: (id: Int64, localURL: URL, lastModifiedDate: Date?)?
	var cacheLocalFileInfoForLocalURLLastModifiedDateReceivedInvocations: [(id: Int64, localURL: URL, lastModifiedDate: Date?)] = []
	var cacheLocalFileInfoForLocalURLLastModifiedDateClosure: ((Int64, URL, Date?) throws -> Void)?

	func cacheLocalFileInfo(for id: Int64, localURL: URL, lastModifiedDate: Date?) throws {
		if let error = cacheLocalFileInfoForLocalURLLastModifiedDateThrowableError {
			throw error
		}
		cacheLocalFileInfoForLocalURLLastModifiedDateCallsCount += 1
		cacheLocalFileInfoForLocalURLLastModifiedDateReceivedArguments = (id: id, localURL: localURL, lastModifiedDate: lastModifiedDate)
		cacheLocalFileInfoForLocalURLLastModifiedDateReceivedInvocations.append((id: id, localURL: localURL, lastModifiedDate: lastModifiedDate))
		try cacheLocalFileInfoForLocalURLLastModifiedDateClosure?(id, localURL, lastModifiedDate)
	}

	// MARK: - removeCachedFile

	var removeCachedFileForThrowableError: Error?
	var removeCachedFileForCallsCount = 0
	var removeCachedFileForCalled: Bool {
		removeCachedFileForCallsCount > 0
	}

	var removeCachedFileForReceivedId: Int64?
	var removeCachedFileForReceivedInvocations: [Int64] = []
	var removeCachedFileForClosure: ((Int64) throws -> Void)?

	func removeCachedFile(for id: Int64) throws {
		if let error = removeCachedFileForThrowableError {
			throw error
		}
		removeCachedFileForCallsCount += 1
		removeCachedFileForReceivedId = id
		removeCachedFileForReceivedInvocations.append(id)
		try removeCachedFileForClosure?(id)
	}

	// MARK: - evictCachedFile

	var evictCachedFileForThrowableError: Error?
	var evictCachedFileForCallsCount = 0
	var evictCachedFileForCalled: Bool {
		evictCachedFileForCallsCount > 0
	}

	var evictCachedFileForReceivedId: Int64?
	var evictCachedFileForReceivedInvocations: [Int64] = []
	var evictCachedFileForClosure: ((Int64) throws -> Void)?

	func evictCachedFile(for id: Int64) throws {
		if let error = evictCachedFileForThrowableError {
			throw error
		}
		evictCachedFileForCallsCount += 1
		evictCachedFileForReceivedId = id
		evictCachedFileForReceivedInvocations.append(id)
		try evictCachedFileForClosure?(id)
	}

	// MARK: - forgetReplacedVersion

	func forgetReplacedVersion(for id: Int64, at url: URL) throws {}

	// MARK: - removeContents

	var removeContentsOfFolderWithIDThrowableError: Error?
	var removeContentsOfFolderWithIDCallsCount = 0
	var removeContentsOfFolderWithIDCalled: Bool {
		removeContentsOfFolderWithIDCallsCount > 0
	}

	var removeContentsOfFolderWithIDReceivedId: Int64?
	var removeContentsOfFolderWithIDReceivedInvocations: [Int64] = []
	var removeContentsOfFolderWithIDReturnValue: [Int64]!
	var removeContentsOfFolderWithIDClosure: ((Int64) throws -> [Int64])?

	func removeContents(ofFolderWithID id: Int64) throws -> [Int64] {
		if let error = removeContentsOfFolderWithIDThrowableError {
			throw error
		}
		removeContentsOfFolderWithIDCallsCount += 1
		removeContentsOfFolderWithIDReceivedId = id
		removeContentsOfFolderWithIDReceivedInvocations.append(id)
		return try removeContentsOfFolderWithIDClosure.map({ try $0(id) }) ?? removeContentsOfFolderWithIDReturnValue
	}

	// MARK: - clearCache

	var clearCacheThrowableError: Error?
	var clearCacheCallsCount = 0
	var clearCacheCalled: Bool {
		clearCacheCallsCount > 0
	}

	var clearCacheClosure: (() throws -> Void)?

	func clearCache() throws {
		if let error = clearCacheThrowableError {
			throw error
		}
		clearCacheCallsCount += 1
		try clearCacheClosure?()
	}

	// MARK: - getLocalCacheSizeInBytes

	var getLocalCacheSizeInBytesThrowableError: Error?
	var getLocalCacheSizeInBytesCallsCount = 0
	var getLocalCacheSizeInBytesCalled: Bool {
		getLocalCacheSizeInBytesCallsCount > 0
	}

	var getLocalCacheSizeInBytesReturnValue: Int!
	var getLocalCacheSizeInBytesClosure: (() throws -> Int)?

	func getLocalCacheSizeInBytes() throws -> Int {
		if let error = getLocalCacheSizeInBytesThrowableError {
			throw error
		}
		getLocalCacheSizeInBytesCallsCount += 1
		return try getLocalCacheSizeInBytesClosure.map({ try $0() }) ?? getLocalCacheSizeInBytesReturnValue
	}
}

// swiftlint:enable all
