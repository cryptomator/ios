//
//  SnapshotVaultListViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 13.12.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

#if SNAPSHOTS
import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Foundation

class SnapshotVaultListViewModel: VaultListViewModelProtocol {
	@Published var showMockVaults = false
	func refreshVaultLockStates() async throws {}

	let headerTitle = LocalizedString.getValue("vaultList.header.title")
	let emptyListMessage = LocalizedString.getValue("vaultList.emptyList.message")
	let removeButtonTitle = ""

	func removeAlert(unsentFiles _: UnsentFiles) -> ListViewModelAlertContent {
		.init(title: "", message: "")
	}

	func countUnsentFiles(ofRowWithUID _: String) async -> UnsentFiles {
		return .count(0)
	}

	var rowUIDs: [String] {
		vaultCellViewModels.map { $0.vault.vaultUID }
	}

	private lazy var vaultCellViewModels: [VaultCellViewModel] = createVaultCells()

	func moveRow(at sourceIndex: Int, to destinationIndex: Int) throws {}

	func removeRow(at index: Int, acceptedLoss _: UnsentFiles) throws {}

	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never> {
		return $showMockVaults.map { showMockVaults in
			let result: Result<[TableViewCellViewModel], Error>
			if showMockVaults {
				result = .success(self.vaultCellViewModels)
			} else {
				result = .success([])
			}
			return result
		}.eraseToAnyPublisher()
	}

	private func createVaultCells() -> [VaultCellViewModel] {
		let cloudProviderAccounts = [
			CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .microsoftGraph(type: .oneDrive)),
			CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .googleDrive),
			CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .dropbox),
			CloudProviderAccount(accountUID: UUID().uuidString, cloudProviderType: .localFileSystem(type: .iCloudDrive))
		]
		let vaultPaths = [
			CloudPath(LocalizedString.getValue("snapshots.main.vault1")),
			CloudPath(LocalizedString.getValue("snapshots.main.vault2")),
			CloudPath(LocalizedString.getValue("snapshots.main.vault3")),
			CloudPath(LocalizedString.getValue("snapshots.main.vault4"))
		]
		let vaults = cloudProviderAccounts.enumerated().map { index, cloudProviderAccount -> VaultInfo in
			let vaultAccount = VaultAccount(vaultUID: UUID().uuidString, delegateAccountUID: cloudProviderAccount.accountUID, vaultPath: vaultPaths[index], vaultName: vaultPaths[index].lastPathComponent)
			let vaultListPosition = VaultListPosition(id: nil, position: index, vaultUID: vaultAccount.vaultUID)
			let vaultInfo = VaultInfo(vaultAccount: vaultAccount, cloudProviderAccount: cloudProviderAccount, vaultListPosition: vaultListPosition)
			if index == 0 {
				vaultInfo.vaultIsUnlocked.value = true
			}
			return vaultInfo
		}
		return vaults.map { VaultCellViewModel(vault: $0) }
	}
}
#endif
