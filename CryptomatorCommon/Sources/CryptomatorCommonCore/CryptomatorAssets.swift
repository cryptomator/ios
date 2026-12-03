//
//  CryptomatorAssets.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 03.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import UIKit

public extension Bundle {
	static var cryptomatorCommonCore: Bundle {
		.module
	}
}

public extension UIImage {
	convenience init?(cryptomatorAsset name: String) {
		self.init(named: name, in: .module, compatibleWith: nil)
	}
}
