//
//  URLComponents+ServerAddress.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

nonisolated extension URLComponents {
	init?(serverAddress: String) {
		let trimmedServer = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
		// A leading scheme only: `URLComponents` parses `host:8443` as scheme `host`, and `://` may also occur inside a query.
		let hasScheme = trimmedServer.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
		guard var components = URLComponents(string: hasScheme ? trimmedServer : "https://\(trimmedServer)"),
		      let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
		      let host = components.host, !host.isEmpty,
		      components.percentEncodedUser == nil, components.percentEncodedPassword == nil else {
			return nil
		}
		components.lowercaseScheme()
		components.trimTrailingSlashes()
		self = components
	}
}
