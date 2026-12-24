//
//  CapturingLogger.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 24.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

#if DEBUG
import CocoaLumberjackSwift
import os

/// @unchecked Sendable: adds only guarded state
final class CapturingLogger: DDAbstractLogger, @unchecked Sendable {
	private let capturedMessages = OSAllocatedUnfairLock(initialState: [String]())

	var messages: [String] {
		capturedMessages.withLock { $0 }
	}

	override func log(message logMessage: DDLogMessage) {
		capturedMessages.withLock { $0.append(logMessage.message) }
	}
}
#endif
