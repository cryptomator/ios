//
//  SFTPAuthenticating.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessSFTP
import Foundation

protocol SFTPAuthenticating: AnyObject {
	func authenticated(with credential: SFTPCredential)
	func cancel()
}
