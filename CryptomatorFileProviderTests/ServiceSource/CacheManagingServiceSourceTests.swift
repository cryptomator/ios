//
//  CacheManagingServiceSourceTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 10.05.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import GRDB
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

class CacheManagingServiceSourceTests: XCTestCase {
	var serviceSource: CacheManagingServiceSource!
	var cacheManagerFactoryMock: CachedFileManagerFactoryMock!
	var domainProviderMock: NSFileProviderDomainProviderMock!
	let domains = [NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("1")),
	               NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("2"))]

	override func setUpWithError() throws {
		cacheManagerFactoryMock = CachedFileManagerFactoryMock()
		domainProviderMock = NSFileProviderDomainProviderMock()
		serviceSource = CacheManagingServiceSource(cachedManagerFactory: cacheManagerFactoryMock, domainProvider: domainProviderMock)
	}

	func testClearCache() {
		let expectation = XCTestExpectation()
		let cacheManagerMocks = [CachedFileManagerMock(),
		                         CachedFileManagerMock()]
		domainProviderMock.getDomainsReturnValue = domains
		cacheManagerFactoryMock.createCachedFileManagerForClosure = { domain in
			guard let index = self.domains.firstIndex(of: domain) else {
				throw NSError(domain: "TestError", code: -100, userInfo: nil)
			}
			return cacheManagerMocks[index]
		}

		serviceSource.clearCache { error in
			XCTAssertNil(error)
			expectation.fulfill()
		}
		wait(for: [expectation], timeout: 120.0)

		XCTAssertEqual(1, domainProviderMock.getDomainsCallsCount)
		// Assert created a CachedFileManager for every domain
		XCTAssertEqual(domains, cacheManagerFactoryMock.createCachedFileManagerForReceivedInvocations)
		// Assert cleared cache for every domain
		XCTAssertEqual(1, cacheManagerMocks[0].clearCacheCallsCount)
		XCTAssertEqual(1, cacheManagerMocks[1].clearCacheCallsCount)
	}

	func testClearCacheGoesOnAfterAFailedVaultAndReportsTheFirstError() {
		let expectation = XCTestExpectation()
		let cacheManagerMocks = [CachedFileManagerMock(), CachedFileManagerMock(), CachedFileManagerMock()]
		let domains = domains + [NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("3"))]
		cacheManagerMocks[0].clearCacheThrowableError = DatabaseError(resultCode: .SQLITE_BUSY)
		cacheManagerMocks[1].clearCacheThrowableError = CocoaError(.fileWriteUnknown)
		domainProviderMock.getDomainsReturnValue = domains
		cacheManagerFactoryMock.createCachedFileManagerForClosure = { domain in
			try cacheManagerMocks[XCTUnwrap(domains.firstIndex(of: domain))]
		}

		var receivedError: NSError?
		serviceSource.clearCache { error in
			receivedError = error
			expectation.fulfill()
		}
		wait(for: [expectation], timeout: 120.0)

		XCTAssertEqual(VaultDatabaseError.errorDomain, receivedError?.domain)
		XCTAssertEqual(1, cacheManagerMocks[2].clearCacheCallsCount)
	}

	func testEvictFileFromCache() {
		let expectation = XCTestExpectation()
		let cacheManagerMock = CachedFileManagerMock()
		cacheManagerFactoryMock.createCachedFileManagerForReturnValue = cacheManagerMock
		let domainIdentifier = NSFileProviderDomainIdentifier("Test-Domain")
		let itemID: Int64 = 2
		let itemIdentifier = NSFileProviderItemIdentifier(domainIdentifier: domainIdentifier, itemID: itemID)
		var signalledItemIdentifiers = [NSFileProviderItemIdentifier]()
		serviceSource.signalItemUpdate = { signalledItemIdentifiers.append($0) }
		serviceSource.evictFileFromCache(with: itemIdentifier) { error in
			XCTAssertNil(error)
			expectation.fulfill()
		}
		wait(for: [expectation], timeout: 120.0)

		XCTAssertEqual([itemID], cacheManagerMock.evictCachedFileForReceivedInvocations)
		XCTAssertEqual([domainIdentifier], cacheManagerFactoryMock.createCachedFileManagerForReceivedInvocations.map { $0.identifier })
		XCTAssertEqual([itemIdentifier], signalledItemIdentifiers)
	}

	func testFailedEvictionReportsAReadableError() throws {
		let databaseError = try evictFile(failingWith: DatabaseError(resultCode: .SQLITE_BUSY))
		XCTAssertEqual(VaultDatabaseError.errorDomain, databaseError.domain)
		XCTAssertEqual(LocalizedString.getValue("fileProvider.error.vaultDatabase"), databaseError.localizedDescription)

		let unsyncedEditsError = try evictFile(failingWith: CachedFileManagerError.fileHasUnsyncedEdits)
		XCTAssertEqual(LocalizedString.getValue("fileProvider.error.unsyncedEdits"), unsyncedEditsError.localizedDescription)
	}

	private func evictFile(failingWith error: Error) throws -> NSError {
		let expectation = XCTestExpectation()
		let cacheManagerMock = CachedFileManagerMock()
		cacheManagerMock.evictCachedFileForThrowableError = error
		cacheManagerFactoryMock.createCachedFileManagerForReturnValue = cacheManagerMock
		var receivedError: NSError?
		serviceSource.evictFileFromCache(with: NSFileProviderItemIdentifier(domainIdentifier: domains[0].identifier, itemID: 2)) { error in
			receivedError = error
			expectation.fulfill()
		}
		wait(for: [expectation], timeout: 120.0)
		return try XCTUnwrap(receivedError)
	}

	func testGetLocalCacheSizeInBytes() {
		let expectation = XCTestExpectation()
		let expectedCacheSize: NSNumber = 42

		let firstCacheManagerMock = CachedFileManagerMock()
		firstCacheManagerMock.getLocalCacheSizeInBytesReturnValue = 20

		let secondCacheManagerMock = CachedFileManagerMock()
		secondCacheManagerMock.getLocalCacheSizeInBytesReturnValue = 22

		let cacheManagerMocks = [firstCacheManagerMock,
		                         secondCacheManagerMock]
		domainProviderMock.getDomainsReturnValue = domains
		cacheManagerFactoryMock.createCachedFileManagerForClosure = { domain in
			guard let index = self.domains.firstIndex(of: domain) else {
				throw NSError(domain: "TestError", code: -100, userInfo: nil)
			}
			return cacheManagerMocks[index]
		}

		serviceSource.getLocalCacheSizeInBytes { actualCacheSize, error in
			XCTAssertNil(error)
			XCTAssertEqual(expectedCacheSize, actualCacheSize)
			expectation.fulfill()
		}
		wait(for: [expectation], timeout: 120.0)

		XCTAssertEqual(1, domainProviderMock.getDomainsCallsCount)
		// Assert created a CachedFileManager for every domain
		XCTAssertEqual(domains, cacheManagerFactoryMock.createCachedFileManagerForReceivedInvocations)

		// Assert called `getLocalCacheSizeInBytes()` for every domain
		XCTAssertEqual(1, firstCacheManagerMock.getLocalCacheSizeInBytesCallsCount)
		XCTAssertEqual(1, secondCacheManagerMock.getLocalCacheSizeInBytesCallsCount)
	}
}
