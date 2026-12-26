//
//  PermissionProviderImplTests.swift
//  CryptomatorFileProviderTests
//
//  Created by Philipp Schmid on 19.09.23.
//  Copyright © 2023 Skymatic GmbH. All rights reserved.
//

import Dependencies
import XCTest
@testable import CryptomatorCommonCore
@testable import CryptomatorFileProvider

final class PermissionProviderImplTests: XCTestCase {
	private static let defaultFolderCapabilities: NSFileProviderItemCapabilities = [.allowsAddingSubItems, .allowsContentEnumerating, .allowsReading, .allowsDeleting, .allowsRenaming, .allowsReparenting]
	private static let uploadingFolderCapabilities: NSFileProviderItemCapabilities = [.allowsAddingSubItems, .allowsContentEnumerating, .allowsReading, .allowsDeleting]
	private static let defaultFileCapabilities: NSFileProviderItemCapabilities = [.allowsWriting, .allowsReading, .allowsDeleting, .allowsRenaming, .allowsReparenting]
	private static let failedUploadCapabilities: NSFileProviderItemCapabilities = [.allowsReading, .allowsDeleting]
	private var fullVersionCheckerMock: FullVersionCheckerMock!
	private var hubRepositoryMock: HubRepositoryMock!

	override func setUpWithError() throws {
		fullVersionCheckerMock = FullVersionCheckerMock()
		hubRepositoryMock = HubRepositoryMock()
	}

	// MARK: Full Version

	func testUploadingItemRestrictsCapabilityToReadAndDelete() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = true

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual([.allowsReading, .allowsDeleting], actualCapabilities)
		}
	}

	func testUploadingFolderCannotBeRenamedOrReparented() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = true

			let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.uploadingFolderCapabilities, actualCapabilities)
		}
	}

	func testCapabilitiesForRestrictedVersion() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}

	func testFailedUploadItemCapabilitiesForRestrictedVersion() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.failedUploadCapabilities, actualCapabilities)
		}
	}

	func testFailedUploadFolderCapabilitiesForRestrictedVersion() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false

			let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.failedUploadCapabilities, actualCapabilities)
		}
	}

	func testFullVersionNoActiveHubScriptionReturnsFullPermissionsForFile() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = true
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .inactive)

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.defaultFileCapabilities, actualCapabilities)

			XCTAssertFalse(self.hubRepositoryMock.getHubVaultVaultIDCalled)
		}
	}

	func testFailedUploadItemCapabilitiesForFullVersion() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = true

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.failedUploadCapabilities, actualCapabilities)
		}
	}

	func testFailedUploadFolderCapabilitiesForFullVersion() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = true

			let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .uploadError, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.failedUploadCapabilities, actualCapabilities)
		}
	}

	func testFolderThatIsGoneFromTheCloudCanOnlyBeReadAndDeleted() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = true

			for statusCode in [ItemStatus.isUploaded, .isUploading] {
				let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: statusCode, isPlaceholderItem: false, isGoneFromTheCloud: true)
				XCTAssertEqual(Self.failedUploadCapabilities, PermissionProviderImpl().getPermissions(for: metadata, at: .test), "\(statusCode)")
			}
		}
	}

	// MARK: Cryptomator Hub

	func testUploadingItemRestrictsCapabilityToReadAndDeleteWithActiveHubSubscription() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual([.allowsReading, .allowsDeleting], actualCapabilities)
		}
	}

	func testNoFullVersionNoActiveHubSubscriptionRestrictsToReadOnly() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .inactive)

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}

	func testFolderCapabilitiesNoFullVersionActiveHubSubscription() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .folder, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.defaultFolderCapabilities, actualCapabilities)
		}
	}

	func testUploadingFolderCannotBeRenamedOrReparentedForActiveHubSubscription() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)

			let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploading, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.uploadingFolderCapabilities, actualCapabilities)
		}
	}

	func testNoFullVersionActiveHubScriptionReturnsFullPermissionsForFile() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(Self.defaultFileCapabilities, actualCapabilities)
		}
	}

	func testNoFullVersionNoActiveHubSubscriptionRestrictsFolderToReadOnly() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .inactive)

			let metadata = ItemMetadata(id: 2, name: "test", type: .folder, size: nil, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}

	func testNoFullVersionFailedHubVaultLookupRestrictsToReadOnly() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)
			self.hubRepositoryMock.getHubVaultVaultIDThrowableError = NSError(domain: "TestError", code: -100, userInfo: nil)

			let metadata = ItemMetadata(id: 2, name: "test.txt", type: .file, size: 100, parentID: NSFileProviderItemIdentifier.rootContainerDatabaseValue, lastModifiedDate: nil, statusCode: .isUploaded, isPlaceholderItem: false)
			let actualCapabilities = PermissionProviderImpl().getPermissions(for: metadata, at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}

	// MARK: Hub Subscription Cache

	func testHubSubscriptionLookupIsCachedPerVault() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)
			let permissionProvider = PermissionProviderImpl()

			_ = permissionProvider.getPermissionsForRootItem(at: .test)
			XCTAssertEqual(Self.defaultFolderCapabilities, permissionProvider.getPermissionsForRootItem(at: .test))
			_ = permissionProvider.getPermissionsForRootItem(at: NSFileProviderDomainIdentifier("Other"))

			XCTAssertEqual(["Test", "Other"], self.hubRepositoryMock.getHubVaultVaultIDReceivedInvocations)
		}
	}

	func testFailedHubSubscriptionLookupIsNotCached() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)
			self.hubRepositoryMock.getHubVaultVaultIDThrowableError = NSError(domain: "TestError", code: -100, userInfo: nil)
			let permissionProvider = PermissionProviderImpl()
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, permissionProvider.getPermissionsForRootItem(at: .test))

			self.hubRepositoryMock.getHubVaultVaultIDThrowableError = nil
			XCTAssertEqual(Self.defaultFolderCapabilities, permissionProvider.getPermissionsForRootItem(at: .test))
		}
	}

	func testInvalidatedHubSubscriptionLookupIsReadAgain() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)
			let permissionProvider = PermissionProviderImpl()
			_ = permissionProvider.getPermissionsForRootItem(at: .test)

			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .inactive)
			permissionProvider.invalidateCachedPermissions(at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, permissionProvider.getPermissionsForRootItem(at: .test))
		}
	}

	func testHubSubscriptionLookupRacingAnInvalidationIsNotCached() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			let permissionProvider = PermissionProviderImpl()
			self.hubRepositoryMock.getHubVaultVaultIDClosure = { _ in
				self.hubRepositoryMock.getHubVaultVaultIDClosure = nil
				permissionProvider.invalidateCachedPermissions(at: .test)
				return .init(vaultUID: "12345", subscriptionState: .inactive)
			}
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, permissionProvider.getPermissionsForRootItem(at: .test))

			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)
			XCTAssertEqual(Self.defaultFolderCapabilities, permissionProvider.getPermissionsForRootItem(at: .test))
		}
	}

	// MARK: Root Item

	func testRootCapabilitiesForFullVersion() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = true

			let actualCapabilities = PermissionProviderImpl().getPermissionsForRootItem(at: .test)
			XCTAssertEqual(Self.defaultFolderCapabilities, actualCapabilities)
		}
	}

	func testRootCapabilitiesForRestrictedVersionWithoutDomain() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)

			let actualCapabilities = PermissionProviderImpl().getPermissionsForRootItem(at: nil)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}

	func testRootCapabilitiesNoFullVersionActiveHubSubscription() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)

			let actualCapabilities = PermissionProviderImpl().getPermissionsForRootItem(at: .test)
			XCTAssertEqual(Self.defaultFolderCapabilities, actualCapabilities)
		}
	}

	func testRootCapabilitiesNoFullVersionInactiveHubSubscription() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .inactive)

			let actualCapabilities = PermissionProviderImpl().getPermissionsForRootItem(at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}

	func testRootCapabilitiesNoFullVersionNoHubVault() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false

			let actualCapabilities = PermissionProviderImpl().getPermissionsForRootItem(at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}

	func testRootCapabilitiesNoFullVersionFailedHubVaultLookup() {
		withDependencies {
			$0.hubRepository = hubRepositoryMock
			$0.fullVersionChecker = fullVersionCheckerMock
		} operation: {
			self.fullVersionCheckerMock.isFullVersion = false
			self.hubRepositoryMock.getHubVaultVaultIDReturnValue = .init(vaultUID: "12345", subscriptionState: .active)
			self.hubRepositoryMock.getHubVaultVaultIDThrowableError = NSError(domain: "TestError", code: -100, userInfo: nil)

			let actualCapabilities = PermissionProviderImpl().getPermissionsForRootItem(at: .test)
			XCTAssertEqual(NSFileProviderItemCapabilities.allowsReading, actualCapabilities)
		}
	}
}
