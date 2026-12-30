//
//  SettingsViewModel.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 04.06.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCommonCore
import CryptomatorFileProvider
import Dependencies
import Foundation
import StoreKit

enum SettingsButtonAction: String {
	case showAbout
	case sendLogFile
	case clearCache
	case showTrustedHubHosts
	case showCloudServices
	case showContact
	case showRateApp
	case showShortcutsGuide
	case showUnlockFullVersion
	case showUpgradeToLifetime
	case showManageSubscriptions
	case restorePurchase
}

nonisolated enum SettingsSection: Int {
	case unlockFullVersionSection = 0
	case cloudServiceSection
	case cacheSection
	case hubSection
	case aboutSection
	case debugSection
	case miscSection
}

class SettingsViewModel: TableViewModel<SettingsSection> {
	override var title: String? {
		return LocalizedString.getValue("settings.title")
	}

	override var sections: [Section<SettingsSection>] {
		return _sections
	}

	override func getFooterTitle(for section: Int) -> String? {
		guard sections[section].id == .aboutSection, hasFullVersion else { return nil }
		return LocalizedString.getValue("settings.aboutCryptomator.hasFullVersion.footer")
	}

	var isRestoringPurchase: AnyPublisher<Bool, Never> {
		return restorePurchaseCellViewModel.isLoading.$value.eraseToAnyPublisher()
	}

	var showDebugModeWarning: AnyPublisher<Void, Never> {
		return showDebugModeWarningPublisher.eraseToAnyPublisher()
	}

	private var hasFullVersion: Bool {
		cryptomatorSettings.hasRunningSubscription || cryptomatorSettings.fullVersionUnlocked
	}

	private var _sections: [Section<SettingsSection>] {
		var sections: [Section<SettingsSection>] = []
		if !hasFullVersion {
			sections.append(Section(id: .unlockFullVersionSection, elements: [unlockFullVersionCellViewModel, restorePurchaseCellViewModel]))
		}
		sections.append(contentsOf: [
			Section(id: .cloudServiceSection, elements: [
				ButtonCellViewModel.createDisclosureButton(action: SettingsButtonAction.showCloudServices, title: LocalizedString.getValue("settings.cloudServices"))
			]),
			Section(id: .cacheSection, elements: [
				cacheSizeCellViewModel,
				clearCacheButtonCellViewModel
			]),
			Section(id: .hubSection, elements: [
				ButtonCellViewModel.createDisclosureButton(action: SettingsButtonAction.showTrustedHubHosts, title: LocalizedString.getValue("settings.hub.trustedHosts"))
			]),
			Section(id: .aboutSection, elements: aboutSectionElements),
			Section(id: .debugSection, elements: [
				debugModeViewModel,
				ButtonCellViewModel<SettingsButtonAction>(action: .sendLogFile, title: LocalizedString.getValue("settings.sendLogFile"))
			]),
			Section(id: .miscSection, elements: [
				ButtonCellViewModel(action: SettingsButtonAction.showShortcutsGuide, title: LocalizedString.getValue("settings.shortcutsGuide")),
				ButtonCellViewModel(action: SettingsButtonAction.showContact, title: LocalizedString.getValue("settings.contact")),
				ButtonCellViewModel(action: SettingsButtonAction.showRateApp, title: LocalizedString.getValue("settings.rateApp"))
			])
		])
		return sections
	}

	private var aboutSectionElements: [TableViewCellViewModel] {
		var elements: [TableViewCellViewModel] = [
			ButtonCellViewModel.createDisclosureButton(action: SettingsButtonAction.showAbout, title: LocalizedString.getValue("settings.aboutCryptomator"))
		]
		if cryptomatorSettings.hasRunningSubscription {
			elements.append(ButtonCellViewModel.createDisclosureButton(action: SettingsButtonAction.showManageSubscriptions, title: LocalizedString.getValue("settings.manageSubscriptions")))
			if !cryptomatorSettings.fullVersionUnlocked {
				elements.append(ButtonCellViewModel.createDisclosureButton(action: SettingsButtonAction.showUpgradeToLifetime, title: LocalizedString.getValue("settings.upgradeToLifetime")))
			}
		}
		return elements
	}

	private var unlockFullVersionCellViewModel: ButtonCellViewModel<SettingsButtonAction> {
		let detailTitle: String
		if let trialExpirationDate = cryptomatorSettings.trialExpirationDate, trialExpirationDate > Date() {
			let formatter = DateFormatter()
			formatter.dateStyle = .short
			detailTitle = String(format: LocalizedString.getValue("settings.unlockFullVersion.trialExpirationDate"), formatter.string(from: trialExpirationDate))
		} else {
			detailTitle = LocalizedString.getValue("settings.unlockFullVersion.detail")
		}
		let image = UIImage(systemName: "checkmark.seal.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))
		return ButtonCellViewModel.createDisclosureButton(action: .showUnlockFullVersion, title: LocalizedString.getValue("settings.unlockFullVersion"), detailTitle: detailTitle, image: image, cellStyle: .subtitle)
	}

	private let restorePurchaseCellViewModel = LoadingButtonCellViewModel<SettingsButtonAction>(action: .restorePurchase, title: LocalizedString.getValue("purchase.restorePurchase.button"))
	private let cacheSizeCellViewModel = LoadingWithLabelCellViewModel(title: LocalizedString.getValue("settings.cacheSize"))
	private let clearCacheButtonCellViewModel = ButtonCellViewModel<SettingsButtonAction>(action: .clearCache, title: LocalizedString.getValue("settings.clearCache"), isEnabled: false)
	private var cryptomatorSettings: CryptomatorSettings
	private let iapManager: IAPManager

	private lazy var debugModeViewModel: SwitchCellViewModel = {
		let viewModel = SwitchCellViewModel(title: LocalizedString.getValue("settings.debugMode"), isOn: cryptomatorSettings.debugModeEnabled)
		bindDebugModeViewModel(viewModel)
		return viewModel
	}()

	@Dependency(\.fileProviderConnector) private var fileProviderConnector
	@Dependency(\.cacheController) private var cacheController

	private var cacheSizeInBytes: Int?
	private var isCacheSizeOutdated = false
	private var isRefreshingCacheSize = false
	private var subscribers = Set<AnyCancellable>()
	private lazy var showDebugModeWarningPublisher = PassthroughSubject<Void, Never>()

	init(cryptomatorSettings: CryptomatorSettings = CryptomatorUserDefaults.shared, iapManager: IAPManager = StoreObserver.shared) {
		self.cryptomatorSettings = cryptomatorSettings
		self.iapManager = iapManager
	}

	/// Only one request runs at a time. A call during a request returns at once and leads to one more, because the running one may miss the latest change.
	func refreshCacheSize() async {
		isCacheSizeOutdated = true
		guard !isRefreshingCacheSize else {
			return
		}
		isRefreshingCacheSize = true
		while isCacheSizeOutdated {
			isCacheSizeOutdated = false
			await requestCacheSize()
		}
		isRefreshingCacheSize = false
	}

	private func requestCacheSize() async {
		let showLoadingTask = cacheSizeInBytes == nil ? Task {
			try await Task.sleep(for: .seconds(0.5))
			try Task.checkCancellation()
			cacheSizeCellViewModel.isLoading.value = true
		} : nil
		do {
			cacheSizeInBytes = try await cacheController.getLocalCacheSizeInBytes()
			clearCacheButtonCellViewModel.isEnabled.value = cacheSizeInBytes != 0
		} catch {
			DDLogError("Settings: refresh cache size failed with error: \(error)")
			// A single vault whose size can't be read makes the request fail, and the caches of the others can still be cleared.
			clearCacheButtonCellViewModel.isEnabled.value = true
		}
		showLoadingTask?.cancel()
		cacheSizeCellViewModel.isLoading.value = false
		cacheSizeCellViewModel.detailTitle.value = cacheSizeInBytes.map { ByteCountFormatter().string(fromByteCount: Int64($0)) }
	}

	func clearCache() async throws {
		defer {
			// Also after an error, because the caches of other vaults may have been cleared.
			await refreshCacheSize()
		}
		try await cacheController.clearCache()
	}

	func restorePurchase() -> Task<RestoreTransactionsResult, Error> {
		restorePurchaseCellViewModel.isLoading.value = true
		return Task {
			defer {
				restorePurchaseCellViewModel.isLoading.value = false
			}
			do {
				return try await iapManager.restore()
			} catch {
				throw PurchaseError.map(error)
			}
		}
	}

	func enableDebugMode() {
		setDebugMode(enabled: true)
	}

	func disableDebugMode() {
		setDebugMode(enabled: false)
		debugModeViewModel.isOn.value = false
	}

	private func setDebugMode(enabled: Bool) {
		cryptomatorSettings.debugModeEnabled = enabled
		LoggerSetup.setDynamicLogLevel(debugModeEnabled: enabled)
		notifyFileProviderAboutLogLevelUpdate()
	}

	private func bindDebugModeViewModel(_ viewModel: SwitchCellViewModel) {
		viewModel.isOnButtonPublisher.sink { [weak self] isOn in
			if isOn {
				self?.showDebugModeWarningPublisher.send()
			} else {
				self?.setDebugMode(enabled: false)
			}
		}.store(in: &subscribers)
		restorePurchaseCellViewModel.isLoading.$value.map { !$0 }.assign(to: \.isEnabled.value, on: viewModel).store(in: &subscribers)
	}

	private func notifyFileProviderAboutLogLevelUpdate() {
		Task {
			guard let xpc: XPC<LogLevelUpdating> = try? await fileProviderConnector.getXPC(serviceName: .logLevelUpdating, domain: nil) else {
				return
			}
			xpc.proxy.logLevelUpdated()
			fileProviderConnector.invalidateXPC(xpc)
		}
	}
}
