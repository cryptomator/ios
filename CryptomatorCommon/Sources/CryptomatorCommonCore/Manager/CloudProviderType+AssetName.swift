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
		case let .s3(type):
			return type.storageAssetName
		case .sftp:
			return "sftp"
		case .smb:
			return "smb"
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

private extension S3Type {
	var storageAssetName: String {
		switch self {
		case .custom:
			return "s3"
		case .akamai:
			return "s3-akamai"
		case .amazonS3:
			return "s3-amazon-s3"
		case .backblazeB2:
			return "s3-backblaze-b2"
		case .cloudflareR2:
			return "s3-cloudflare-r2"
		case .digitalOceanSpaces:
			return "s3-digitalocean-spaces"
		case .exoscale:
			return "s3-exoscale"
		case .googleCloudStorage:
			return "s3-google-cloud-storage"
		case .hetzner:
			return "s3-hetzner"
		case .ionos:
			return "s3-ionos"
		case .minIO:
			return "s3-minio"
		case .ovhCloud:
			return "s3-ovhcloud"
		case .scaleway:
			return "s3-scaleway"
		case .storj:
			return "s3-storj"
		case .vultr:
			return "s3-vultr"
		case .wasabi:
			return "s3-wasabi"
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
		case .fastmail:
			return "webdav-fastmail"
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
