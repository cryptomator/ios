//
//  UIColor+CryptomatorColors.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 28.02.22.
//  Copyright © 2022 Skymatic GmbH. All rights reserved.
//

import SwiftUI
import UIKit

public extension UIColor {
	static var cryptomatorPrimary: UIColor {
		return UIColor(named: "primary", in: .module, compatibleWith: nil)!
	}

	static var cryptomatorBackground: UIColor {
		return UIColor(named: "background", in: .module, compatibleWith: nil)!
	}

	static var cryptomatorYellow: UIColor {
		return UIColor(named: "yellow", in: .module, compatibleWith: nil)!
	}
}

public extension Color {
	static var cryptomatorPrimary: Color {
		Color(UIColor.cryptomatorPrimary)
	}

	static var cryptomatorBackground: Color {
		Color(UIColor.cryptomatorBackground)
	}

	static var cryptomatorYellow: Color {
		Color(UIColor.cryptomatorYellow)
	}
}
