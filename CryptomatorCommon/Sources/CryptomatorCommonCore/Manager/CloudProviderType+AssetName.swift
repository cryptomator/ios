//
//  CloudProviderType+AssetName.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

public extension CloudProviderType {
	var storageAssetName: String {
		switch self {
		case .box:
			return "box"
		case .dropbox:
			return "dropbox"
		case .googleDrive:
			return "google-drive"
		case let .localFileSystem(type):
			return type.storageAssetName
		case let .microsoftGraph(type):
			return type.storageAssetName
		case .pCloud:
			return "pcloud"
		case .s3:
			return "s3"
		case let .webDAV(type):
			return type.storageAssetName
		}
	}

	var vaultAssetName: String {
		return "\(storageAssetName)-vault"
	}

	var selectedVaultAssetName: String {
		return "\(vaultAssetName)-selected"
	}
}

private extension LocalFileSystemType {
	var storageAssetName: String {
		switch self {
		case .custom:
			return "file-provider"
		case .iCloudDrive:
			return "icloud-drive"
		}
	}
}

private extension MicrosoftGraphType {
	var storageAssetName: String {
		switch self {
		case .oneDrive:
			return "onedrive"
		case .sharePoint:
			return "sharepoint"
		}
	}
}

private extension WebDAVType {
	var storageAssetName: String {
		switch self {
		case .custom:
			return "webdav"
		case .oneAndOne:
			return "webdav-one-and-one"
		case .disroot:
			return "webdav-disroot"
		case .freenetcloud:
			return "webdav-freenetcloud"
		case .gmx:
			return "webdav-gmx"
		case .hiDriveIONOS:
			return "webdav-hidrive-ionos"
		case .hiDriveStrato:
			return "webdav-hidrive-strato"
		case .icedrive:
			return "webdav-icedrive"
		case .kDrive:
			return "webdav-kdrive"
		case .koofr:
			return "webdav-koofr"
		case .magentaCloud:
			return "webdav-magentacloud"
		case .mailboxOrg:
			return "webdav-mailbox-org"
		case .mailRu:
			return "webdav-mail-ru"
		case .nextcloud:
			return "webdav-nextcloud"
		case .openCloud:
			return "webdav-opencloud"
		case .ownCloud:
			return "webdav-owncloud"
		case .seafile:
			return "webdav-seafile"
		case .stack:
			return "webdav-stack"
		case .switchDrive:
			return "webdav-switchdrive"
		case .syncwerk:
			return "webdav-syncwerk"
		case .webDE:
			return "webdav-web-de"
		case .woelkli:
			return "webdav-woelkli"
		case .yandexDisk:
			return "webdav-yandex-disk"
		}
	}
}
