//
//  CreateNewVaultCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 17.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

class CreateNewVaultCoordinator: AccountListing, CloudChoosing, DefaultShowEditAccountBehavior, DefaultAccountSelectionBehavior, Coordinator {
	var navigationController: UINavigationController
	var childCoordinators = [Coordinator]()
	weak var parentCoordinator: Coordinator?

	private let vaultName: String

	init(navigationController: UINavigationController, vaultName: String) {
		self.navigationController = navigationController
		self.vaultName = vaultName
	}

	func start() {
		let viewModel = ChooseCloudViewModel(builtInClouds: [.localFileSystem(type: .iCloudDrive), .dropbox, .googleDrive, .microsoftGraph(type: .oneDrive), .microsoftGraph(type: .sharePoint), .pCloud, .box, .webDAV(type: .custom), .s3(type: .custom), .localFileSystem(type: .custom)], questionHeader: LocalizedString.getValue("addVault.createNewVault.chooseCloud.header"))
		let chooseCloudVC = ChooseCloudViewController(viewModel: viewModel)
		chooseCloudVC.title = LocalizedString.getValue("addVault.createNewVault.title")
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
		let child = AuthenticatedCreateNewVaultCoordinator(navigationController: navigationController, provider: provider, account: account, vaultName: vaultName)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	func close() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}

	// MARK: - LocalFileSystemProvider Flow

	private func startLocalFileSystemAuthenticationFlow(for localFileSystemType: LocalFileSystemType) {
		let child = CreateNewLocalVaultCoordinator(vaultName: vaultName, navigationController: navigationController, selectedLocalFileSystem: localFileSystemType)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	func startAuthenticatedLocalFileSystemCreateNewVaultFlow(credential: LocalFileSystemCredential, account: CloudProviderAccount, item: Item) {
		let provider: CloudProvider
		do {
			provider = try LocalFileSystemProvider(rootURL: credential.rootURL)
		} catch {
			handleError(error, for: navigationController)
			return
		}
		let child = AuthenticatedCreateNewVaultCoordinator(navigationController: navigationController, provider: provider, account: account, vaultName: vaultName)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.chooseItem(item)
	}
}

private class AuthenticatedCreateNewVaultCoordinator: FolderChoosing, VaultCreating, Coordinator {
	var navigationController: UINavigationController
	var childCoordinators = [Coordinator]()
	weak var parentCoordinator: CreateNewVaultCoordinator?

	let provider: CloudProvider
	let account: CloudProviderAccount
	let vaultName: String

	init(navigationController: UINavigationController, provider: CloudProvider, account: CloudProviderAccount, vaultName: String) {
		self.navigationController = navigationController
		self.provider = provider
		self.account = account
		self.vaultName = vaultName
	}

	func start() {
		showItems(for: CloudPath("/"))
	}

	// MARK: - FolderChoosing

	func showItems(for path: CloudPath) {
		let viewModel = CreateNewVaultChooseFolderViewModel(vaultName: vaultName, cloudPath: path, provider: provider)
		let chooseFolderVC = CreateNewVaultChooseFolderViewController(with: viewModel)
		chooseFolderVC.coordinator = self
		navigationController.pushViewController(chooseFolderVC, animated: true)
	}

	func close() {
		parentCoordinator?.close()
	}

	func chooseItem(_ item: Item) {
		guard let vaultFolder = item as? Folder else {
			handleError(VaultCoordinatorError.wrongItemType, for: navigationController)
			return
		}
		let viewModel = CreateNewVaultPasswordViewModel(vaultPath: vaultFolder.path, account: account, vaultUID: UUID().uuidString)
		let passwordVC = CreateNewVaultPasswordViewController(viewModel: viewModel)
		passwordVC.coordinator = self
		navigationController.pushViewController(passwordVC, animated: true)
	}

	func showCreateNewFolder(parentPath: CloudPath, delegate: ChooseFolderViewModelProtocol?) {
		let modalNavigationController = BaseNavigationController()
		let child = AuthenticatedFolderCreationCoordinator(navigationController: modalNavigationController, provider: provider, parentPath: parentPath)
		child.parentCoordinator = self
		child.delegate = delegate
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
	}

	func handleError(error: Error) {
		navigationController.popViewController(animated: true)
		if let topViewController = navigationController.topViewController {
			handleError(error, for: topViewController)
		}
	}

	// MARK: - VaultCreating

	func showRecoveryKey(_ recoveryKey: String, forVaultWithName name: String, vaultUID: String) {
		let passwordManagerEntry = PasswordManagerEntry.recoveryKey(vaultName: name, vaultUID: vaultUID)
		let viewModel = RecoveryKeyViewModel(vaultName: name, recoveryKey: recoveryKey, passwordManagerEntry: passwordManagerEntry, doneButtonTitle: LocalizedString.getValue("common.button.next"), remindsToSave: true, canResetPassword: true)
		let recoveryKeyViewController = RecoveryKeyViewController(viewModel: viewModel) { [weak self] in
			self?.showSuccessfullyAddedVault(withName: name, vaultUID: vaultUID)
		}
		// Remove the previous ViewControllers so that the user cannot navigate to the previous screens.
		navigationController.setViewControllers([recoveryKeyViewController], animated: true)
	}

	private func showSuccessfullyAddedVault(withName name: String, vaultUID: String) {
		let child = AddVaultSuccessCoordinator(title: LocalizedString.getValue("addVault.createNewVault.title"), vaultName: name, vaultUID: vaultUID, navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}
}

class AuthenticatedFolderCreationCoordinator: NSObject, FolderCreating, ChildCoordinator, UIAdaptivePresentationControllerDelegate {
	weak var parentCoordinator: Coordinator?
	weak var delegate: ChooseFolderViewModelProtocol?
	var childCoordinators = [Coordinator]()
	var navigationController: UINavigationController
	private let provider: CloudProvider
	private let parentPath: CloudPath

	init(navigationController: UINavigationController, provider: CloudProvider, parentPath: CloudPath) {
		self.navigationController = navigationController
		self.provider = provider
		self.parentPath = parentPath
		super.init()
		navigationController.presentationController?.delegate = self
	}

	func start() {
		let viewModel = CreateNewFolderViewModel(parentPath: parentPath, provider: provider)
		let createNewFolderVC = CreateNewFolderViewController(viewModel: viewModel)
		createNewFolderVC.coordinator = self
		navigationController.pushViewController(createNewFolderVC, animated: false)
	}

	func createdNewFolder(at folderPath: CloudPath) {
		navigationController.dismiss(animated: true)
		delegate?.addItem(CloudItemMetadata(name: folderPath.lastPathComponent, cloudPath: folderPath, itemType: .folder, lastModifiedDate: nil, size: nil))
		if let folderChoosingParentCoordinator = parentCoordinator as? FolderChoosing {
			folderChoosingParentCoordinator.showItems(for: folderPath)
		}
		parentCoordinator?.childDidFinish(self)
	}

	func stop() {
		navigationController.dismiss(animated: true)
		parentCoordinator?.childDidFinish(self)
	}

	// MARK: - UIAdaptivePresentationControllerDelegate

	func presentationControllerDidDismiss(_: UIPresentationController) {
		parentCoordinator?.childDidFinish(self)
	}
}
