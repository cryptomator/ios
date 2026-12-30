//
//  CloudProviderType.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 20.10.20.
//  Copyright © 2020 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation
import GRDB

public enum CloudProviderType: Codable, Equatable, Hashable, DatabaseValueConvertible, Sendable {
	case box
	case dropbox
	case googleDrive
	case localFileSystem(type: LocalFileSystemType)
	case microsoftGraph(type: MicrosoftGraphType)
	case pCloud
	case s3(type: S3Type)
	case sftp
	case smb
	case webDAV(type: WebDAVType)
}

public extension CloudProviderType {
	/// Whether the transfers run only while the process does, because the provider doesn't use `URLSession`.
	var uploadsNeedRunningProcess: Bool {
		switch self {
		case .sftp, .smb:
			return true
		case .box, .dropbox, .googleDrive, .localFileSystem, .microsoftGraph, .pCloud, .s3, .webDAV:
			return false
		}
	}
}

public enum LocalFileSystemType: Codable, CaseIterable, Sendable {
	case custom
	case iCloudDrive
}

/// The case names are persisted as JSON, so a case must never be renamed.
public enum WebDAVType: Codable, CaseIterable, Sendable {
	case custom
	case oneAndOne
	case disroot
	case fastmail
	case freenetcloud
	case gmx
	case hiDriveIONOS
	case hiDriveStrato
	case icedrive
	case kDrive
	case koofr
	case magentaCloud
	case mailboxOrg
	case mailRu
	case nextcloud
	case openCloud
	case ownCloud
	case seafile
	case stack
	case switchDrive
	case syncwerk
	case webDE
	case woelkli
	case yandexDisk
}

/// The case names are persisted as JSON, so a case must never be renamed.
public enum S3Type: Codable, CaseIterable, Sendable {
	case custom
	case akamai
	case amazonS3
	case backblazeB2
	case cloudflareR2
	case digitalOceanSpaces
	case exoscale
	case googleCloudStorage
	case hetzner
	case ionos
	case minIO
	case ovhCloud
	case scaleway
	case storj
	case vultr
	case wasabi
}
