//
//  VaultDetailViewModel.swift
//  Cryptomator
//
//  Created by Philipp Schmid on 29.07.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Combine
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import Dependencies
import GRDB
import LocalAuthentication
import UIKit

protocol VaultDetailViewModelProtocol {
	var numberOfSections: Int { get }
	var vaultUID: String { get }
	var vaultName: String { get }
	var title: Bindable<String> { get }
	var actionPublisher: AnyPublisher<Result<VaultDetailButtonAction, Error>, Never> { get }
	var sectionsDidChange: AnyPublisher<Void, Never> { get }
	var vaultWasRemoved: AnyPublisher<Void, Never> { get }

	func numberOfRows(in section: Int) -> Int
	func cellViewModel(for indexPath: IndexPath) -> BindableTableViewCellViewModel
	func footerViewModel(for section: Int) -> HeaderFooterViewModel?
	func didSelectRow(at indexPath: IndexPath)

	func countUnsentFiles() async -> UnsentFiles
	func removeVault() throws
	func lockVault() async throws
	func refreshVaultStatus() async throws
	func checkMoveLeftovers() async
}

enum VaultDetailButtonAction {
	case signInAgain
	case editAccount
	case checkServerKey
	case relinkVault
	case checkMoveLeftovers
	case openVaultInFilesApp
	case lockVault
	case removeVault
	case showUnlockScreen(vault: VaultInfo, biometryTypeName: String)
	case showRenameVault
	case showMoveVault
	case showChangeVaultPassword
	case showRecoveryKey
	case showResetPassword
	case showKeepUnlockedScreen(currentKeepUnlockedDuration: Bindable<KeepUnlockedDuration>)
	case shareVault
}

private enum VaultDetailSection {
	case signInSection
	case relinkVaultSection
	case moveLeftoverSection
	case uploadSection
	case vaultInfoSection
	case lockingSection
	case shareVaultSection
	case removeVaultSection
	case moveVaultSection
	case changeVaultPasswordSection
	case recoveryKeySection
}

class VaultDetailViewModel: VaultDetailViewModelProtocol {
	let title: Bindable<String>
	var numberOfSections: Int {
		return sections.count
	}

	var vaultUID: String {
		return vaultInfo.vaultUID
	}

	var vaultName: String {
		return vaultInfo.vaultName
	}

	var actionPublisher: AnyPublisher<Result<VaultDetailButtonAction, Error>, Never> {
		return _actionPublisher.eraseToAnyPublisher()
	}

	private let _actionPublisher = PassthroughSubject<Result<VaultDetailButtonAction, Error>, Never>()

	var sectionsDidChange: AnyPublisher<Void, Never> {
		return sectionsDidChangeSubject.eraseToAnyPublisher()
	}

	private let sectionsDidChangeSubject = PassthroughSubject<Void, Never>()

	/// Covers every removal, e.g., the one that signing out of the vault's account causes.
	var vaultWasRemoved: AnyPublisher<Void, Never> {
		return vaultWasRemovedSubject.eraseToAnyPublisher()
	}

	private let vaultWasRemovedSubject = PassthroughSubject<Void, Never>()

	private let vaultInfo: VaultInfo
	private let vaultManager: VaultManager
	private let signInStatusManager: CloudAccountSignInStatusManager
	private let missingLoginCheck: MissingLoginCheck
	@Dependency(\.fileProviderConnector) private var fileProviderConnector
	private let context: LAContext
	private let vaultKeepUnlockedSettings: VaultKeepUnlockedSettings
	private let passwordManager: VaultPasswordManager
	private let moveLeftoverLockManager: MoveLeftoverLockManager
	private let moveLeftoverCheckTimeout: Duration
	private var moveLeftoverState = MoveLeftoverState.none
	private let uploadKeeper: UploadKeeper
	private let uploadCellViewModel = UploadProgressCellViewModel()
	/// `$pendingUploads` publishes before the value is stored.
	private var pendingUploads: PendingUploads?
	private var vaultPath: CloudPath {
		return vaultInfo.vaultPath
	}

	private var subscribers = Set<AnyCancellable>()

	private var sections = [VaultDetailSection]()
	/// Stored rather than computed, because the table crashes when a footer update finds another number of rows than its last reload.
	private var cells = [VaultDetailSection: [BindableTableViewCellViewModel]]()
	private var displayedRelinkNeed: VaultRelinkNeed?
	private var displayedCredentialMissing: Bool
	private var displayedLoginMissing: Bool
	private var displayedServerKeyChanged: Bool
	/// The progress bar makes its row higher, which takes a reload.
	private var displayedUploadProgress = false

	private lazy var lockButton: ButtonCellViewModel<VaultDetailButtonAction> = .init(action: .lockVault, title: LocalizedString.getValue("vaultDetail.button.lock"), isEnabled: vaultInfo.vaultIsUnlocked.value)

	private lazy var keepUnlockedCellViewModel = KeepUnlockedButtonCellViewModel(currentKeepUnlockedDuration: currentKeepUnlockedDuration)

	private func makeCells(biometryTypeName: String?) -> [VaultDetailSection: [BindableTableViewCellViewModel]] {
		return [
			.signInSection: [signInButton],
			.relinkVaultSection: vaultInfo.relinkNeed.value == .hubVaultFolderNotFound ? [] : [
				ButtonCellViewModel<VaultDetailButtonAction>(action: .relinkVault, title: LocalizedString.getValue("vaultDetail.button.relinkVault"))
			],
			.moveLeftoverSection: moveLeftoverSectionCells,
			.uploadSection: [uploadCellViewModel],
			.vaultInfoSection: [
				vaultInfoCellViewModel,
				ButtonCellViewModel<VaultDetailButtonAction>(action: .openVaultInFilesApp, title: LocalizedString.getValue("common.cells.openInFilesApp"))
			],
			.lockingSection: makeLockSectionCells(biometryTypeName: biometryTypeName),
			.shareVaultSection: [
				ButtonCellViewModel<VaultDetailButtonAction>(action: .shareVault, title: LocalizedString.getValue("vaultDetail.button.shareVault"), titleTextColor: .label)
			],
			.moveVaultSection: [
				renameVaultCellViewModel,
				moveVaultCellViewModel
			],
			.changeVaultPasswordSection: [ButtonCellViewModel.createDisclosureButton(action: VaultDetailButtonAction.showChangeVaultPassword, title: LocalizedString.getValue("vaultDetail.button.changeVaultPassword"))],
			.recoveryKeySection: makeRecoveryKeySectionCells(),
			.removeVaultSection: [ButtonCellViewModel<VaultDetailButtonAction>(action: .removeVault, title: LocalizedString.getValue("vaultDetail.button.removeVault"), titleTextColor: .systemRed)]
		]
	}

	private var signInButton: ButtonCellViewModel<VaultDetailButtonAction> {
		if vaultInfo.serverKeyChanged.value, !vaultInfo.credentialMissing.value {
			return ButtonCellViewModel(action: .checkServerKey, title: LocalizedString.getValue("vaultDetail.button.checkServerKey"))
		}
		switch vaultInfo.cloudProviderType.accountRecoveryMode {
		case .editExisting:
			return ButtonCellViewModel(action: .editAccount, title: LocalizedString.getValue("vaultDetail.button.editAccount"))
		case .reauthenticate, .unsupported:
			return ButtonCellViewModel(action: .signInAgain, title: LocalizedString.getValue("vaultDetail.button.signInAgain"))
		}
	}

	private func makeLockSectionCells(biometryTypeName: String?) -> [BindableTableViewCellViewModel] {
		var cells: [BindableTableViewCellViewModel] = [lockButton, keepUnlockedCellViewModel]
		if vaultInfo.vaultConfigType != .hub, let biometryTypeName {
			cells.append(getSwitchCellViewModel(biometryTypeName: biometryTypeName))
		}
		return cells
	}

	private func makeRecoveryKeySectionCells() -> [BindableTableViewCellViewModel] {
		var cells: [BindableTableViewCellViewModel] = [ButtonCellViewModel.createDisclosureButton(action: VaultDetailButtonAction.showRecoveryKey, title: LocalizedString.getValue("vaultDetail.button.showRecoveryKey"))]
		if canReplaceMasterkeyFile {
			cells.append(ButtonCellViewModel.createDisclosureButton(action: VaultDetailButtonAction.showResetPassword, title: LocalizedString.getValue("vaultDetail.button.resetPassword")))
		}
		return cells
	}

	/// A vault without folder access can't reach its masterkey file.
	private var canReplaceMasterkeyFile: Bool {
		return vaultInfo.vaultConfigType == .masterkeyFile && vaultInfo.relinkNeed.value != .folderAccessLost
	}

	/// The extension runs the check only for an unlocked vault, so it's offered only while the vault is unlocked.
	private var moveLeftoverSectionCells: [BindableTableViewCellViewModel] {
		return moveLeftoverSectionShowsUnlocked ? [checkMoveLeftoversButton] : []
	}

	/// The lock state that the move leftover section shows. It changes only together with `sectionsDidChange`, even when the vault list changes the shared `VaultInfo`.
	private var moveLeftoverSectionShowsUnlocked: Bool

	private lazy var checkMoveLeftoversButton = ButtonCellViewModel<VaultDetailButtonAction>(action: .checkMoveLeftovers, title: LocalizedString.getValue("vaultDetail.moveLeftovers.button.checkAgain"))

	private var switchCellViewModel: SwitchCellViewModel?

	private var biometricalUnlockSwitchSubscriber: AnyCancellable?

	private var biometricalUnlockEnabled: Bool {
		do {
			return try passwordManager.hasPassword(forVaultUID: vaultUID)
		} catch {
			DDLogError("biometricalUnlockEnabled failed with error: \(error)")
			return false
		}
	}

	private lazy var sectionFooter: [VaultDetailSection: HeaderFooterViewModel] = [.moveLeftoverSection: moveLeftoverFooterViewModel,
	                                                                               .uploadSection: uploadFooterViewModel,
	                                                                               .vaultInfoSection: makeInfoFooterViewModel(),
	                                                                               .changeVaultPasswordSection: BaseHeaderFooterViewModel(title: LocalizedString.getValue("vaultDetail.changePassword.footer")),
	                                                                               .recoveryKeySection: BaseHeaderFooterViewModel(title: LocalizedString.getValue("vaultDetail.recoveryKey.footer")),
	                                                                               .lockingSection: unlockSectionFooterViewModel,
	                                                                               .shareVaultSection: BaseHeaderFooterViewModel(title: LocalizedString.getValue("vaultDetail.shareVault.footer")),
	                                                                               .removeVaultSection: BaseHeaderFooterViewModel(title: LocalizedString.getValue("vaultDetail.removeVault.footer"))]

	private lazy var uploadFooterViewModel = BaseHeaderFooterViewModel(title: uploadFooterText())

	private lazy var moveLeftoverFooterViewModel = BaseHeaderFooterViewModel(title: moveLeftoverFooterText())

	private lazy var unlockSectionFooterViewModel = UnlockSectionFooterViewModel(vaultUnlocked: vaultInfo.vaultIsUnlocked.value, biometricalUnlockEnabled: biometricalUnlockEnabled, biometryTypeName: context.enrolledBiometricsAuthenticationName(), keepUnlockedDuration: currentKeepUnlockedDuration.value, vaultInfo: vaultInfo)

	private lazy var vaultInfoCellViewModel = BindableTableViewCellViewModel(title: vaultInfo.vaultName, detailTitle: vaultInfo.vaultPath.path, detailTitleTextColor: .secondaryLabel, image: UIImage(vaultIconFor: vaultInfo.cloudProviderType, state: .normal), selectionStyle: .none)
	private lazy var renameVaultCellViewModel = ButtonCellViewModel.createDisclosureButton(action: VaultDetailButtonAction.showRenameVault, title: LocalizedString.getValue("vaultDetail.button.renameVault"), detailTitle: vaultName)
	private lazy var moveVaultCellViewModel = ButtonCellViewModel.createDisclosureButton(action: VaultDetailButtonAction.showMoveVault, title: LocalizedString.getValue("vaultDetail.button.moveVault"), detailTitle: vaultPath.path)
	private lazy var currentKeepUnlockedDuration: Bindable<KeepUnlockedDuration> = {
		let currentKeepUnlockedDuration = vaultKeepUnlockedSettings.getKeepUnlockedDuration(forVaultUID: vaultUID)
		return Bindable(currentKeepUnlockedDuration)
	}()

	private var observation: DatabaseCancellable?

	convenience init(vaultInfo: VaultInfo) {
		self.init(vaultInfo: vaultInfo, vaultManager: VaultDBManager.shared, passwordManager: VaultPasswordKeychainManager(), dbManager: DatabaseManager.shared, vaultKeepUnlockedSettings: VaultKeepUnlockedManager.shared)
	}

	init(vaultInfo: VaultInfo, vaultManager: VaultManager, passwordManager: VaultPasswordManager, dbManager: DatabaseManager, vaultKeepUnlockedSettings: VaultKeepUnlockedSettings, moveLeftoverLockManager: MoveLeftoverLockManager = MoveLeftoverLockDBManager(), moveLeftoverCheckTimeout: Duration = .seconds(60), signInStatusManager: CloudAccountSignInStatusManager = CloudAccountSignInStatusDBManager(), context: LAContext = LAContext(), uploadKeeper: UploadKeeper = .shared, missingLoginCheck: MissingLoginCheck = MissingLoginCheck()) {
		self.vaultInfo = vaultInfo
		self.vaultManager = vaultManager
		self.signInStatusManager = signInStatusManager
		self.missingLoginCheck = missingLoginCheck
		self.passwordManager = passwordManager
		self.moveLeftoverLockManager = moveLeftoverLockManager
		self.moveLeftoverCheckTimeout = moveLeftoverCheckTimeout
		self.title = Bindable(vaultInfo.vaultName)
		self.vaultKeepUnlockedSettings = vaultKeepUnlockedSettings
		self.context = context
		self.uploadKeeper = uploadKeeper
		self.moveLeftoverSectionShowsUnlocked = vaultInfo.vaultIsUnlocked.value
		self.displayedCredentialMissing = vaultInfo.credentialMissing.value
		self.displayedLoginMissing = vaultInfo.loginMissing.value
		self.displayedServerKeyChanged = vaultInfo.serverKeyChanged.value
		self.observation = dbManager.observeVaultAccount(withVaultUID: vaultInfo.vaultUID, onError: { error in
			DDLogError("Observe Vault Account error: \(error)")
		}, onChange: { [weak self] vaultAccount in
			guard let vaultAccount = vaultAccount else {
				self?.vaultWasRemovedSubject.send()
				return
			}
			self?.vaultInfo.vaultAccount = vaultAccount
			self?.title.value = vaultAccount.vaultName
			self?.updateViewModels()
		})
		self.sections = makeSections()
		self.cells = makeCells(biometryTypeName: context.enrolledBiometricsAuthenticationName())
		self.displayedRelinkNeed = vaultInfo.relinkNeed.value
		NotificationCenter.default.publisher(for: .vaultRelinkDidFinish).sink { [weak self] notification in
			guard let self, notification.object as? String == self.vaultUID else {
				return
			}
			self.refreshRelinkNeed()
			self.updateSections()
		}.store(in: &subscribers)
		setupBinding()
	}

	func numberOfRows(in section: Int) -> Int {
		let vaultDetailSection = sections[section]
		if let sectionCells = cells[vaultDetailSection] {
			return sectionCells.count
		} else {
			return 0
		}
	}

	func cellViewModel(for indexPath: IndexPath) -> BindableTableViewCellViewModel {
		let vaultDetailSection = sections[indexPath.section]
		guard let sectionCells = cells[vaultDetailSection] else {
			return BindableTableViewCellViewModel()
		}
		return sectionCells[indexPath.row]
	}

	func footerViewModel(for section: Int) -> HeaderFooterViewModel? {
		let vaultDetailSection = sections[section]
		if vaultDetailSection == .signInSection {
			return BaseHeaderFooterViewModel(title: getSignInFooterText())
		}
		if vaultDetailSection == .relinkVaultSection, let displayedRelinkNeed {
			return BaseHeaderFooterViewModel(title: VaultDetailViewModel.getRelinkFooterText(for: displayedRelinkNeed))
		}
		return sectionFooter[vaultDetailSection]
	}

	func didSelectRow(at indexPath: IndexPath) {
		let vaultDetailSection = sections[indexPath.section]
		guard let sectionCells = cells[vaultDetailSection], let buttonCell = sectionCells[indexPath.row] as? ButtonCellViewModel<VaultDetailButtonAction> else {
			return
		}
		_actionPublisher.send(.success(buttonCell.action))
	}

	func countUnsentFiles() async -> UnsentFiles {
		return await fileProviderConnector.countUnsentFiles(inVaultsWithUIDs: [vaultUID])
	}

	func removeVault() throws {
		_ = try vaultManager.removeVault(withUID: vaultUID)
	}

	func lockVault() async throws {
		let domainIdentifier = NSFileProviderDomainIdentifier(vaultUID)
		let xpc: XPC<VaultLocking> = try await fileProviderConnector.getXPC(serviceName: .vaultLocking, domainIdentifier: domainIdentifier)
		xpc.proxy.lockVault(domainIdentifier: domainIdentifier)
		vaultInfo.vaultIsUnlocked.value = false
		refreshMoveLeftoverState()
	}

	func refreshVaultStatus() async throws {
		refreshSignInRequired()
		refreshCredentialMissing()
		refreshRelinkNeed()
		updateSections()
		refreshMoveLeftoverState()
		let domainIdentifier = NSFileProviderDomainIdentifier(vaultUID)
		refreshBiometricalUnlock()
		let xpc: XPC<VaultLocking> = try await fileProviderConnector.getXPC(serviceName: .vaultLocking, domainIdentifier: domainIdentifier)
		vaultInfo.vaultIsUnlocked.value = await xpc.proxy.getIsUnlockedVault(domainIdentifier: domainIdentifier)
	}

	func checkMoveLeftovers() async {
		checkMoveLeftoversButton.isEnabled.value = false
		defer {
			checkMoveLeftoversButton.isEnabled.value = true
		}
		switch await requestMoveLeftoverCleanup() {
		case .noEntries, .entriesRemain:
			// The database read below clears the state if no entry is left.
			moveLeftoverState = .unresolved
		case .checkFailed:
			moveLeftoverState = .checkFailed
		case .vaultLocked:
			vaultInfo.vaultIsUnlocked.value = false
		}
		refreshMoveLeftoverState()
	}

	private func requestMoveLeftoverCleanup() async -> MoveLeftoverCheckStatus {
		let domainIdentifier = NSFileProviderDomainIdentifier(vaultUID)
		return await fileProviderConnector.callWithDeadline(serviceName: .vaultLocking, domainIdentifier: domainIdentifier, timeout: moveLeftoverCheckTimeout, fallback: MoveLeftoverCheckStatus.checkFailed) { (proxy: VaultLocking, reply) in
			proxy.cleanUpMoveLeftovers(domainIdentifier: domainIdentifier) { @Sendable rawStatus in
				reply(MoveLeftoverCheckStatus(rawValue: rawStatus) ?? .checkFailed)
			}
		}
	}

	/// Only an S3 vault can have entries, which are read at its persisted lock binding. An empty read always clears the state, whatever a check reported. A failed read counts as an entry.
	private func refreshMoveLeftoverState() {
		guard case .s3 = vaultInfo.cloudProviderType else {
			return
		}
		do {
			guard let binding = try vaultManager.moveLeftoverLockBinding(forVaultUID: vaultUID) else {
				return
			}
			if try moveLeftoverLockManager.entries(accountUID: binding.accountUID, vaultPath: binding.vaultPath).isEmpty {
				moveLeftoverState = .none
			} else if moveLeftoverState == .none {
				moveLeftoverState = .paused
			}
		} catch {
			DDLogError("Reading the move leftover locks failed with error: \(error)")
			if moveLeftoverState == .none {
				moveLeftoverState = .paused
			}
		}
		updateMoveLeftoverSection()
	}

	private func updateMoveLeftoverSection() {
		moveLeftoverFooterViewModel.title.value = moveLeftoverFooterText()
		updateSections()
	}

	private func showPendingUploads(_ pendingUploads: PendingUploads?) {
		self.pendingUploads = pendingUploads
		if let pendingUploads {
			uploadCellViewModel.show(pendingUploads)
		}
		// Even an unchanged value relayouts the table.
		if uploadFooterViewModel.title.value != uploadFooterText() {
			uploadFooterViewModel.title.value = uploadFooterText()
		}
		updateSections()
		if let pendingUploads, vaultInfo.vaultIsUnlocked.value != pendingUploads.isVaultUnlocked {
			vaultInfo.vaultIsUnlocked.value = pendingUploads.isVaultUnlocked
		}
	}

	private func uploadFooterText() -> String {
		guard let pendingUploads, !pendingUploads.isUploading, !pendingUploads.isVaultUnlocked else {
			return ""
		}
		return LocalizedString.getValue("vaultDetail.uploads.footer.locked")
	}

	private func moveLeftoverFooterText() -> String {
		guard moveLeftoverSectionShowsUnlocked else {
			return LocalizedString.getValue("vaultDetail.moveLeftovers.footer.locked")
		}
		switch moveLeftoverState {
		case .none, .paused:
			return LocalizedString.getValue("vaultDetail.moveLeftovers.footer.paused")
		case .unresolved:
			return LocalizedString.getValue("vaultDetail.moveLeftovers.footer.unresolved")
		case .checkFailed:
			return LocalizedString.getValue("vaultDetail.moveLeftovers.footer.checkFailed")
		}
	}

	private func getSwitchCellViewModel(biometryTypeName: String) -> SwitchCellViewModel {
		if let switchCellViewModel = switchCellViewModel {
			return switchCellViewModel
		}
		let viewModel = SwitchCellViewModel(title: biometryTypeName, titleTextColor: nil, isOn: biometricalUnlockEnabled)
		switchCellViewModel = viewModel
		biometricalUnlockSwitchSubscriber = viewModel.isOnButtonPublisher.sink(receiveValue: { [weak self] isOn in
			if isOn {
				// show unlock Screen
				guard let self = self else { return }
				self._actionPublisher.send(.success(.showUnlockScreen(vault: self.vaultInfo, biometryTypeName: biometryTypeName)))
			} else {
				// remove Password
				guard let self = self else { return }
				do {
					try self.passwordManager.removePassword(forVaultUID: self.vaultUID)
					self.refreshBiometricalUnlock()
				} catch {
					self._actionPublisher.send(.failure(error))
				}
			}
		})
		return viewModel
	}

	/// The footer follows the stored password rather than the switch, which is already on while the password is still being asked for.
	private func refreshBiometricalUnlock() {
		let isEnabled = biometricalUnlockEnabled
		switchCellViewModel?.isOn.value = isEnabled
		// Even an unchanged value relayouts the table.
		if isEnabled != unlockSectionFooterViewModel.biometricalUnlockEnabled {
			unlockSectionFooterViewModel.biometricalUnlockEnabled = isEnabled
		}
	}

	private func refreshSignInRequired() {
		vaultInfo.refreshSignInRequired(signInStatusManager: signInStatusManager, missingLoginCheck: missingLoginCheck)
	}

	private func refreshCredentialMissing() {
		vaultInfo.credentialMissing.value = vaultManager.credentialMissing(forVaultUID: vaultUID)
	}

	private func refreshRelinkNeed() {
		vaultInfo.relinkNeed.value = vaultManager.relinkNeed(forVaultUID: vaultUID)
	}

	private func updateSections() {
		let updatedSections = makeSections()
		let relinkNeed = vaultInfo.relinkNeed.value
		let credentialMissing = vaultInfo.credentialMissing.value
		let loginMissing = vaultInfo.loginMissing.value
		let serverKeyChanged = vaultInfo.serverKeyChanged.value
		let showsUploadProgress = pendingUploads?.isUploading ?? false
		let biometryTypeName = context.enrolledBiometricsAuthenticationName()
		let updatedCells = makeCells(biometryTypeName: biometryTypeName)
		guard updatedSections != sections || relinkNeed != displayedRelinkNeed || credentialMissing != displayedCredentialMissing || loginMissing != displayedLoginMissing || serverKeyChanged != displayedServerKeyChanged || showsUploadProgress != displayedUploadProgress || updatedCells.mapValues(\.count) != cells.mapValues(\.count) else {
			return
		}
		sections = updatedSections
		cells = updatedCells
		displayedRelinkNeed = relinkNeed
		displayedServerKeyChanged = serverKeyChanged
		displayedUploadProgress = showsUploadProgress
		if credentialMissing != displayedCredentialMissing || loginMissing != displayedLoginMissing {
			displayedCredentialMissing = credentialMissing
			displayedLoginMissing = loginMissing
			sectionFooter[.vaultInfoSection] = makeInfoFooterViewModel()
		}
		if biometryTypeName != unlockSectionFooterViewModel.biometryTypeName {
			unlockSectionFooterViewModel.biometryTypeName = biometryTypeName
		}
		sectionsDidChangeSubject.send()
	}

	private func makeInfoFooterViewModel() -> VaultDetailInfoFooterViewModel {
		return VaultDetailInfoFooterViewModel(vault: vaultInfo, credentialMissing: displayedCredentialMissing || displayedLoginMissing)
	}

	private func makeSections() -> [VaultDetailSection] {
		var sections = [VaultDetailSection]()
		if vaultInfo.signInRequired.value || vaultInfo.serverKeyChanged.value || vaultInfo.credentialMissing.value {
			sections.append(.signInSection)
		}
		if vaultInfo.relinkNeed.value != nil {
			sections.append(.relinkVaultSection)
		}
		if moveLeftoverState != .none {
			sections.append(.moveLeftoverSection)
		}
		if pendingUploads != nil {
			sections.append(.uploadSection)
		}
		sections.append(contentsOf: [.vaultInfoSection, .lockingSection])
		// Sharing a Hub vault needs its config, which a moved Hub vault no longer has.
		if vaultInfo.relinkNeed.value != .hubVaultFolderNotFound {
			sections.append(.shareVaultSection)
		}
		if vaultIsEligibleToMove() {
			sections.append(.moveVaultSection)
		}
		if canReplaceMasterkeyFile {
			sections.append(.changeVaultPasswordSection)
		}
		if vaultInfo.vaultConfigType != .hub {
			sections.append(.recoveryKeySection)
		}
		sections.append(.removeVaultSection)
		return sections
	}

	private func getSignInFooterText() -> String {
		let providerName = vaultInfo.cloudProviderType.localizedString()
		if displayedCredentialMissing {
			return String(format: LocalizedString.getValue("vaultDetail.signIn.credentialMissing.footer"), providerName)
		}
		if displayedServerKeyChanged {
			return LocalizedString.getValue("vaultDetail.serverKeyChanged.footer")
		}
		if displayedLoginMissing {
			return String(format: LocalizedString.getValue("vaultDetail.signIn.loginMissing.footer"), providerName)
		}
		switch vaultInfo.cloudProviderType.accountRecoveryMode {
		case .editExisting:
			return String(format: LocalizedString.getValue("vaultDetail.signIn.editAccount.footer"), providerName)
		case .reauthenticate, .unsupported:
			return String(format: LocalizedString.getValue("vaultDetail.signIn.reauthenticate.footer"), providerName)
		}
	}

	private static func getRelinkFooterText(for relinkNeed: VaultRelinkNeed) -> String {
		switch relinkNeed {
		case .folderAccessLost:
			return LocalizedString.getValue("vaultDetail.relinkVault.folderAccessLost.footer")
		case .folderNotFound:
			return LocalizedString.getValue("vaultDetail.relinkVault.folderNotFound.footer")
		case .hubVaultFolderNotFound:
			return LocalizedString.getValue("vaultDetail.relinkVault.hubVaultFolderNotFound.footer")
		}
	}

	private func updateViewModels() {
		vaultInfoCellViewModel.title.value = vaultName
		vaultInfoCellViewModel.detailTitle.value = vaultPath.path
		renameVaultCellViewModel.detailTitle.value = vaultName
		moveVaultCellViewModel.detailTitle.value = vaultPath.path
	}

	private func vaultIsEligibleToMove() -> Bool {
		if vaultInfo.vaultConfigType == .hub {
			return false
		} else if case CloudProviderType.localFileSystem = vaultInfo.cloudProviderType {
			return false
		}
		return vaultInfo.vaultPath != CloudPath("/")
	}

	private func setupBinding() {
		bindAccountAccess()
		bindMoveLeftoverSection()
		bindUploadSection()
		bindUnlockSectionFooterViewModel()
		bindLockButton()
	}

	private func bindAccountAccess() {
		// The recovery key sheet dismisses without the screen appearing again, thus a refused login shows up here through its notification.
		NotificationCenter.default.publisher(for: .accountAccessWasDenied).merge(with: NotificationCenter.default.publisher(for: .accountAccessDidRecover)).sink { [weak self] notification in
			guard let self, notification.object as? String == self.vaultInfo.delegateAccountUID else {
				return
			}
			self.refreshSignInRequired()
			self.refreshCredentialMissing()
			self.updateSections()
		}.store(in: &subscribers)
		// The sign-in sheet, the account editors and the server key alert dismiss without the screen appearing again, thus the lock state comes from the recovery.
		NotificationCenter.default.publisher(for: .accountAccessRecoveryVaultLockDidSettle).sink { [weak self] notification in
			guard let self, notification.object as? String == self.vaultUID, notification.userInfo?[AccountAccessRecovery.vaultLockSucceededKey] as? Bool == true else {
				return
			}
			self.vaultInfo.vaultIsUnlocked.value = false
		}.store(in: &subscribers)
	}

	/// `$value` publishes before the value is stored, so the section reads the published value rather than `vaultIsUnlocked.value`.
	private func bindMoveLeftoverSection() {
		vaultInfo.vaultIsUnlocked.$value.dropFirst().sink { [weak self] isUnlocked in
			self?.moveLeftoverSectionShowsUnlocked = isUnlocked
			self?.updateMoveLeftoverSection()
		}.store(in: &subscribers)
	}

	private func bindUploadSection() {
		uploadKeeper.$pendingUploads.map { [vaultUID] in $0[vaultUID] }.removeDuplicates().sink { [weak self] pendingUploads in
			self?.showPendingUploads(pendingUploads)
		}.store(in: &subscribers)
	}

	private func bindUnlockSectionFooterViewModel() {
		vaultInfo.vaultIsUnlocked.$value.assign(to: \.vaultUnlocked, on: unlockSectionFooterViewModel).store(in: &subscribers)
		currentKeepUnlockedDuration.$value.assign(to: \.keepUnlockedDuration, on: unlockSectionFooterViewModel).store(in: &subscribers)
	}

	private func bindLockButton() {
		vaultInfo.vaultIsUnlocked.$value.assign(to: \.isEnabled.value, on: lockButton).store(in: &subscribers)
	}
}

private enum MoveLeftoverState {
	case none
	case paused
	case unresolved
	case checkFailed
}

private class KeepUnlockedButtonCellViewModel: ButtonCellViewModel<VaultDetailButtonAction> {
	private let currentKeepUnlockedDuration: Bindable<KeepUnlockedDuration>
	private var subscriber: AnyCancellable?

	init(currentKeepUnlockedDuration: Bindable<KeepUnlockedDuration>, isEnabled: Bool = true) {
		self.currentKeepUnlockedDuration = currentKeepUnlockedDuration
		let detailTitle = KeepUnlockedButtonCellViewModel.getDescription(forDuration: currentKeepUnlockedDuration.value)
		super.init(action: .showKeepUnlockedScreen(currentKeepUnlockedDuration: currentKeepUnlockedDuration), title: LocalizedString.getValue("vaultDetail.keepUnlocked.title"), titleTextColor: nil, detailTitle: detailTitle, isEnabled: isEnabled, accessoryType: .disclosureIndicator)
		setupBinding()
	}

	private func setupBinding() {
		subscriber = currentKeepUnlockedDuration.$value.sink { [weak self] currentKeepUnlockedDuration in
			self?.detailTitle.value = KeepUnlockedButtonCellViewModel.getDescription(forDuration: currentKeepUnlockedDuration)
		}
	}

	private static func getDescription(forDuration duration: KeepUnlockedDuration) -> String? {
		return duration.shortDisplayName
	}
}
