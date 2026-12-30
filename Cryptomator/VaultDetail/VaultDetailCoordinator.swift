//
//  VaultDetailCoordinator.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 20.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import CryptomatorCryptoLib
import CryptomatorFileProvider
import GRDB
import UIKit

class VaultDetailCoordinator: Coordinator {
	var childCoordinators = [Coordinator]()

	var navigationController: UINavigationController
	weak var removedVaultDelegate: RemoveVaultDelegate?
	let vaultInfo: VaultInfo
	private var domain: NSFileProviderDomain {
		NSFileProviderDomain(vaultUID: vaultInfo.vaultUID, displayName: vaultInfo.vaultName)
	}

	init(vaultInfo: VaultInfo, navigationController: UINavigationController) {
		self.vaultInfo = vaultInfo
		self.navigationController = navigationController
	}

	func start() {
		let viewModel = VaultDetailViewModel(vaultInfo: vaultInfo)
		let vaultDetailViewController = VaultDetailViewController(viewModel: viewModel)
		vaultDetailViewController.coordinator = self
		navigationController.pushViewController(vaultDetailViewController, animated: true)
	}

	func unlockVault(_ vault: VaultInfo, biometryTypeName: String) async throws {
		let modalNavigationController = BaseNavigationController()
		let pendingAuthentication = OneShotSignal<Void>()
		let child = VaultDetailUnlockCoordinator(navigationController: modalNavigationController, vault: vault, biometryTypeName: biometryTypeName, pendingAuthentication: pendingAuthentication)
		child.parentCoordinator = self
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
		try await pendingAuthentication.value
	}

	func showKeepUnlockedSettings(currentKeepUnlockedDuration: Bindable<KeepUnlockedDuration>) {
		let viewModel = VaultKeepUnlockedViewModel(currentKeepUnlockedDuration: currentKeepUnlockedDuration, vaultInfo: vaultInfo)
		let keepUnlockedViewController = VaultKeepUnlockedViewController(viewModel: viewModel)
		keepUnlockedViewController.coordinator = self
		navigationController.pushViewController(keepUnlockedViewController, animated: true)
	}

	func renameVault() {
		let provider: CloudProvider
		do {
			provider = try CloudProviderDBManager.shared.getProvider(with: vaultInfo.delegateAccountUID)
		} catch {
			handleError(error, for: navigationController.topViewController ?? navigationController)
			return
		}
		let viewModel = RenameVaultViewModel(provider: provider,
		                                     vaultInfo: vaultInfo,
		                                     domain: domain)
		let renameVaultViewController = RenameVaultViewController(viewModel: viewModel)
		renameVaultViewController.coordinator = self
		navigationController.pushViewController(renameVaultViewController, animated: true)
	}

	func moveVault() {
		let provider: CloudProvider
		do {
			provider = try CloudProviderDBManager.shared.getProvider(with: vaultInfo.delegateAccountUID)
		} catch {
			handleError(error, for: navigationController.topViewController ?? navigationController)
			return
		}
		let child = MoveVaultCoordinator(vaultInfo: vaultInfo,
		                                 provider: provider,
		                                 navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}

	func signInAgain() {
		Task {
			let hostViewController = await navigationController.settledPresentingViewController()
			guard (try? await reauthenticate(vaultInfo.cloudProviderAccount, from: hostViewController)) != nil else {
				return
			}
			let presentingViewController = await navigationController.settledPresentingViewController()
			let hud = ProgressHUD()
			hud.show(text: nil, presentingViewController: presentingViewController)
			await hud.transformToSelfDismissingSuccess()
		}
	}

	func editAccount() {
		showEdit(for: vaultInfo.cloudProviderAccount)
	}

	func checkServerKey() {
		checkServerKey(ofAccountWithUID: vaultInfo.delegateAccountUID)
	}

	func relinkVault() {
		let child = RelinkVaultCoordinator(vaultInfo: vaultInfo, viewModel: RelinkVaultViewModel(vaultInfo: vaultInfo), navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}

	func removedVault() {
		removedVaultDelegate?.removedVault(vaultInfo)
	}

	func changeVaultPassword() {
		let viewModel = CurrentPasswordViewModel(vault: vaultInfo)
		let currentPasswordViewController = CurrentPasswordViewController(viewModel: viewModel)
		currentPasswordViewController.coordinator = self
		navigationController.pushViewController(currentPasswordViewController, animated: true)
	}

	func showRecoveryKey() {
		let modalNavigationController = BaseNavigationController()
		let child = ShowRecoveryKeyCoordinator(navigationController: modalNavigationController, vault: vaultInfo)
		child.parentCoordinator = self
		childCoordinators.append(child)
		navigationController.topViewController?.present(modalNavigationController, animated: true)
		child.start()
	}

	func resetPassword() {
		let viewModel = RecoveryKeyEntryViewModel(vault: vaultInfo)
		let recoveryKeyEntryViewController = RecoveryKeyEntryViewController(viewModel: viewModel)
		recoveryKeyEntryViewController.coordinator = self
		navigationController.pushViewController(recoveryKeyEntryViewController, animated: true)
	}

	func showShareVault() {
		let child = ShareVaultCoordinator(vaultInfo: vaultInfo, navigationController: navigationController)
		child.parentCoordinator = self
		childCoordinators.append(child)
		child.start()
	}

	/// UIKit keeps the sheets on screen when the details go, but their buttons only work as long as this coordinator exists. The sheet of a running sign-in stays, because its authenticator keeps it working.
	func closeSheets() {
		closeSheets(of: self)
	}

	/// UIKit doesn't tell the delegate about a dismissal from code, so this calls it directly. Otherwise, an unlock that waits for its sheet would never end.
	private func closeSheets(of coordinator: Coordinator) {
		for child in coordinator.childCoordinators {
			closeSheets(of: child)
			if let delegate = child as? UIAdaptivePresentationControllerDelegate, let presentationController = child.navigationController.presentationController {
				child.navigationController.presentingViewController?.dismiss(animated: true)
				delegate.presentationControllerDidDismiss?(presentationController)
			}
		}
	}
}

extension VaultDetailCoordinator: DefaultAccountReauthenticationBehavior, DefaultServerKeyCheckBehavior, DefaultShowEditAccountBehavior {}

extension VaultDetailCoordinator: VaultNaming {
	func setVaultName(_ name: String) {
		guard let topViewController = navigationController.topViewController, topViewController is RenameVaultViewController else {
			return
		}
		navigationController.popViewController(animated: true)
	}
}

extension VaultDetailCoordinator: VaultPasswordChanging {
	func verifiedCurrentPassword(_ currentPassword: String) {
		guard let topViewController = navigationController.topViewController, topViewController is CurrentPasswordViewController else {
			return
		}
		showChangePasswordScreen(authorization: .currentPassword(currentPassword))
	}

	func rejectedCurrentPassword() {
		guard let topViewController = navigationController.topViewController, topViewController is ChangePasswordViewController,
		      let currentPasswordViewController = navigationController.viewControllers.lazy.compactMap({ $0 as? CurrentPasswordViewController }).last else {
			return
		}
		navigationController.popToViewController(currentPasswordViewController, animated: true)
		currentPasswordViewController.showIncorrectPasswordError()
	}

	func verifiedRecoveryKey(_ masterkey: Masterkey) {
		guard let topViewController = navigationController.topViewController, topViewController is RecoveryKeyEntryViewController else {
			return
		}
		showChangePasswordScreen(authorization: .recoveryKey(masterkey))
	}

	func changedPassword() {
		guard let topViewController = navigationController.topViewController, topViewController is ChangePasswordViewController,
		      let vaultDetailViewController = navigationController.viewControllers.last(where: { $0 is VaultDetailViewController }) else {
			return
		}
		navigationController.popToViewController(vaultDetailViewController, animated: true)
	}

	private func showChangePasswordScreen(authorization: ChangePasswordAuthorization) {
		let passwordManagerEntry = PasswordManagerEntry.password(vaultName: vaultInfo.vaultName, vaultUID: vaultInfo.vaultUID)
		let viewModel = ChangePasswordViewModel(vault: vaultInfo, domain: domain, authorization: authorization, passwordManagerEntry: passwordManagerEntry)
		let changePasswordViewController = ChangePasswordViewController(viewModel: viewModel)
		changePasswordViewController.coordinator = self
		navigationController.pushViewController(changePasswordViewController, animated: true)
	}
}

protocol RemoveVaultDelegate: AnyObject {
	func removedVault(_ vault: VaultInfo)
}
