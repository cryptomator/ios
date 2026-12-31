//
//  WebDAVAuthenticator+VC.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 08.04.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

extension WebDAVAuthenticator {
	static func authenticate(type: WebDAVType, from viewController: UIViewController) async throws -> WebDAVCredential {
		return try await ServerLoginCoordinator.logIn(from: viewController) { $0.makeForm(with: WebDAVAuthenticationViewModel(type: type)) }
	}
}
