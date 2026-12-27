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
	private let capturedMessages = OSAllocatedUnfairLock(initialState: [(message: String, flag: DDLogFlag)]())

	var messages: [String] {
		capturedMessages.withLock { $0.map(\.message) }
	}

	func messages(with flag: DDLogFlag) -> [String] {
		capturedMessages.withLock { $0.filter { $0.flag == flag }.map(\.message) }
	}

	override func log(message logMessage: DDLogMessage) {
		capturedMessages.withLock { $0.append((logMessage.message, logMessage.flag)) }
	}
}
#endif
