//
//  SFTPAuthenticator+VC.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessSFTP
import CryptomatorCommonCore
import UIKit

extension SFTPAuthenticator {
	static func authenticate(from viewController: UIViewController) async throws -> SFTPCredential {
		return try await ServerLoginCoordinator.logIn(from: viewController) { $0.makeForm(with: SFTPAuthenticationViewModel()) }
	}
}
