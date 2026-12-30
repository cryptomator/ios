//
//  VaultListViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 06.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import Dependencies
import FileProvider
import Foundation
import GRDB

class VaultListViewModel: ViewModel, VaultListViewModelProtocol {
	var error: AnyPublisher<Error, Never> {
		errorPublisher.eraseToAnyPublisher()
	}

	let headerTitle = LocalizedString.getValue("vaultList.header.title")
	let emptyListMessage = LocalizedString.getValue("vaultList.emptyList.message")
	var vaultCellViewModels: [VaultCellViewModel]
	var rowUIDs: [String] {
		vaultCellViewModels.map { $0.vault.vaultUID }
	}

	private let dbManager: DatabaseManager
	private let vaultManager: VaultDBManager
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let uploadKeeper: UploadKeeper
	@Dependency(\.fileProviderConnector) private var fileProviderConnector
	private var observation: DatabaseCancellable?
	private lazy var subscribers = Set<AnyCancellable>()
	private lazy var errorPublisher = PassthroughSubject<Error, Never>()
	private lazy var databaseChangedPublisher = CurrentValueSubject<Result<[TableViewCellViewModel], Error>, Never>(.success([]))
	private var removedRow = false

	convenience init() {
		self.init(dbManager: DatabaseManager.shared, vaultManager: VaultDBManager.shared)
	}

	init(dbManager: DatabaseManager, vaultManager: VaultDBManager, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(), uploadKeeper: UploadKeeper = .shared) {
		self.dbManager = dbManager
		self.vaultManager = vaultManager
		self.signInStatusManager = signInStatusManager
		self.uploadKeeper = uploadKeeper
		self.vaultCellViewModels = [VaultCellViewModel]()
		NotificationCenter.default.publisher(for: .vaultRelinkDidFinish).sink { [weak self] _ in
			self?.startRefreshingVaultLockStates()
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: .accountAccessWasDenied).merge(with: NotificationCenter.default.publisher(for: .accountAccessDidRecover)).sink { [weak self] _ in
			self?.refreshAccountAccessStates()
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: .accountAccessRecoveryVaultLockDidSettle).sink { [weak self] notification in
			self?.vaultLockDidSettle(notification)
		}.store(in: &subscribers)
		uploadKeeper.$pendingUploads.sink { [weak self] pendingUploads in
			self?.showPendingUploads(pendingUploads)
		}.store(in: &subscribers)
	}

	private func showPendingUploads(_ pendingUploads: [String: PendingUploads]) {
		for vault in vaultCellViewModels.map(\.vault) where vault.pendingUploads.value != pendingUploads[vault.vaultUID] {
			vault.pendingUploads.value = pendingUploads[vault.vaultUID]
			if let isUnlocked = pendingUploads[vault.vaultUID]?.isVaultUnlocked {
				vault.vaultIsUnlocked.value = isUnlocked
			}
		}
	}

	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never> {
		observation = dbManager.observeVaultAccounts(onError: { error in
			DDLogError("Observe vault accounts failed with error: \(error)")
			self.databaseChangedPublisher.send(.failure(error))
		}, onChange: { _ in
			do {
				try self.refreshItems()
				self.startRefreshingVaultLockStates()
				if !self.removedRow {
					self.databaseChangedPublisher.send(.success(self.vaultCellViewModels))
				}
			} catch {
				DDLogError("RefreshItems failed with error: \(error)")
				self.databaseChangedPublisher.send(.failure(error))
			}
			self.removedRow = false
		})
		return databaseChangedPublisher.eraseToAnyPublisher()
	}

	func refreshItems() throws {
		var vaults = try dbManager.getAllVaults()
		vaults.sort { $0.listPosition < $1.listPosition }
		vaultCellViewModels = vaults.map { VaultCellViewModel(vault: $0) }
		showPendingUploads(uploadKeeper.pendingUploads)
	}

	var removeButtonTitle: String {
		LocalizedString.getValue("common.button.remove")
	}

	func removeAlert(unsentFiles: UnsentFiles) -> ListViewModelAlertContent {
		return ListViewModelAlertContent(title: LocalizedString.getValue("vaultList.remove.alert.title"),
		                                 message: unsentFiles.removalMessage(forKey: "vaultList.remove.alert.message"))
	}

	func countUnsentFiles(ofRowWithUID uid: String) async -> UnsentFiles {
		return await fileProviderConnector.countUnsentFiles(inVaultsWithUIDs: [uid])
	}

	func moveRow(at sourceIndex: Int, to destinationIndex: Int) throws {
		let movedVault = vaultCellViewModels.remove(at: sourceIndex)
		vaultCellViewModels.insert(movedVault, at: destinationIndex)
		try updateVaultListPositions()
		databaseChangedPublisher.send(.success(vaultCellViewModels))
	}

	func removeRow(at index: Int) throws {
		removedRow = true
		let removedVaultCell = vaultCellViewModels.remove(at: index)
		do {
			_ = try vaultManager.removeVault(withUID: removedVaultCell.vault.vaultUID)
		} catch {
			removedRow = false
			throw error
		}
	}

	func lockVault(_ vaultInfo: VaultInfo) async throws {
		let domainIdentifier = NSFileProviderDomainIdentifier(vaultInfo.vaultUID)
		let xpc: XPC<VaultLocking> = try await fileProviderConnector.getXPC(serviceName: .vaultLocking, domainIdentifier: domainIdentifier)
		defer {
			fileProviderConnector.invalidateXPC(xpc)
		}
		xpc.proxy.lockVault(domainIdentifier: domainIdentifier)
		vaultInfo.vaultIsUnlocked.value = false
	}

	func refreshVaultLockStates() async {
		for vaultCellViewModel in vaultCellViewModels {
			let vault = vaultCellViewModel.vault
			vault.relinkNeed.value = vaultManager.relinkNeed(forVaultUID: vault.vaultUID)
		}
		refreshAccountAccessStates()
		await withTaskGroup(of: Void.self) { group in
			for vaultCellViewModel in vaultCellViewModels {
				group.addTask {
					await self.checkVaultUnlockStatus(of: vaultCellViewModel)
				}
				group.addTask {
					await self.releaseAbandonedMaintenanceMode(of: vaultCellViewModel)
				}
			}
		}
	}

	private func refreshAccountAccessStates() {
		for vaultCellViewModel in vaultCellViewModels {
			let vault = vaultCellViewModel.vault
			vault.signInRequired.value = signInStatusManager.isSignInRequired(forAccountUID: vault.delegateAccountUID)
			vault.serverKeyChanged.value = signInStatusManager.isServerKeyChanged(forAccountUID: vault.delegateAccountUID)
			vault.credentialMissing.value = vaultManager.credentialMissing(forVaultUID: vault.vaultUID)
		}
	}

	private func vaultLockDidSettle(_ notification: Notification) {
		guard notification.userInfo?[AccountAccessRecovery.vaultLockSucceededKey] as? Bool == true, let vaultUID = notification.object as? String else {
			return
		}
		vaultCellViewModels.first(where: { $0.vault.vaultUID == vaultUID })?.vault.vaultIsUnlocked.value = false
	}

	private func startRefreshingVaultLockStates() {
		Task {
			await refreshVaultLockStates()
		}
	}

	private func checkVaultUnlockStatus(of vaultCellViewModel: VaultCellViewModel) async {
		let vault = vaultCellViewModel.vault
		let domainIdentifier = NSFileProviderDomainIdentifier(vault.vaultUID)
		do {
			let xpc: XPC<VaultLocking> = try await fileProviderConnector.getXPC(serviceName: .vaultLocking, domainIdentifier: domainIdentifier)
			defer {
				fileProviderConnector.invalidateXPC(xpc)
			}
			let isUnlocked = await xpc.proxy.getIsUnlockedVault(domainIdentifier: domainIdentifier)
			DDLogDebug("Vault \(vault.vaultUID) unlock status: \(isUnlocked ? "Unlocked" : "Locked")")
			vault.vaultIsUnlocked.value = isUnlocked
		} catch {
			DDLogError("Failed to check unlock status for vault \(vault.vaultUID): \(error)")
		}
	}

	private func releaseAbandonedMaintenanceMode(of vaultCellViewModel: VaultCellViewModel) async {
		await fileProviderConnector.releaseAbandonedMaintenanceMode(domainIdentifier: NSFileProviderDomainIdentifier(vaultCellViewModel.vault.vaultUID))
	}

	private func updateVaultListPositions() throws {
		for i in vaultCellViewModels.indices {
			vaultCellViewModels[i].vault.listPosition = i
		}
		let updatedVaultListPositions = vaultCellViewModels.map { $0.vault.vaultListPosition }
		try dbManager.updateVaultListPositions(updatedVaultListPositions)
	}
}
