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
			showEditForServerAccount(account, getCredential: ServerCredentialManager<SFTPCredential>.shared.getCredential) { $0.makeEditForm(for: $1, ofAccountWithUID: account.accountUID) }
		case .smb:
			showEditForServerAccount(account, getCredential: ServerCredentialManager<SMBCredential>.shared.getCredential) { $0.makeEditForm(for: $1, ofAccountWithUID: account.accountUID) }
		case let .webDAV(type):
			showEditForServerAccount(account, getCredential: ServerCredentialManager<WebDAVCredential>.shared.getCredential) { $0.makeEditForm(for: $1, ofAccountWithUID: account.accountUID, type: type) }
		default:
			return
		}
	}

	private func showEditForS3Account(_ account: CloudProviderAccount, type: S3Type) {
		let displayName: String
		do {
			displayName = try S3CredentialManager.shared.getDisplayName(for: account.accountUID) ?? ""
		} catch {
			handleError(error, for: navigationController)
			return
		}
		showEditForServerAccount(account, getCredential: S3CredentialManager.shared.getCredential) { $0.makeEditForm(for: $1, ofAccountWithUID: account.accountUID, displayName: displayName, type: type) }
	}

	private func showEditForServerAccount<Credential: Sendable>(_ account: CloudProviderAccount, getCredential: (String) throws -> Credential?, makeForm: @escaping (ServerLoginCoordinator<Credential>, Credential?) -> UIViewController) {
		let modalNavigationController = BaseNavigationController()
		let child: ServerLoginCoordinator<Credential>
		do {
			let credential = try getCredential(account.accountUID)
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

	private func checkAccountStillExists(_ account: CloudProviderAccount) throws {
		_ = try CloudProviderAccountDBManager.shared.getAccount(for: account.accountUID)
	}
}
