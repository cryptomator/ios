//
//  RecoveryKeyViewController.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 21.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import UIKit

class RecoveryKeyViewController: UIViewController {
	private let viewModel: RecoveryKeyViewModel
	private let onDone: () -> Void
	private weak var coveredWindow: UIWindow?
	private lazy var cover: UIView = {
		let cover = UIView()
		cover.backgroundColor = .cryptomatorBackground
		cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		return cover
	}()

	private lazy var subscribers = Set<AnyCancellable>()

	init(viewModel: RecoveryKeyViewModel, onDone: @escaping () -> Void) {
		self.viewModel = viewModel
		self.onDone = onDone
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder _: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		title = viewModel.title
		navigationItem.rightBarButtonItem = UIBarButtonItem(title: viewModel.doneButtonTitle, style: .done, target: self, action: #selector(done))
		// Swiping the sheet down would skip the reminder.
		isModalInPresentation = viewModel.remindsToSave
		embedSwiftUIView(RecoveryKeyView(viewModel: viewModel, onSave: { [weak self] in
			self?.save()
		}))
		NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification).sink { [weak self] _ in
			self?.coverWindow()
		}.store(in: &subscribers)
		NotificationCenter.default.publisher(for: UIScene.didActivateNotification).sink { [weak self] _ in
			self?.uncoverWindow()
		}.store(in: &subscribers)
	}

	override func viewIsAppearing(_ animated: Bool) {
		super.viewIsAppearing(animated)
		coveredWindow = view.window
		// The scene may have left the foreground before this screen appeared.
		if coveredWindow?.windowScene?.activationState != .foregroundActive {
			coverWindow()
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if presentedViewController == nil {
			coveredWindow = nil
			uncoverWindow()
		}
	}

	/// Keeps the key out of the app switcher. The whole window is covered, because the preview in the system's print sheet shows the key as well.
	private func coverWindow() {
		guard let coveredWindow else {
			return
		}
		cover.frame = coveredWindow.bounds
		coveredWindow.addSubview(cover)
	}

	private func uncoverWindow() {
		cover.removeFromSuperview()
	}

	func save() {
		guard let window = view.window else {
			return
		}
		Task {
			// A second tap can arrive before the first one has locked the screen.
			guard !viewModel.isSaving else {
				return
			}
			do {
				try await lockScreen {
					try await viewModel.save(in: window)
				}
			} catch {
				DDLogError("Saving the recovery key failed with error: \(error.domainAndCode)")
				await presentAlert(title: LocalizedString.getValue("recoveryKey.saveFailed.alert.title"), message: LocalizedString.getValue("recoveryKey.saveFailed.alert.message"))
			}
		}
	}

	@objc func done() {
		guard viewModel.needsSaveReminder else {
			onDone()
			return
		}
		let alertController = UIAlertController(title: LocalizedString.getValue("recoveryKey.saveReminder.alert.title"), message: LocalizedString.getValue("recoveryKey.saveReminder.alert.message"), preferredStyle: .alert)
		let continueAction = UIAlertAction(title: LocalizedString.getValue("recoveryKey.saveReminder.alert.continue"), style: .default) { _ in
			self.onDone()
		}
		alertController.addAction(continueAction)
		alertController.addAction(UIAlertAction(title: LocalizedString.getValue("common.button.cancel"), style: .cancel))
		present(alertController, animated: true)
	}
}
