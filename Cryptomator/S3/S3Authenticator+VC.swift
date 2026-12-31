//
//  S3Authenticator+VC.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 28.06.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import UIKit

extension S3Authenticator {
	static func authenticate(type: S3Type, from viewController: UIViewController) async throws -> S3Credential {
		return try await ServerLoginCoordinator.logIn(from: viewController) { $0.makeForm(with: S3AuthenticationViewModel(type: type)) }
	}
}
