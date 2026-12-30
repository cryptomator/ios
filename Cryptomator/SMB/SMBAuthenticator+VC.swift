//
//  SMBAuthenticator+VC.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 29.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

extension SMBAuthenticator {
	static func authenticate(from viewController: UIViewController) async throws -> SMBCredential {
		return try await ServerLoginCoordinator.logIn(from: viewController) { $0.makeForm(with: SMBAuthenticationViewModel()) }
	}
}
