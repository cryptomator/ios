//
//  UploadPauseError.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

/// Why an upload stopped although nothing went wrong. `UploadTaskRecord` stores the domain and the code, so neither may change.
enum UploadPauseError: Int, Error, CustomNSError, LocalizedError {
	/// Another try can finish the upload.
	case outOfTime = 1
	/// The time that iOS gives the extension isn't enough for this upload.
	case needsOpenApp = 2

	static let errorDomain = "org.cryptomator.UploadPauseError"

	var errorCode: Int {
		return rawValue
	}

	var errorDescription: String? {
		return LocalizedString.getValue("fileProvider.error.uploadPaused")
	}
}
