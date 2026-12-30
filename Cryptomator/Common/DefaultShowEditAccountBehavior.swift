//
//  DefaultShowEditAccountBehavior.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 29.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import UIKit

protocol DefaultShowEditAccountBehavior {}

extension Coordinator where Self: DefaultShowEditAccountBehavior {
	func showEdit(for account: AccountInfo) {
		showEdit(for: account.cloudProviderAccount)
	}

	func showEdit(for account: CloudProviderAccount) {
		switch account.cloudProviderType {
		case let .s3(type):
			showEditForS3Account(account, type: type)
		case .sftp:
			showEditForServerAccount(account, credentialManager: ServerCredentialManager<SFTPCredential>.shared) { $0.makeEditForm(for: $1, ofAccountWithUID: account.accountUID) }
		case .smb:
			showEditForServerAccount(account, credentialManager: ServerCredentialManager<SMBCredential>.shared) { $0.makeEditForm(for: $1, ofAccountWithUID: account.accountUID) }
		case let .webDAV(type):
			showEditForWebDAVAccount(account, type: type)
		default:
			return
		}
	}

	private func showEditForS3Account(_ account: CloudProviderAccount, type: S3Type) {
		let modalNavigationController = BaseNavigationController()
		let child: S3CredentialCoordinator
		do {
			let displayName = try S3CredentialManager.shared.getDisplayName(for: account.accountUID) ?? ""
			if let credential = try S3CredentialManager.shared.getCredential(with: account.accountUID) {
				child = S3CredentialCoordinator(credential: credential, displayName: displayName, type: type, navigationController: modalNavigationController)
			} else {
				try checkAccountStillExists(account)
				child = S3CredentialCoordinator(repairingAccountWithUID: account.accountUID, displayName: displayName, type: type, navigationController: modalNavigationController)
			}
		} catch {
			handleError(error, for: navigationController)
			return
		}
		navigationController.present(modalNavigationController, animated: true)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	private func showEditForServerAccount<Credential: ServerCredential>(_ account: CloudProviderAccount, credentialManager: any ServerCredentialManaging<Credential>, makeForm: @escaping (ServerLoginCoordinator<Credential>, Credential?) -> UIViewController) {
		let modalNavigationController = BaseNavigationController()
		let child: ServerLoginCoordinator<Credential>
		do {
			let credential = try credentialManager.getCredential(with: account.accountUID)
			if credential == nil {
				try checkAccountStillExists(account)
			}
			child = ServerLoginCoordinator(navigationController: modalNavigationController) { makeForm($0, credential) }
		} catch {
			handleError(error, for: navigationController)
			return
		}
		navigationController.present(modalNavigationController, animated: true)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	private func showEditForWebDAVAccount(_ account: CloudProviderAccount, type: WebDAVType) {
		let modalNavigationController = BaseNavigationController()
		let child: WebDAVCredentialCoordinator
		do {
			if let credential = try WebDAVCredentialManager.shared.getCredentialFromKeychain(with: account.accountUID) {
				child = WebDAVCredentialCoordinator(credential: credential, type: type, navigationController: modalNavigationController)
			} else {
				try checkAccountStillExists(account)
				child = WebDAVCredentialCoordinator(repairingAccountWithUID: account.accountUID, type: type, navigationController: modalNavigationController)
			}
		} catch {
			handleError(error, for: navigationController)
			return
		}
		navigationController.present(modalNavigationController, animated: true)
		childCoordinators.append(child)
		child.parentCoordinator = self
		child.start()
	}

	private func checkAccountStillExists(_ account: CloudProviderAccount) throws {
		_ = try CloudProviderAccountDBManager.shared.getAccount(for: account.accountUID)
	}
}
