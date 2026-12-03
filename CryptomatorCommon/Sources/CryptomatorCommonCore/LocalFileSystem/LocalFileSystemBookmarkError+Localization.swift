//
//  LocalFileSystemBookmarkError+Localization.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 02.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Foundation

extension LocalFileSystemBookmarkError: LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .bookmarkNotFound:
			return LocalizedString.getValue("localFileSystemBookmark.error.bookmarkNotFound")
		}
	}
}
