//
//  OpenExistingVaultCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 18.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import AppAuth
import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommon
import CryptomatorCommonCore
import Foundation
import UIKit

class OpenExistingVaultCoordinator: AccountListing, CloudChoosing, DefaultShowEditAccountBehavior, DefaultAccountSelectionBehavior, Coordinator {
	var navigationController: UINavigationController
	var childCoordinators = [Coordinator]()
	weak var parentCoordinator: AddVaultCoordinator?
	private let vaultManager: VaultDBManager

	init(navigationController: UINavigationController, vaultManager: VaultDBManager = VaultDBManager.shared) {
		self.navigationController = navigationController
		self.vaultManager = vaultManager
	}

	func start() {
		let viewModel = ChooseCloudViewModel(builtInClouds: [.localFileSystem(type: .iCloudDrive), .dropbox, .googleDrive, .microsoftGraph(type: .oneDrive), .microsoftGraph(type: .sharePoint), .pCloud, .box, .webDAV(type: .custom), .s3(type: .custom), .localFileSystem(type: .custom)], questionHeader: LocalizedString.getValue("addVault.openExistingVault.chooseCloud.header"))
		let chooseCloudVC = ChooseCloudViewController(viewModel: viewModel)
		chooseCloudVC.title = LocalizedString.getValue("addVault.openExistingVault.title")
		chooseCloudVC.coordinator = self
		navigationController.pushViewController(chooseCloudVC, animated: true)
	}

	func showAccountList(for cloudProviderType: CloudProviderType) {
		if case let CloudProviderType.localFileSystem(localFileSystemType) = cloudProviderType {
			startLocalFileSystemAuthenticationFlow(for: localFileSystemType)
		} else {
			let viewModel = AccountListViewModel(with: cloudProviderType)
			let accountListVC = AccountListViewController(with: viewModel)
			accountListVC.coordinator = self
			navigationController.pushViewController(accountListVC, animated: true)
		}
	}

	func showAddAccount(for cloudProviderType: CloudProviderType, from viewController: UIViewController) {
		let authenticator = CloudAuthenticator(accountManager: CloudProviderAccountDBManager.shared)
		Task {
			do {
				let account = try await authenticator.authenticate(cloudProviderType, from: viewController)
				let provider = try CloudProviderDBManager.shared.getProvider(with: account.accountUID)
				startFolderChooser(with: provider, account: account)
			} catch CocoaError.userCancelled {
				return
			} catch {
				handleError(error, for: navigationController)
			}
		}
	}

	func proceedWithValidatedAccount(provider: CloudProvider, account: CloudProviderAccount) {
		startFolderChooser(with: provider, account: account)
	}

	private func startFolderChooser(with provider: CloudProvider, account: CloudProviderAccount) {
		let child = AuthenticatedOpenExistingVaultCoordinator(navigationController: navigationController, provider: provider, account: account, vaultManager: vaultManager)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	func close() {
		parentCoordinator?.close()
	}

	// MARK: - LocalFileSystemProvider Flow

	private func startLocalFileSystemAuthenticationFlow(for localFileSystemType: LocalFileSystemType) {
		let child = OpenExistingLocalVaultCoordinator(navigationController: navigationController, selectedLocalFileSystem: localFileSystemType)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	func startAuthenticatedLocalFileSystemOpenExistingVaultFlow(credential: LocalFileSystemCredential, account: CloudProviderAccount, item: Item) {
		let provider: CloudProvider
		do {
			provider = try LocalFileSystemProvider(rootURL: credential.rootURL)
		} catch {
			handleError(error, for: navigationController)
			return
		}
		let child = AuthenticatedOpenExistingVaultCoordinator(navigationController: navigationController, provider: provider, account: account, vaultManager: vaultManager)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.chooseItem(item)
	}
}

private class AuthenticatedOpenExistingVaultCoordinator: VaultInstalling, FolderChoosing, Coordinator {
	var navigationController: UINavigationController
	var childCoordinators = [Coordinator]()
	weak var parentCoordinator: OpenExistingVaultCoordinator?

	let provider: CloudProvider
	let account: CloudProviderAccount
	private let vaultManager: VaultDBManager

	init(navigationController: UINavigationController, provider: CloudProvider, account: CloudProviderAccount, vaultManager: VaultDBManager) {
		self.navigationController = navigationController
		self.provider = provider
		self.account = account
		self.vaultManager = vaultManager
	}

	func start() {
		showItems(for: CloudPath("/"))
	}

	// MARK: - FolderChoosing

	func showItems(for path: CloudPath) {
		let viewModel = ChooseFolderViewModel(canCreateFolder: false, cloudPath: path, provider: provider)
		let chooseFolderVC = OpenExistingVaultChooseFolderViewController(with: viewModel)
		chooseFolderVC.coordinator = self
		navigationController.pushViewController(chooseFolderVC, animated: true)
	}

	func close() {
		parentCoordinator?.close()
	}

	func chooseItem(_ item: Item) {
		guard let vaultItem = item as? VaultDetailItem else {
			handleError(VaultCoordinatorError.wrongItemType, for: navigationController)
			return
		}
		if vaultItem.isLegacyVault {
			downloadAndProcessExistingLegacyVault(vaultItem)
		} else {
			downloadAndProcessExistingVault(vaultItem)
		}
	}

	private func downloadAndProcessExistingLegacyVault(_ vaultItem: VaultItem) {
		let hud = ProgressHUD()
		hud.show(text: LocalizedString.getValue("addVault.openExistingVault.downloadVault.progress"), presentingViewController: navigationController)
		Task {
			do {
				let downloadedMasterkeyFile = try await vaultManager.downloadMasterkeyFile(delegateAccountUID: account.accountUID, vaultItem: vaultItem)
				await hud.dismiss(animated: true)
				processDownloadedMasterkeyFile(downloadedMasterkeyFile, vaultItem: vaultItem)
			} catch {
				await hud.dismiss(animated: true)
				handleError(error, for: navigationController)
			}
		}
	}

	private func processDownloadedMasterkeyFile(_ downloadedMasterkeyFile: DownloadedMasterkeyFile, vaultItem: VaultItem) {
		let viewModel = OpenExistingLegacyVaultPasswordViewModel(provider: provider,
		                                                         account: account,
		                                                         vault: vaultItem,
		                                                         vaultUID: UUID().uuidString,
		                                                         downloadedMasterkeyFile: downloadedMasterkeyFile)
		let passwordVC = OpenExistingVaultPasswordViewController(viewModel: viewModel)
		passwordVC.coordinator = self
		navigationController.pushViewController(passwordVC, animated: true)
	}

	private func downloadAndProcessExistingVault(_ vaultItem: VaultItem) {
		let hud = ProgressHUD()
		hud.show(text: LocalizedString.getValue("addVault.openExistingVault.downloadVault.progress"), presentingViewController: navigationController)
		Task {
			do {
				let downloadedVaultConfig = try await vaultManager.getUnverifiedVaultConfig(delegateAccountUID: account.accountUID, vaultItem: vaultItem)
				switch VaultConfigHelper.getType(for: downloadedVaultConfig.vaultConfig) {
				case .masterkeyFile:
					let downloadedMasterkeyFile = try await vaultManager.downloadMasterkeyFile(delegateAccountUID: account.accountUID, vaultItem: vaultItem)
					await hud.dismiss(animated: true)
					showPasswordScreen(downloadedVaultConfig: downloadedVaultConfig, downloadedMasterkeyFile: downloadedMasterkeyFile, vaultItem: vaultItem)
				case .hub:
					await hud.dismiss(animated: true)
					handleHubVaultConfig(downloadedVaultConfig, vaultItem: vaultItem)
				case .unknown:
					await hud.dismiss(animated: true)
					handleError(error: VaultProviderFactoryError.unsupportedVaultConfig)
				}
			} catch {
				await hud.dismiss(animated: true)
				handleError(error, for: navigationController)
			}
		}
	}

	private func showPasswordScreen(downloadedVaultConfig: DownloadedVaultConfig, downloadedMasterkeyFile: DownloadedMasterkeyFile, vaultItem: VaultItem) {
		let viewModel = OpenExistingVaultPasswordViewModel(provider: provider, account: account, vault: vaultItem, vaultUID: UUID().uuidString, downloadedVaultConfig: downloadedVaultConfig, downloadedMasterkeyFile: downloadedMasterkeyFile)
		let passwordVC = OpenExistingVaultPasswordViewController(viewModel: viewModel)
		passwordVC.coordinator = self
		navigationController.pushViewController(passwordVC, animated: true)
	}

	private func handleHubVaultConfig(_ downloadedVaultConfig: DownloadedVaultConfig, vaultItem: VaultItem) {
		let child = AddHubVaultCoordinator(navigationController: navigationController,
		                                   downloadedVaultConfig: downloadedVaultConfig,
		                                   vaultUID: UUID().uuidString,
		                                   accountUID: account.accountUID,
		                                   vaultItem: vaultItem)
		child.parentCoordinator = self
		child.delegate = self
		childCoordinators.append(child)
		child.start()
	}

	func showCreateNewFolder(parentPath: CloudPath, delegate: ChooseFolderViewModelProtocol?) {}

	func handleError(error: Error) {
		navigationController.popViewController(animated: true)
		if let topViewController = navigationController.topViewController {
			handleError(error, for: topViewController)
		}
	}

	// MARK: - VaultInstalling

	func showSuccessfullyAddedVault(withName name: String, vaultUID: String) {
		let child = AddVaultSuccessCoordinator(title: LocalizedString.getValue("addVault.openExistingVault.title"), vaultName: name, vaultUID: vaultUID, navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}
}
