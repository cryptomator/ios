//
//  RenameVaultViewModelTests.swift
//  CryptomatorTests
//
//  Created by Philipp Schmid on 19.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorFileProvider
import Dependencies
import GRDB
import XCTest
@testable import Cryptomator
@testable import CryptomatorCommonCore

class RenameVaultViewModelTests: SetVaultNameViewModelTests {
	private var vaultManagerMock: VaultManagerMock!
	private var fileProviderConnectorMock: CryptomatorCommonCore.FileProviderConnectorMock!
	private var maintenanceHelperMock: MaintenanceModeHelperMock!

	override func setUp() async throws {
		try await super.setUp()
		setupMocks()
		withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Foo/Bar"), vaultName: "Bar")
			self.viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .dropbox)
		})
	}

	private func setupMocks() {
		vaultManagerMock = VaultManagerMock()
		fileProviderConnectorMock = CryptomatorCommonCore.FileProviderConnectorMock()
		maintenanceHelperMock = MaintenanceModeHelperMock()

		fileProviderConnectorMock.connections.setProxy(maintenanceHelperMock!, for: .maintenanceModeHelper)
	}

	func testRejectsVaultsInTheLocalFileSystem() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Foo/Bar"), vaultName: "Bar")
			let viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .localFileSystem(type: .custom))

			let newVaultName = "Baz"
			self.setVaultName(newVaultName, viewModel: viewModel)
			await XCTAssertThrowsAsyncError(try await viewModel.renameVault()) { error in
				XCTAssertEqual(.vaultNotEligibleForRename, error as? RenameVaultViewModelError)
				XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)
			}
			XCTAssertFalse(self.fileProviderConnectorMock.getXPCServiceNameDomainIdentifierCalled)
			XCTAssertFalse(self.fileProviderConnectorMock.getXPCServiceNameDomainCalled)
		})
	}

	func testRejectsRootVault() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/"), vaultName: "Bar")
			let viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .dropbox)

			let newVaultName = "Baz"
			self.setVaultName(newVaultName, viewModel: viewModel)
			await XCTAssertThrowsAsyncError(try await viewModel.renameVault()) { error in
				XCTAssertEqual(.vaultNotEligibleForRename, error as? RenameVaultViewModelError)
				XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)
				self.checkMaintenanceModeNeitherEnabledNorDisabled()
			}
		})
	}

	func testRenameVault() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let oldVaultName = "Bar"
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Foo/Bar"), vaultName: oldVaultName)
			let viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .dropbox)

			self.vaultManagerMock.moveVaultAccountToClosure = { _, _ in
				XCTAssert(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			}

			XCTAssertEqual("Bar", viewModel.title)
			let newVaultName = "Baz"
			self.setVaultName(newVaultName, viewModel: viewModel)
			XCTAssertEqual("Bar", viewModel.title)
			try await viewModel.renameVault()
			XCTAssertEqual(1, self.vaultManagerMock.moveVaultAccountToCallsCount)
			XCTAssertEqual(CloudPath("/Foo/Baz"), self.vaultManagerMock.moveVaultAccountToReceivedArguments?.targetVaultPath)

			XCTAssertFalse(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			XCTAssertEqual([NSFileProviderDomainIdentifier(vaultAccount.vaultUID)], Set(self.fileProviderConnectorMock.connections.openedDomainIdentifiers(for: .maintenanceModeHelper)))
			XCTAssertEqual([true], self.maintenanceHelperMock.enableMaintenanceModeReceivedMovesVault)

		})
	}

	func testRenameVaultWithOldNameAsSubstring() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Foo/Bar"), vaultName: "Bar")
			let viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .dropbox)

			self.vaultManagerMock.moveVaultAccountToClosure = { _, _ in
				XCTAssert(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			}

			let newVaultName = "Bar1"
			self.setVaultName(newVaultName, viewModel: viewModel)
			try await viewModel.renameVault()
			XCTAssertEqual(1, self.vaultManagerMock.moveVaultAccountToCallsCount)
			XCTAssertEqual(CloudPath("/Foo/Bar1"), self.vaultManagerMock.moveVaultAccountToReceivedArguments?.targetVaultPath)

			XCTAssertFalse(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			XCTAssertEqual([NSFileProviderDomainIdentifier(vaultAccount.vaultUID)], Set(self.fileProviderConnectorMock.connections.openedDomainIdentifiers(for: .maintenanceModeHelper)))

		})
	}

	func testRenameVaultWithSameName() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Foo/Bar"), vaultName: "Bar")
			let viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .dropbox)

			self.setVaultName(vaultAccount.vaultName, viewModel: viewModel)
			try await viewModel.renameVault()
			XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)

			XCTAssertFalse(self.fileProviderConnectorMock.getXPCServiceNameDomainCalled)
			XCTAssertFalse(self.fileProviderConnectorMock.getXPCServiceNameDomainIdentifierCalled)
		})
	}

	func testEnableMaintenanceModeFailed() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Foo/Bar"), vaultName: "Bar")
			let viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .dropbox)

			let newVaultName = "Baz"
			self.setVaultName(newVaultName, viewModel: viewModel)

			self.maintenanceHelperMock.enableMaintenanceModeClosure = { _, reply in reply(MaintenanceModeError.runningCloudTask as NSError) }

			await XCTAssertThrowsAsyncError(try await viewModel.renameVault()) { error in
				XCTAssertEqual(.runningCloudTask, error as? MaintenanceModeError)
				XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)
			}
			XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)
			XCTAssertFalse(self.maintenanceHelperMock.disableMaintenanceModeCalled)
		})
	}

	func testDisableMaintenanceModeAfterVaultMoveFailure() async throws {
		try await withDependencies({
			$0.fileProviderConnector = fileProviderConnectorMock
		}, operation: {
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: UUID().uuidString, vaultPath: CloudPath("/Foo/Bar"), vaultName: "Bar")
			let viewModel = self.createViewModel(vaultAccount: vaultAccount, cloudProviderType: .dropbox)

			let newVaultName = "Baz"
			self.setVaultName(newVaultName, viewModel: viewModel)

			self.vaultManagerMock.moveVaultAccountToThrowableError = CloudProviderError.itemAlreadyExists

			await XCTAssertThrowsAsyncError(try await viewModel.renameVault()) { error in
				XCTAssertEqual(.itemAlreadyExists, error as? CloudProviderError)
			}
			XCTAssert(self.maintenanceHelperMock.enableMaintenanceModeCalled)
			XCTAssertFalse(self.maintenanceHelperMock.isMaintenanceModeEnabled)
			XCTAssertFalse(self.vaultManagerMock.moveVaultAccountToCalled)
		})
	}

	private func createViewModel(vaultAccount: VaultAccount, cloudProviderType: CloudProviderType) -> RenameVaultViewModel {
		let cloudProviderAccount = CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: cloudProviderType)
		let vaultListPosition = VaultListPosition(id: 1, position: 1, vaultUID: vaultAccount.vaultUID)
		let vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: vaultListPosition)
		let domain = NSFileProviderDomain(vaultUID: vaultInfo.vaultUID, displayName: vaultInfo.vaultName)
		return RenameVaultViewModel(provider: CloudProviderMock(), vaultInfo: vaultInfo, domain: domain, vaultManager: vaultManagerMock)
	}

	private func checkMaintenanceModeEnabledThenDisabled() {
//		XCTAssertEqual(1, maintenanceManagerMock.enableMaintenanceModeCallsCount)
//		XCTAssertEqual(1, maintenanceManagerMock.disableMaintenanceModeCallsCount)
	}

	private func checkMaintenanceModeNeitherEnabledNorDisabled() {
//		XCTAssertFalse(maintenanceManagerMock.enableMaintenanceModeCalled)
//		XCTAssertFalse(maintenanceManagerMock.disableMaintenanceModeCalled)
	}
}
