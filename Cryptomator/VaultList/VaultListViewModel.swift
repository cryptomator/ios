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
	private let missingLoginCheck: MissingLoginCheck
	@Dependency(\.fileProviderConnector) private var fileProviderConnector
	private var observation: DatabaseCancellable?
	private lazy var subscribers = Set<AnyCancellable>()
	private lazy var errorPublisher = PassthroughSubject<Error, Never>()
	private lazy var databaseChangedPublisher = CurrentValueSubject<Result<[TableViewCellViewModel], Error>, Never>(.success([]))
	/// What `refreshItems` last read for each vault UID. Kept apart from the rows, because the vault details update the `VaultInfo` of a row. `nil` until the first read succeeds.
	private var storedVaults: [String: StoredVault]?

	convenience init() {
		self.init(dbManager: DatabaseManager.shared, vaultManager: VaultDBManager.shared)
	}

	init(dbManager: DatabaseManager, vaultManager: VaultDBManager, signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(), uploadKeeper: UploadKeeper = .shared, missingLoginCheck: MissingLoginCheck = MissingLoginCheck()) {
		self.dbManager = dbManager
		self.vaultManager = vaultManager
		self.signInStatusManager = signInStatusManager
		self.uploadKeeper = uploadKeeper
		self.missingLoginCheck = missingLoginCheck
		self.vaultCellViewModels = [VaultCellViewModel]()
		NotificationCenter.default.publisher(for: .vaultRelinkDidFinish).sink { [weak self] _ in
			self?.startRefreshingVaultLockStates()
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: .accountAccessWasDenied).merge(with: NotificationCenter.default.publisher(for: .accountAccessDidRecover)).sink { [weak self] notification in
			guard let self else {
				return
			}
			self.refreshAccountAccessStates(of: self.vaultCellViewModels.map(\.vault).filter { $0.delegateAccountUID == notification.object as? String })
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
				let rowsChanged = try self.refreshItems()
				self.startRefreshingVaultLockStates()
				if rowsChanged {
					self.databaseChangedPublisher.send(.success(self.vaultCellViewModels))
				}
			} catch {
				DDLogError("RefreshItems failed with error: \(error)")
				self.databaseChangedPublisher.send(.failure(error))
			}
		})
		return databaseChangedPublisher.eraseToAnyPublisher()
	}

	/// Keeps the row of a vault whose stored vault and account are still the same, so that the visible cells stay bound to it.
	/// - Returns: Whether the rows changed. The first successful read always counts as a change, so that an empty list is published too.
	@discardableResult
	func refreshItems() throws -> Bool {
		var vaults = try dbManager.getAllVaults()
		vaults.sort { $0.listPosition < $1.listPosition }
		let shownRows = Dictionary(uniqueKeysWithValues: vaultCellViewModels.map { ($0.vault.vaultUID, $0) })
		let refreshedRows = vaults.map { vault in
			guard let shownRow = shownRows[vault.vaultUID], storedVaults?[vault.vaultUID] == StoredVault(vault) else {
				return VaultCellViewModel(vault: vault)
			}
			shownRow.vault.listPosition = vault.listPosition
			return shownRow
		}
		let rowsChanged = storedVaults == nil || !refreshedRows.elementsEqual(vaultCellViewModels, by: ===)
		storedVaults = Dictionary(uniqueKeysWithValues: vaults.map { ($0.vaultUID, StoredVault($0)) })
		vaultCellViewModels = refreshedRows
		showPendingUploads(uploadKeeper.pendingUploads)
		return rowsChanged
	}

	var removeButtonTitle: String {
		LocalizedString.getValue("common.button.remove")
	}

	func removeAlert(unsentFiles: UnsentFiles) -> ListViewModelAlertContent {
		return .vaultRemoval(unsentFiles: unsentFiles)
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

	func removeRow(at index: Int, acceptedLoss _: UnsentFiles) throws {
		let removedVaultCell = vaultCellViewModels[index]
		_ = try vaultManager.removeVault(withUID: removedVaultCell.vault.vaultUID)
		vaultCellViewModels.removeAll { $0 === removedVaultCell }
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
		refreshAccountAccessStates(of: vaultCellViewModels.map(\.vault))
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

	private func refreshAccountAccessStates(of vaults: [VaultInfo]) {
		for vault in vaults {
			vault.refreshSignInRequired(signInStatusManager: signInStatusManager, missingLoginCheck: missingLoginCheck)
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

private struct StoredVault: Equatable {
	let vaultAccount: VaultAccount
	let cloudProviderAccount: CloudProviderAccount

	init(_ vault: VaultInfo) {
		self.vaultAccount = vault.vaultAccount
		self.cloudProviderAccount = vault.cloudProviderAccount
	}
}
