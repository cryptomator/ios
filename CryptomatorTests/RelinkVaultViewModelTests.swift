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
	private var vaultLockingMock: VaultLockingMock!
	private var vaultInfo: VaultInfo!

	override func setUp() async throws {
		try await super.setUp()
		vaultManagerMock = VaultManagerMock()
		fileProviderConnectorMock = CryptomatorCommonCore.FileProviderConnectorMock()
		maintenanceHelperMock = MaintenanceModeHelperMock()
		maintenanceHelperMock.enableMaintenanceModeReplyClosure = { $0(nil) }
		maintenanceHelperMock.disableMaintenanceModeReplyClosure = { $0(nil) }
		vaultLockingMock = VaultLockingMock()
		fileProviderConnectorMock.getXPCServiceNameDomainClosure = { serviceName, _ in
			switch serviceName {
			case .maintenanceModeHelper:
				return self.maintenanceHelperMock!
			case .vaultLocking:
				return self.vaultLockingMock!
			default:
				XCTFail("Get XPC called for unexpected serviceName: \(serviceName)")
				return MockError.notMocked
			}
		}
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

	func testRelinkLocalVaultLocksBeforeRelinking() async throws {
		let viewModel = createViewModel()
		let target = VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil)
		var lockedVaultsBeforeRelink = [NSFileProviderDomainIdentifier]()
		let maintenanceModeEnabled = XCTestExpectation()
		let relinked = XCTestExpectation()
		let maintenanceModeDisabled = XCTestExpectation()
		maintenanceHelperMock.enableMaintenanceModeReplyClosure = {
			maintenanceModeEnabled.fulfill()
			$0(nil)
		}
		maintenanceHelperMock.disableMaintenanceModeReplyClosure = {
			maintenanceModeDisabled.fulfill()
			$0(nil)
		}
		vaultManagerMock.relinkLocalVaultAccountRootURLValidatedClosure = { _, _, _ in
			lockedVaultsBeforeRelink = self.vaultLockingMock.lockedVaults
			relinked.fulfill()
		}
		let relinkDidFinish = XCTNSNotificationExpectation(name: .vaultRelinkDidFinish)
		let vaultUID = vaultInfo.vaultUID
		relinkDidFinish.handler = { notification in
			notification.object as? String == vaultUID
		}

		try await viewModel.relinkLocalVault(to: tmpDirURL, validated: target)
		XCTAssertEqual([NSFileProviderDomainIdentifier(vaultInfo.vaultUID)], lockedVaultsBeforeRelink)
		XCTAssertEqual(1, vaultManagerMock.relinkLocalVaultAccountRootURLValidatedCallsCount)
		XCTAssertEqual(vaultInfo.vaultAccount, vaultManagerMock.relinkLocalVaultAccountRootURLValidatedReceivedArguments?.account)
		XCTAssertEqual(tmpDirURL, vaultManagerMock.relinkLocalVaultAccountRootURLValidatedReceivedArguments?.rootURL)
		await fulfillment(of: [maintenanceModeEnabled, relinked, maintenanceModeDisabled], timeout: 1.0, enforceOrder: true)
		await fulfillment(of: [relinkDidFinish], timeout: 1.0)
	}

	func testRelinkCloudVaultLocksBeforeRelinking() async throws {
		let viewModel = createViewModel()
		let targetVaultPath = CloudPath("/Moved")
		var lockedVaultsBeforeRelink = [NSFileProviderDomainIdentifier]()
		vaultManagerMock.relinkCloudVaultAccountToValidatedClosure = { _, _, _ in
			lockedVaultsBeforeRelink = self.vaultLockingMock.lockedVaults
		}

		try await viewModel.relinkCloudVault(to: targetVaultPath, validated: VaultRelinkTarget(match: .match, configToken: nil, masterkeyFileData: nil))
		XCTAssertEqual([NSFileProviderDomainIdentifier(vaultInfo.vaultUID)], lockedVaultsBeforeRelink)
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
		XCTAssert(vaultLockingMock.lockedVaults.isEmpty, file: file, line: line)
		XCTAssertFalse(maintenanceHelperMock.enableMaintenanceModeReplyCalled, file: file, line: line)
		XCTAssertFalse(vaultManagerMock.relinkLocalVaultAccountRootURLValidatedCalled, file: file, line: line)
		XCTAssertFalse(vaultManagerMock.relinkCloudVaultAccountToValidatedCalled, file: file, line: line)
	}
}
