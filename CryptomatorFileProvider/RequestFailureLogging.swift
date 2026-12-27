//
//  RequestFailureLogging.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCommonCore
import FileProvider
import Foundation

/// Only for a request of Files or a shortcut. A failure of background work is logged with `DDLogError` whatever its reason is, because only errors reach the log without the debug mode.
public func logRequestFailure(of request: String, error: Error) {
	if error.isRoutineRequestFailure {
		DDLogInfo("\(request) failed with \(error)")
	} else {
		DDLogError("\(request) failed with \(error)")
	}
}

private extension Error {
	/// Whether the request failed in normal use: the name is taken, the user cancelled, or the vault is locked. A login that the cloud refused is no locked vault, although Files gets `notAuthenticated` for both.
	var isRoutineRequestFailure: Bool {
		if self is CancellationError || self is UnlockMonitorError {
			return true
		}
		if (self as? CocoaError)?.code == .userCancelled {
			return true
		}
		guard let fileProviderError = self as? NSFileProviderError else {
			return false
		}
		return fileProviderError.code == .filenameCollision || fileProviderError.userInfo[NSUnderlyingErrorKey] is UnlockError
	}
}
