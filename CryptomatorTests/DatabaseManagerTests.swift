//
//  DatabaseManagerTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 07.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import GRDB
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

@MainActor
class DatabaseManagerTests: XCTestCase {
	var tmpDir: URL!
	private var dbURL: URL!
	private var database: DatabaseWriter!

	override func setUp() async throws {
		try await super.setUp()
		tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true, attributes: nil)
		dbURL = tmpDir.appendingPathComponent("db.sqlite")
		database = withDependencies {
			$0.databaseLocation = dbURL
		} operation: {
			CryptomatorDatabase.live
		}
	}

	override func tearDown() async throws {
		try FileManager.default.removeItem(at: tmpDir)
		try await super.tearDown()
	}

	// MARK: VaultListPosition

	func testCreatePositionTrigger() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let cloudAccountManager = CloudProviderAccountDBManager()
			let vaultAccountManager = VaultAccountDBManager()

			let cloudProviderAccount = CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox)
			try cloudAccountManager.saveNewAccount(cloudProviderAccount)
			let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault1"), vaultName: "Vault1")
			try vaultAccountManager.saveNewAccount(vaultAccount)
			let firstVaultListPosition = try database.read { db in
				try VaultListPosition.filter(Column("vaultUID") == "Vault1").fetchOne(db)
			}
			XCTAssertNotNil(firstVaultListPosition)
			XCTAssertEqual(0, firstVaultListPosition?.position)
			XCTAssertEqual(1, firstVaultListPosition?.id)

			let secondVaultAccount = VaultAccount(vaultUID: "Vault2", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault2"), vaultName: "Vault2")
			try vaultAccountManager.saveNewAccount(secondVaultAccount)

			let secondVaultListPosition = try database.read { db in
				try VaultListPosition.filter(Column("vaultUID") == "Vault2").fetchOne(db)
			}
			XCTAssertNotNil(secondVaultListPosition)
			XCTAssertEqual(1, secondVaultListPosition?.position)
			XCTAssertEqual(2, secondVaultListPosition?.id)
		}
	}

	func testDeleteVaultAccountUpdatesPositions() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let cloudAccountManager = CloudProviderAccountDBManager()
			let vaultAccountManager = VaultAccountDBManager()

			let cloudProviderAccount = CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox)
			try cloudAccountManager.saveNewAccount(cloudProviderAccount)
			let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault1"), vaultName: "Vault1")
			try vaultAccountManager.saveNewAccount(vaultAccount)
			let secondVaultAccount = VaultAccount(vaultUID: "Vault2", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault2"), vaultName: "Vault2")
			try vaultAccountManager.saveNewAccount(secondVaultAccount)
			let thirdVaultAccount = VaultAccount(vaultUID: "Vault3", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault3"), vaultName: "Vault3")
			try vaultAccountManager.saveNewAccount(thirdVaultAccount)

			_ = try database.write { db in
				try vaultAccount.delete(db)
			}

			let vaultListPositionEntryForVault1 = try database.read { db in
				try VaultListPosition.filter(Column("vaultUID") == "Vault1").fetchOne(db)
			}
			XCTAssertNil(vaultListPositionEntryForVault1)

			let firstVaultListPosition = try database.read { db in
				try VaultListPosition.filter(Column("vaultUID") == "Vault2").fetchOne(db)
			}
			XCTAssertNotNil(firstVaultListPosition)

			let secondVaultListPosition = try database.read { db in
				try VaultListPosition.filter(Column("vaultUID") == "Vault3").fetchOne(db)
			}
			XCTAssertNotNil(secondVaultListPosition)

			// Order is preserved: Vault2 must come before Vault3, even if positions have gaps
			XCTAssertTrue((firstVaultListPosition?.position ?? Int.min) < (secondVaultListPosition?.position ?? Int.min))
		}
	}

	func testUpdateVaultListPositions() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let cloudAccountManager = CloudProviderAccountDBManager()
			let vaultAccountManager = VaultAccountDBManager()

			let cloudProviderAccount = CloudProviderAccount(accountUID: "1", cloudProviderType: .dropbox)
			try cloudAccountManager.saveNewAccount(cloudProviderAccount)
			let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault1"), vaultName: "Vault1")
			try vaultAccountManager.saveNewAccount(vaultAccount)
			let secondVaultAccount = VaultAccount(vaultUID: "Vault2", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault2"), vaultName: "Vault2")
			try vaultAccountManager.saveNewAccount(secondVaultAccount)
			let thirdVaultAccount = VaultAccount(vaultUID: "Vault3", delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: CloudPath("/Vault3"), vaultName: "Vault3")
			try vaultAccountManager.saveNewAccount(thirdVaultAccount)

			let vaults = try dbManager.getAllVaults()
			let vaultListPositions = vaults.map { $0.vaultListPosition }
			let updatedVaultListPositions: [VaultListPosition] = vaultListPositions.map {
				var vaultListPosition = $0
				vaultListPosition.position! += 1
				return vaultListPosition
			}
			try dbManager.updateVaultListPositions(updatedVaultListPositions)

			let updatedVaults = try dbManager.getAllVaults()
			let fetchedVaultListPositions = updatedVaults.map { $0.vaultListPosition }

			let sortedUpdatedVaultListPositions = updatedVaultListPositions.sorted { $0.position! < $1.position! }
			let sortedFetchedVaultListPositions = fetchedVaultListPositions.sorted { $0.position! < $1.position! }
			XCTAssertEqual(sortedUpdatedVaultListPositions, sortedFetchedVaultListPositions)
		}
	}

	// MARK: AccountListPosition

	func testCreateAccountListPositionTrigger() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let cloudAccountManager = CloudProviderAccountDBManager()

			let firstWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "firstWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(firstWebdavCloudProviderAccount)

			let secondWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "secondWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(secondWebdavCloudProviderAccount)

			let firstDropboxCloudProviderAccount = CloudProviderAccount(accountUID: "firstDropboxCloudProviderAccount", cloudProviderType: .dropbox)
			try cloudAccountManager.saveNewAccount(firstDropboxCloudProviderAccount)

			let firstWebDAVAccountListPosition = try database.read { db in
				try AccountListPosition.filter(Column("accountUID") == "firstWebdavCloudProviderAccount" && Column("cloudProviderType") == CloudProviderType.webDAV(type: .custom)).fetchOne(db)
			}
			XCTAssertNotNil(firstWebDAVAccountListPosition)
			XCTAssertEqual(0, firstWebDAVAccountListPosition?.position)
			XCTAssertEqual(1, firstWebDAVAccountListPosition?.id)

			let secondWebDAVAccountListPosition = try database.read { db in
				try AccountListPosition.filter(Column("accountUID") == "secondWebdavCloudProviderAccount" && Column("cloudProviderType") == CloudProviderType.webDAV(type: .custom)).fetchOne(db)
			}
			XCTAssertNotNil(secondWebDAVAccountListPosition)
			XCTAssertEqual(1, secondWebDAVAccountListPosition?.position)
			XCTAssertEqual(2, secondWebDAVAccountListPosition?.id)

			let firstDropboxAccountListPosition = try database.read { db in
				try AccountListPosition.filter(Column("accountUID") == "firstDropboxCloudProviderAccount" && Column("cloudProviderType") == CloudProviderType.dropbox).fetchOne(db)
			}
			XCTAssertNotNil(firstDropboxAccountListPosition)
			XCTAssertEqual(0, firstDropboxAccountListPosition?.position)
			XCTAssertEqual(3, firstDropboxAccountListPosition?.id)
		}
	}

	func testDeleteCloudProviderAccountUpdatesPositions() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let cloudAccountManager = CloudProviderAccountDBManager()

			let firstWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "firstWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(firstWebdavCloudProviderAccount)

			let secondWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "secondWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(secondWebdavCloudProviderAccount)

			let thirdWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "thirdWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(thirdWebdavCloudProviderAccount)

			let firstDropboxCloudProviderAccount = CloudProviderAccount(accountUID: "firstDropboxCloudProviderAccount", cloudProviderType: .dropbox)
			try cloudAccountManager.saveNewAccount(firstDropboxCloudProviderAccount)

			_ = try database.write { db in
				try firstWebdavCloudProviderAccount.delete(db)
			}

			let accountListPositionEntryForFirstWebDAVAccount = try database.read { db in
				try AccountListPosition.filter(Column("accountUID") == "firstWebdavCloudProviderAccount").fetchOne(db)
			}
			XCTAssertNil(accountListPositionEntryForFirstWebDAVAccount)

			let firstAccountListPositionForWebDAV = try database.read { db in
				try AccountListPosition.filter(Column("accountUID") == "secondWebdavCloudProviderAccount").fetchOne(db)
			}
			XCTAssertNotNil(firstAccountListPositionForWebDAV)

			let secondAccountListPositionForWebDAV = try database.read { db in
				try AccountListPosition.filter(Column("accountUID") == "thirdWebdavCloudProviderAccount").fetchOne(db)
			}
			XCTAssertNotNil(secondAccountListPositionForWebDAV)

			// Order is preserved: WebDAVAccount2 must come before WebDAVAccount3, even if positions have gaps
			XCTAssertTrue((firstAccountListPositionForWebDAV?.position ?? Int.min) < (secondAccountListPositionForWebDAV?.position ?? Int.min))

			let firstAccountListPositionForDropbox = try database.read { db in
				try AccountListPosition.filter(Column("accountUID") == "firstDropboxCloudProviderAccount").fetchOne(db)
			}
			XCTAssertNotNil(firstAccountListPositionForDropbox)
			XCTAssertEqual(0, firstAccountListPositionForDropbox?.position)
		}
	}

	func testUpdateAccountListPositions() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let cloudAccountManager = CloudProviderAccountDBManager()

			let firstWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "firstWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(firstWebdavCloudProviderAccount)

			let secondWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "secondWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(secondWebdavCloudProviderAccount)

			let thirdWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "thirdWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(thirdWebdavCloudProviderAccount)

			let accounts = try dbManager.getAllAccounts(for: .webDAV(type: .custom))

			XCTAssertEqual(3, accounts.count)

			let accountListPositions = accounts.map { $0.accountListPosition }
			let updatedAccountListPositions: [AccountListPosition] = accountListPositions.map {
				var accountListPosition = $0
				accountListPosition.position! += 1
				return accountListPosition
			}
			try dbManager.updateAccountListPositions(updatedAccountListPositions)

			let updatedAccounts = try dbManager.getAllAccounts(for: .webDAV(type: .custom))
			let fetchedAccountListPositions = updatedAccounts.map { $0.accountListPosition }

			let sortedUpdatedAccountListPositions = updatedAccountListPositions.sorted { $0.position! < $1.position! }
			let sortedFetchedAccountListPositions = fetchedAccountListPositions.sorted { $0.position! < $1.position! }
			XCTAssertEqual(sortedUpdatedAccountListPositions, sortedFetchedAccountListPositions)
		}
	}

	func testGetAllAccountsIsFiltered() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let cloudAccountManager = CloudProviderAccountDBManager()

			let firstWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "firstWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(firstWebdavCloudProviderAccount)

			let secondWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "secondWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(secondWebdavCloudProviderAccount)

			let thirdWebdavCloudProviderAccount = CloudProviderAccount(accountUID: "thirdWebdavCloudProviderAccount", cloudProviderType: .webDAV(type: .custom))
			try cloudAccountManager.saveNewAccount(thirdWebdavCloudProviderAccount)

			let firstDropboxCloudProviderAccount = CloudProviderAccount(accountUID: "firstDropboxCloudProviderAccount", cloudProviderType: .dropbox)
			try cloudAccountManager.saveNewAccount(firstDropboxCloudProviderAccount)

			let webDAVAccounts = try dbManager.getAllAccounts(for: .webDAV(type: .custom))

			let expectedWebDAVAccountListPositions = [AccountListPosition(id: 1, position: 0, accountUID: firstWebdavCloudProviderAccount.accountUID),
			                                          AccountListPosition(id: 2, position: 1, accountUID: secondWebdavCloudProviderAccount.accountUID),
			                                          AccountListPosition(id: 3, position: 2, accountUID: thirdWebdavCloudProviderAccount.accountUID)]
			let expectedWebDAVCloudAccounts = [firstWebdavCloudProviderAccount, secondWebdavCloudProviderAccount, thirdWebdavCloudProviderAccount]
			let expectedWebDAVAccounts = expectedWebDAVAccountListPositions.enumerated().map { index, accountListPosition in
				AccountInfo(cloudProviderAccount: expectedWebDAVCloudAccounts[index], accountListPosition: accountListPosition)
			}
			XCTAssertEqual(expectedWebDAVAccounts, webDAVAccounts)

			let dropboxAccounts = try dbManager.getAllAccounts(for: .dropbox)
			let expectedDropboxAccounts = [AccountInfo(cloudProviderAccount: firstDropboxCloudProviderAccount,
			                                           accountListPosition: AccountListPosition(id: 4, position: 0, accountUID: firstDropboxCloudProviderAccount.accountUID))]
			XCTAssertEqual(expectedDropboxAccounts, dropboxAccounts)

			let googleDriveAccounts = try dbManager.getAllAccounts(for: .googleDrive)
			XCTAssertEqual(0, googleDriveAccounts.count)
		}
	}

	// MARK: Accounts per Cloud Service

	func testHasAccountsCountsLocalFileSystemOnlyWhileAVaultUsesIt() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let iCloudDriveAccount = CloudProviderAccount(accountUID: "iCloud", cloudProviderType: .localFileSystem(type: .iCloudDrive))
			try CloudProviderAccountDBManager().saveNewAccount(iCloudDriveAccount)
			XCTAssertFalse(try dbManager.hasAccounts(for: .localFileSystem(type: .iCloudDrive)))

			let vaultAccount = VaultAccount(vaultUID: "Vault1", delegateAccountUID: iCloudDriveAccount.accountUID, vaultPath: CloudPath("/Vault1"), vaultName: "Vault1")
			try VaultAccountDBManager().saveNewAccount(vaultAccount)
			XCTAssertTrue(try dbManager.hasAccounts(for: .localFileSystem(type: .iCloudDrive)))
			XCTAssertFalse(try dbManager.hasAccounts(for: .localFileSystem(type: .custom)))

			try VaultAccountDBManager().removeAccount(with: vaultAccount.vaultUID)
			XCTAssertFalse(try dbManager.hasAccounts(for: .localFileSystem(type: .iCloudDrive)))
		}
	}

	func testHasAccountsCountsWebDAVPresetAccount() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			try CloudProviderAccountDBManager().saveNewAccount(CloudProviderAccount(accountUID: "nextcloud", cloudProviderType: .webDAV(type: .nextcloud)))
			XCTAssertTrue(try dbManager.hasAccounts(for: .webDAV(type: .nextcloud)))
			XCTAssertFalse(try dbManager.hasAccounts(for: .webDAV(type: .custom)))
			XCTAssertFalse(try dbManager.hasAccounts(for: .webDAV(type: .ownCloud)))
		}
	}

	// MARK: Moving Accounts

	func testMoveAccountKeepsUIDAndVaultAndAppendsToNewType() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let cloudAccountManager = CloudProviderAccountDBManager()
			for accountUID in ["webdav-1", "webdav-2", "webdav-3"] {
				try cloudAccountManager.saveNewAccount(CloudProviderAccount(accountUID: accountUID, cloudProviderType: .webDAV(type: .custom)))
			}
			try cloudAccountManager.saveNewAccount(CloudProviderAccount(accountUID: "nextcloud-1", cloudProviderType: .webDAV(type: .nextcloud)))
			try VaultAccountDBManager().saveNewAccount(VaultAccount(vaultUID: "Vault1", delegateAccountUID: "webdav-2", vaultPath: CloudPath("/Vault1"), vaultName: "Vault1"))

			try cloudAccountManager.moveAccount(with: "webdav-2", to: .webDAV(type: .nextcloud))

			XCTAssertEqual(.webDAV(type: .nextcloud), try cloudAccountManager.getAccount(for: "webdav-2").cloudProviderType)
			XCTAssertEqual(["webdav-1", "webdav-3"], try dbManager.getAllAccounts(for: .webDAV(type: .custom)).map(\.accountUID))
			XCTAssertEqual(["nextcloud-1", "webdav-2"], try dbManager.getAllAccounts(for: .webDAV(type: .nextcloud)).map(\.accountUID))
			XCTAssertEqual("webdav-2", try VaultAccountDBManager().getAccount(with: "Vault1").delegateAccountUID)
			try assertEachAccountHasOnePositionOfItsType()
		}
	}

	func testMoveAccountIntoEmptyType() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let cloudAccountManager = CloudProviderAccountDBManager()
			try cloudAccountManager.saveNewAccount(CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .custom)))

			try cloudAccountManager.moveAccount(with: "webdav-1", to: .webDAV(type: .koofr))

			XCTAssert(try dbManager.getAllAccounts(for: .webDAV(type: .custom)).isEmpty)
			let movedAccounts = try dbManager.getAllAccounts(for: .webDAV(type: .koofr))
			XCTAssertEqual(["webdav-1"], movedAccounts.map(\.accountUID))
			XCTAssertEqual([0], movedAccounts.map(\.listPosition))
			try assertEachAccountHasOnePositionOfItsType()
		}
	}

	func testMoveMissingAccountThrows() throws {
		try withDependencies {
			$0.database = database
		} operation: {
			XCTAssertThrowsError(try CloudProviderAccountDBManager().moveAccount(with: "missing", to: .webDAV(type: .nextcloud))) { error in
				XCTAssertEqual(.accountNotFoundError, error as? CloudProviderAccountError)
			}
		}
	}

	private func assertEachAccountHasOnePositionOfItsType(file: StaticString = #filePath, line: UInt = #line) throws {
		let mismatches = try database.read { db in
			try Int.fetchOne(db, sql: """
			SELECT COUNT(*) FROM cloudProviderAccounts a
			WHERE (SELECT COUNT(*) FROM accountListPosition p WHERE p.accountUID = a.accountUID AND p.cloudProviderType = a.cloudProviderType) != 1
			""")
		}
		XCTAssertEqual(0, mismatches, file: file, line: line)
	}

	func testObserveVaultAccountsNotifiesOnMovedDelegateAccount() async throws {
		try await withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let cloudAccountManager = CloudProviderAccountDBManager()
			try cloudAccountManager.saveNewAccount(CloudProviderAccount(accountUID: "webdav-1", cloudProviderType: .webDAV(type: .custom)))
			try VaultAccountDBManager().saveNewAccount(VaultAccount(vaultUID: "Vault1", delegateAccountUID: "webdav-1", vaultPath: CloudPath("/Vault1"), vaultName: "Vault1"))

			let accountMoved = XCTestExpectation()
			var changeCount = 0
			let observation = dbManager.observeVaultAccounts(onError: { error in
				XCTFail("Observation failed with error: \(error)")
			}, onChange: { _ in
				changeCount += 1
				if changeCount == 2 {
					accountMoved.fulfill()
				}
			})
			defer {
				observation.cancel()
			}

			try cloudAccountManager.moveAccount(with: "webdav-1", to: .webDAV(type: .nextcloud))

			await self.fulfillment(of: [accountMoved], timeout: 120.0)
		}
	}

	// MARK: CloudProviderAccount Observation

	func testObserveCloudProviderAccountsNotifiesOnS3DisplayNameChange() async throws {
		try await withDependencies {
			$0.database = database
		} operation: {
			let dbManager = DatabaseManager()
			let cloudAccountManager = CloudProviderAccountDBManager()

			let s3CloudProviderAccount = CloudProviderAccount(accountUID: "s3CloudProviderAccount", cloudProviderType: .s3(type: .custom))
			try cloudAccountManager.saveNewAccount(s3CloudProviderAccount)
			try await self.database.write { db in
				try S3DisplayName(id: s3CloudProviderAccount.accountUID, displayName: "Old Name").insert(db)
			}

			let displayNameChanged = XCTestExpectation()
			var changeCount = 0
			let observation = dbManager.observeCloudProviderAccounts(onError: { error in
				XCTFail("Observation failed with error: \(error)")
			}, onChange: { _ in
				changeCount += 1
				if changeCount == 2 {
					displayNameChanged.fulfill()
				}
			})
			defer {
				observation.cancel()
			}

			try await self.database.write { db in
				try S3DisplayName(id: s3CloudProviderAccount.accountUID, displayName: "New Name").update(db)
			}

			await self.fulfillment(of: [displayNameChanged], timeout: 120.0)
		}
	}
}

extension VaultListPosition: Equatable {
	public static func == (lhs: VaultListPosition, rhs: VaultListPosition) -> Bool {
		return lhs.id == rhs.id && lhs.position == rhs.position && lhs.vaultUID == rhs.vaultUID
	}
}

extension AccountListPosition: Equatable {
	public static func == (lhs: AccountListPosition, rhs: AccountListPosition) -> Bool {
		return lhs.id == rhs.id && lhs.position == rhs.position && lhs.accountUID == rhs.accountUID
	}
}

extension AccountInfo: Equatable {
	public static func == (lhs: AccountInfo, rhs: AccountInfo) -> Bool {
		return lhs.cloudProviderType == rhs.cloudProviderType && lhs.accountUID == rhs.accountUID && lhs.listPosition == rhs.listPosition
	}
}
