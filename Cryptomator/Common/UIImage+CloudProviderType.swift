//
//  UIImage+CloudProviderType.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 07.01.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import UIKit

extension UIImage {
	enum State {
		case normal
		case highlighted
	}

	convenience init?(vaultIconFor cloudProviderType: CloudProviderType, state: UIImage.State) {
		switch state {
		case .normal:
			self.init(cryptomatorAsset: cloudProviderType.vaultAssetName)
		case .highlighted:
			self.init(cryptomatorAsset: cloudProviderType.selectedVaultAssetName)
		}
	}

	convenience init?(storageIconFor cloudProviderType: CloudProviderType) {
		self.init(cryptomatorAsset: cloudProviderType.storageAssetName)
	}
}
