//
//  ListViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 08.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Combine
import CryptomatorCommonCore
import Foundation

protocol ListViewModel {
	var headerTitle: String { get }
	var emptyListMessage: String { get }
	var removeButtonTitle: String { get }
	func removeAlert(unsentFiles: UnsentFiles) -> ListViewModelAlertContent
	func countUnsentFiles(ofRowWithUID uid: String) async -> UnsentFiles
	var rowUIDs: [String] { get }
	func moveRow(at sourceIndex: Int, to destinationIndex: Int) throws
	/// - Parameter acceptedLoss: The unsent files that the user agreed to lose with the row.
	func removeRow(at index: Int, acceptedLoss: UnsentFiles) throws
	func startListenForChanges() -> AnyPublisher<Result<[TableViewCellViewModel], Error>, Never>
}

struct ListViewModelAlertContent {
	let title: String
	let message: String

	static func vaultRemoval(unsentFiles: UnsentFiles) -> ListViewModelAlertContent {
		return ListViewModelAlertContent(title: LocalizedString.getValue("vaultList.remove.alert.title"),
		                                 message: unsentFiles.removalMessage(forKey: "vaultList.remove.alert.message"))
	}
}

protocol VaultListViewModelProtocol: ListViewModel {
	func refreshVaultLockStates() async throws
}

protocol AccountListViewModelProtocol: ListViewModel {
	var accounts: [AccountCellContent] { get }
	var accountInfos: [AccountInfo] { get }
	var title: String { get }
	var cloudProviderType: CloudProviderType { get }
	var signOutErrorPublisher: AnyPublisher<Error, Never> { get }
}
