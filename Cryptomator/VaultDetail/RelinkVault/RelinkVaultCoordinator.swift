//
//  RelinkVaultCoordinator.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit
import UniformTypeIdentifiers

class RelinkVaultCoordinator: NSObject, PoppingCloseCoordinator {
	weak var parentCoordinator: Coordinator?
	lazy var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController
	let oldTopViewController: UIViewController?
	private let vaultInfo: VaultInfo
	private let viewModel: RelinkVaultViewModelProtocol
	private let cloudProviderManager: CloudProviderManager

	init(vaultInfo: VaultInfo, viewModel: RelinkVaultViewModelProtocol, navigationController: UINavigationController, cloudProviderManager: CloudProviderManager = CloudProviderDBManager.shared) {
		self.vaultInfo = vaultInfo
		self.viewModel = viewModel
		self.navigationController = navigationController
		self.oldTopViewController = navigationController.topViewController
		self.cloudProviderManager = cloudProviderManager
	}

	func start() {
		if case .localFileSystem = vaultInfo.cloudProviderType {
			presentDocumentPicker()
		} else {
			showItems(for: CloudPath("/"))
		}
	}

	private func presentDocumentPicker() {
		let documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
		documentPicker.allowsMultipleSelection = false
		documentPicker.delegate = self
		navigationController.topViewController?.present(documentPicker, animated: true)
	}

	/**
	 A failed relink keeps the folder chooser open, so the user can pick another folder. The document picker has already dismissed itself, thus a local relink ends either way.

	 The progress HUD covers the check and the relink, so no other folder can be picked and no other screen opened until the relink ends.
	 */
	private func relinkVault(checkFolder: @escaping () async throws -> VaultRelinkTarget, relink: @escaping (VaultRelinkTarget) async throws -> Void) {
		Task {
			let presentingViewController = await navigationController.settledPresentingViewController()
			let hud = ProgressHUD()
			hud.show(text: LocalizedString.getValue("relinkVault.progress"), presentingViewController: presentingViewController)
			do {
				let target = try await checkFolder()
				try await relink(target)
				await hud.transformToSelfDismissingSuccess()
				finish()
			} catch {
				await hud.dismiss(animated: true)
				handleError(error, for: presentingViewController)
				finishIfLocalVault()
			}
		}
	}

	private func finishIfLocalVault() {
		if case .localFileSystem = vaultInfo.cloudProviderType {
			finish()
		}
	}

	/**
	 Only the folder chooser of a cloud relink needs popping, a local relink pushes nothing.
	 */
	private func finish() {
		if navigationController.topViewController is ChooseFolderViewController {
			popToOldTopViewController()
		}
		parentCoordinator?.childDidFinish(self)
	}

	private func getProvider() -> CloudProvider? {
		do {
			return try cloudProviderManager.getProvider(with: vaultInfo.delegateAccountUID)
		} catch {
			handleError(error: error)
			return nil
		}
	}
}

extension RelinkVaultCoordinator: FolderChoosing {
	func showItems(for path: CloudPath) {
		guard let provider = getProvider() else {
			return
		}
		let chooseFolderViewModel = ChooseFolderViewModel(canCreateFolder: false, cloudPath: path, provider: provider, accountUID: vaultInfo.delegateAccountUID)
		let chooseFolderViewController = OpenExistingVaultChooseFolderViewController(with: chooseFolderViewModel,
		                                                                             title: LocalizedString.getValue("vaultDetail.button.relinkVault"),
		                                                                             detectedVaultTextFormat: LocalizedString.getValue("relinkVault.detectedVault.text"),
		                                                                             actionButtonTitle: LocalizedString.getValue("relinkVault.detectedVault.relink"))
		chooseFolderViewController.coordinator = self
		navigationController.pushViewController(chooseFolderViewController, animated: true)
	}

	func close() {
		finish()
	}

	func chooseItem(_ item: Item) {
		guard let vaultItem = item as? VaultDetailItem else {
			handleError(VaultCoordinatorError.wrongItemType, for: navigationController)
			return
		}
		guard let provider = getProvider() else {
			return
		}
		let vaultPath = vaultItem.vaultPath
		relinkVault(checkFolder: {
			try await self.viewModel.checkCloudFolder(at: vaultPath, provider: provider)
		}, relink: { target in
			try await self.viewModel.relinkCloudVault(to: vaultPath, validated: target)
		})
	}

	func showCreateNewFolder(parentPath: CloudPath, delegate: ChooseFolderViewModelProtocol?) {}

	func handleError(error: Error) {
		handleError(error, for: navigationController.topViewController ?? navigationController)
	}
}

extension RelinkVaultCoordinator: UIDocumentPickerDelegate {
	func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		guard let rootURL = urls.first else {
			parentCoordinator?.childDidFinish(self)
			return
		}
		relinkVault(checkFolder: {
			try await self.viewModel.checkLocalFolder(at: rootURL)
		}, relink: { target in
			try await self.viewModel.relinkLocalVault(to: rootURL, validated: target)
		})
	}

	func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
		parentCoordinator?.childDidFinish(self)
	}
}
