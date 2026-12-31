//
//  RelinkVaultViewModelTests.swift
//  CryptomatorTests
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Dependencies
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

class RelinkVaultViewModelTests: AddLocalVaultViewModelTestCase {
	private var vaultManagerMock: VaultManagerMock!
	private var fileProviderConnectorMock: CryptomatorCommonCore.FileProviderConnectorMock!
	private var maintenanceHelperMock: MaintenanceModeHelperMock!
	private var vaultInfo: VaultInfo!

	override func setUp() async throws {
		try await super.setUp()
		vaultManagerMock = VaultManagerMock()
		fileProviderConnectorMock = CryptomatorCommonCore.FileProviderConnectorMock()
		maintenanceHelperMock = MaintenanceModeHelperMock()
		fileProviderConnectorMock.connections.setProxy(maintenanceHelperMock!, for: .maintenanceModeHelper)
		let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Vault"), vaultName: "Vault")
		let cloudProviderAccount = CloudProviderAccount(accountUID: vaultAccount.delegateAccountUID, cloudProviderType: .localFileSystem(type: .custom))
		vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: VaultListPosition(id: 1, position: 1, vaultUID: vaultAccount.vaultUID))
	}

	func testCheckLocalFolderWithoutVaultThrowsNoVaultFound() async throws {
		let viewModel = createViewModel()

		await XCTAssertThrowsAsyncError(try await viewModel.checkLocalFolder(at: tmpDirURL)) { error in
			XCTAssertEqual(.noVaultFound, error as? OpenExistingLocalVaultViewModelError)
		}
		XCTAssertFalse(vaultManagerMock.checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLCalled)
	}

	func testRefusedFolderMakesNoLockOrRelinkCall() async throws {
		try createVault(at: tmpDirURL)
		let viewModel = createViewModel()

		vaultManagerMock.checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReturnValue = VaultRelinkTarget(match: .mismatch, configToken: nil, masterkeyFileData: nil)
		await XCTAssertThrowsAsyncError(try await viewModel.checkLocalFolder(at: tmpDirURL)) { error in
			XCTAssertEqual(.differentVault, error as? RelinkVaultViewModelError)
		}

		vaultManagerMock.checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLThrowableError = VaultAccountManagerError.vaultAccountAlreadyExists
		await XCTAssertThrowsAsyncError(try await viewModel.checkLocalFolder(at: tmpDirURL)) { error in
			XCTAssertEqual(.vaultAccountAlreadyExists, error as? VaultAccountManagerError)
		}
		assertNoLockOrRelinkCall()
	}

	func testCheckCloudFolderRefusesOtherVault() async throws {
		let viewModel = createViewModel()
		vaultManagerMock.checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReturnValue = VaultRelinkTarget(match: .mismatch, configToken: nil, masterkeyFileData: nil)

		await XCTAssertThrowsAsyncError(try await viewModel.checkCloudFolder(at: CloudPath("/Moved"), provider: CryptomatorCommonCore.CloudProviderMock())) { error in
			XCTAssertEqual(.differentVault, error as? RelinkVaultViewModelError)
		}
		assertNoLockOrRelinkCall()
	}

	func testCheckReturnsMatchingFolderWithoutLockOrRelinkCall() async throws {
		try createVault(at: tmpDirURL)
		let viewModel = createViewModel()
		vaultManagerMock.checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReturnValue = VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil)

		let target = try await viewModel.checkLocalFolder(at: tmpDirURL)
		XCTAssertEqual(.match, target.match)
		XCTAssertEqual(vaultInfo.vaultUID, vaultManagerMock.checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReceivedArguments?.vaultUID)
		XCTAssertEqual(tmpDirURL, vaultManagerMock.checkRelinkTargetForVaultUIDProviderVaultPathLocalRootURLReceivedArguments?.localRootURL)
		assertNoLockOrRelinkCall()
	}

	func testRelinkLocalVaultRunsInMaintenanceMode() async throws {
		let viewModel = createViewModel()
		let target = VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil)
		vaultManagerMock.relinkLocalVaultAccountRootURLValidatedClosure = { _, _, _ in
			XCTAssert(self.maintenanceHelperMock.isMaintenanceModeEnabled)
		}
		let relinkDidFinish = XCTNSNotificationExpectation(name: .vaultRelinkDidFinish)
		let vaultUID = vaultInfo.vaultUID
		relinkDidFinish.handler = { notification in
			notification.object as? String == vaultUID
		}

		try await viewModel.relinkLocalVault(to: tmpDirURL, validated: target)
		XCTAssertFalse(maintenanceHelperMock.isMaintenanceModeEnabled)
		XCTAssertEqual([NSFileProviderDomainIdentifier(vaultInfo.vaultUID)], Set(fileProviderConnectorMock.connections.openedDomainIdentifiers(for: .maintenanceModeHelper)))
		XCTAssertEqual([false], maintenanceHelperMock.enableMaintenanceModeReceivedMovesVault)
		XCTAssertEqual(1, vaultManagerMock.relinkLocalVaultAccountRootURLValidatedCallsCount)
		XCTAssertEqual(vaultInfo.vaultAccount, vaultManagerMock.relinkLocalVaultAccountRootURLValidatedReceivedArguments?.account)
		XCTAssertEqual(tmpDirURL, vaultManagerMock.relinkLocalVaultAccountRootURLValidatedReceivedArguments?.rootURL)
		await fulfillment(of: [relinkDidFinish], timeout: 120.0)
	}

	func testRelinkCloudVaultRunsInMaintenanceMode() async throws {
		let viewModel = createViewModel()
		let targetVaultPath = CloudPath("/Moved")
		vaultManagerMock.relinkCloudVaultAccountToValidatedClosure = { _, _, _ in
			XCTAssert(self.maintenanceHelperMock.isMaintenanceModeEnabled)
		}

		try await viewModel.relinkCloudVault(to: targetVaultPath, validated: VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil))
		XCTAssertFalse(maintenanceHelperMock.isMaintenanceModeEnabled)
		XCTAssertEqual([NSFileProviderDomainIdentifier(vaultInfo.vaultUID)], Set(fileProviderConnectorMock.connections.openedDomainIdentifiers(for: .maintenanceModeHelper)))
		XCTAssertEqual([false], maintenanceHelperMock.enableMaintenanceModeReceivedMovesVault)
		XCTAssertEqual(1, vaultManagerMock.relinkCloudVaultAccountToValidatedCallsCount)
		XCTAssertEqual(vaultInfo.vaultAccount, vaultManagerMock.relinkCloudVaultAccountToValidatedReceivedArguments?.account)
		XCTAssertEqual(targetVaultPath, vaultManagerMock.relinkCloudVaultAccountToValidatedReceivedArguments?.targetVaultPath)
	}

	func testFailedRelinkPostsNoRelinkDidFinish() async throws {
		let viewModel = createViewModel()
		vaultManagerMock.relinkLocalVaultAccountRootURLValidatedThrowableError = CocoaError(.fileWriteUnknown)
		let relinkDidFinish = XCTNSNotificationExpectation(name: .vaultRelinkDidFinish)
		relinkDidFinish.isInverted = true

		await XCTAssertThrowsAsyncError(try await viewModel.relinkLocalVault(to: tmpDirURL, validated: VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil)))
		await fulfillment(of: [relinkDidFinish], timeout: 0.1)
	}

	// MARK: - Helper

	private func createViewModel() -> RelinkVaultViewModel {
		return withDependencies {
			$0.fileProviderConnector = fileProviderConnectorMock
		} operation: {
			RelinkVaultViewModel(vaultInfo: vaultInfo, vaultManager: vaultManagerMock)
		}
	}

	private func assertNoLockOrRelinkCall(file: StaticString = #filePath, line: UInt = #line) {
		XCTAssertFalse(maintenanceHelperMock.enableMaintenanceModeCalled, file: file, line: line)
		XCTAssertFalse(vaultManagerMock.relinkLocalVaultAccountRootURLValidatedCalled, file: file, line: line)
		XCTAssertFalse(vaultManagerMock.relinkCloudVaultAccountToValidatedCalled, file: file, line: line)
	}
}
