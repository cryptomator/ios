//
//  WindowCover.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 23.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import Combine
import UIKit

/// Keeps a screen out of the app switcher while the scene is inactive. The whole window is covered, because the screen can show the same content in what it presents, such as the preview in the system's print sheet.
class WindowCover {
	private weak var window: UIWindow?
	private lazy var cover: UIView = {
		let cover = UIView()
		cover.backgroundColor = .cryptomatorBackground
		cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		return cover
	}()

	private var subscribers = Set<AnyCancellable>()

	init() {
		NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification).sink { [weak self] _ in
			self?.coverWindow()
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: UIScene.didActivateNotification).sink { [weak self] _ in
			self?.uncoverWindow()
		}.store(in: &subscribers)
	}

	func screenIsAppearing(in window: UIWindow?) {
		self.window = window
		// The scene may have left the foreground before the screen appeared.
		if window?.windowScene?.activationState != .foregroundActive {
			coverWindow()
		}
	}

	func screenDidDisappear() {
		window = nil
		uncoverWindow()
	}

	private func coverWindow() {
		guard let window else {
			return
		}
		cover.frame = window.bounds
		window.addSubview(cover)
	}

	private func uncoverWindow() {
		cover.removeFromSuperview()
	}
}
