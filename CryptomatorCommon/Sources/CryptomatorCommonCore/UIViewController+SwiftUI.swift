//
//  UIViewController+SwiftUI.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 22.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import SwiftUI
import UIKit

public extension UIViewController {
	func embedSwiftUIView(_ rootView: some View) {
		let child = UIHostingController(rootView: rootView)
		addChild(child)
		view.addSubview(child.view)
		child.didMove(toParent: self)
		child.view.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate(child.view.constraints(equalTo: view))
	}
}
