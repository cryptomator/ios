//
//  ErrorMapper.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 01.10.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import CryptomatorCloudAccessCore
import CryptomatorCommonCore
import FileProvider
import Foundation

class ErrorMapper<T>: WorkflowMiddleware {
	private var next: AnyWorkflowMiddleware<T>?
	private let signInRequired: (@Sendable () -> Void)?
	private let serverKeyChanged: (@Sendable () -> Void)?

	init(signInRequired: (@Sendable () -> Void)? = nil, serverKeyChanged: (@Sendable () -> Void)? = nil) {
		self.signInRequired = signInRequired
		self.serverKeyChanged = serverKeyChanged
	}

	func setNext(_ next: AnyWorkflowMiddleware<T>) {
		self.next = next
	}

	func getNext() throws -> AnyWorkflowMiddleware<T> {
		guard let nextMiddleware = next else {
			throw WorkflowMiddlewareError.missingMiddleware
		}
		return nextMiddleware
	}

	func execute(task: CloudTask) async throws -> T {
		let nextMiddleware = try getNext()
		do {
			return try await nextMiddleware.execute(task: task)
		} catch {
			if error.isUnauthorizedError {
				signInRequired?()
			} else if error.isServerKeyChangedError {
				serverKeyChanged?()
			}
			throw mapError(error)
		}
	}

	private func mapError(_ error: Error) -> Error {
		let presentableError = error.toPresentableError()
		guard presentableError.isFileServerError else {
			return presentableError
		}
		return CocoaError.fileServerFailure(text: presentableError.localizedDescription)
	}
}

extension Error {
	func toPresentableError() -> Error {
		if isServerKeyChangedError {
			return NSFileProviderError(.notAuthenticated)
		}
		guard let cloudProviderError = self as? CloudProviderError else {
			return self
		}
		switch cloudProviderError {
		case .itemNotFound, .parentFolderDoesNotExist:
			return NSFileProviderError(.noSuchItem)
		case .invalidPath:
			DDLogInfo("The cloud provider refused a path with \(cloudProviderError)")
			return NSFileProviderError(.noSuchItem)
		case .itemAlreadyExists, .itemTypeMismatch:
			return NSFileProviderError(.filenameCollision)
		case .pageTokenInvalid:
			return NSFileProviderError(.syncAnchorExpired)
		case .quotaInsufficient:
			return NSFileProviderError(.insufficientQuota)
		case .unauthorized:
			return NSFileProviderError(.notAuthenticated)
		case .noInternetConnection:
			return NSFileProviderError(.serverUnreachable)
		case .deletionIncomplete, .moveCompletedWithSourceRemaining, .uploadSourceSizeMismatch:
			return self
		}
	}
}
