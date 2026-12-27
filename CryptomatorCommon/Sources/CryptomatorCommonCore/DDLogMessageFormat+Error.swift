//
//  DDLogMessageFormat+Error.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 27.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Foundation
import GRDB
import MSAL

/// Users can export the logs. The full error can hold cleartext: a `FileManager` error names the path it failed on, a collision error carries the existing item, and an error for the unlock sheet carries the vault name.
public extension DDLogMessageFormat.StringInterpolation {
	mutating func appendInterpolation(_ error: Error) {
		appendInterpolation(error.logDescription)
	}

	mutating func appendInterpolation(_ error: Error?) {
		appendInterpolation(error?.logDescription ?? "nil")
	}
}

private extension Error {
	var logDescription: String {
		if let databaseError = self as? DatabaseError {
			return databaseError.removingRowValues().description
		}
		let error = self as NSError
		var description = "\(error.domain) \(error.code)"
		if let enumCaseName = enumCaseName {
			description += " \(enumCaseName)"
		}
		// The code itself only says "internal error" for most failures of a Microsoft login.
		if let internalCode = error.userInfo[MSALInternalErrorCodeKey] as? Int {
			description += " internal \(internalCode)"
		}
		if let underlyingError = error.userInfo[NSUnderlyingErrorKey] as? Error {
			description += " (\(underlyingError.logDescription))"
		}
		return description
	}

	/// Leaves out the associated values, which can hold cleartext.
	private var enumCaseName: String? {
		let mirror = Mirror(reflecting: self)
		guard mirror.displayStyle == .enum else {
			return nil
		}
		if let caseWithAssociatedValues = mirror.children.first {
			return caseWithAssociatedValues.label
		}
		return String(describing: self)
	}
}
