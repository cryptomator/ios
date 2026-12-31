//
//  MaintenanceModeError+Localization.swift
//  CryptomatorCommonCore
//
//  Created by Philipp Schmid on 28.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Foundation

extension MaintenanceModeError: LocalizedError {
	public var errorDescription: String? {
		switch self {
		case .runningCloudTask:
			return LocalizedString.getValue("maintenanceModeError.runningCloudTask")
		case .operationRunning:
			return LocalizedString.getValue("maintenanceModeError.operationRunning")
		case .waitingChanges:
			return LocalizedString.getValue("maintenanceModeError.waitingChanges")
		}
	}

	public var failureReason: String? {
		switch self {
		case .runningCloudTask, .waitingChanges:
			return nil
		case .operationRunning:
			return LocalizedString.getValue("maintenanceModeError.operationRunning.reason")
		}
	}

	public var recoverySuggestion: String? {
		switch self {
		case .runningCloudTask, .waitingChanges:
			return nil
		case .operationRunning:
			return LocalizedString.getValue("fileProvider.onboarding.button.openCryptomator")
		}
	}
}
