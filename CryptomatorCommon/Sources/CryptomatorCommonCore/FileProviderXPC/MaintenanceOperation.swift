//
//  MaintenanceOperation.swift
//  CryptomatorCommonCore
//
//  Created by Tobias Hagemann on 24.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CocoaLumberjackSwift
import Dependencies
import FileProvider
import Foundation

public enum MaintenanceState: Equatable, Sendable {
	/// `operationID` is `nil` if an earlier app version enabled the maintenance mode.
	case enabled(operationID: String?)
	case disabled
	case unavailable
}

/// Operations run only in the app, and only the process that runs one knows that it is still running. In the app, an ID that is missing here therefore belongs to an operation that is gone.
@MainActor
enum RunningMaintenanceOperations {
	static var operationIDs = Set<String>()
}

private enum MaintenanceCallTimeoutKey: DependencyKey {
	static let liveValue = Duration.seconds(5)

	#if DEBUG
	/// Outlasts every wait of the tests, because a slow machine can stall one for over a minute.
	static let testValue = Duration.seconds(600)
	#endif
}

extension DependencyValues {
	/// The deadline for reading or disabling the maintenance mode.
	var maintenanceCallTimeout: Duration {
		get { self[MaintenanceCallTimeoutKey.self] }
		set { self[MaintenanceCallTimeoutKey.self] = newValue }
	}
}

@MainActor
public extension FileProviderConnector {
	func maintenanceState(domainIdentifier: NSFileProviderDomainIdentifier) async -> MaintenanceState {
		@Dependency(\.maintenanceCallTimeout) var timeout
		return await callWithDeadline(serviceName: .maintenanceModeHelper, domainIdentifier: domainIdentifier, timeout: timeout, fallback: .unavailable) { (proxy: MaintenanceModeHelper, reply) in
			proxy.getMaintenanceState { isEnabled, operationID, error in
				if let error {
					DDLogError("Reading the maintenance state of domain \(domainIdentifier.rawValue) failed with error: \(error)")
					reply(.unavailable)
				} else {
					reply(isEnabled ? .enabled(operationID: operationID) : .disabled)
				}
			}
		}
	}

	/// Disables a maintenance mode that no operation of this process holds. Must not be called from an extension, because the operations run in the app.
	func releaseAbandonedMaintenanceMode(domainIdentifier: NSFileProviderDomainIdentifier) async {
		guard case let .enabled(operationID) = await maintenanceState(domainIdentifier: domainIdentifier) else {
			return
		}
		if let operationID, RunningMaintenanceOperations.operationIDs.contains(operationID) {
			return
		}
		DDLogInfo("Releasing the abandoned maintenance mode of domain \(domainIdentifier.rawValue)")
		await disableMaintenanceMode(operationID: operationID, domainIdentifier: domainIdentifier)
	}

	/**
	 Locks the vault and runs the operation while Files can neither unlock the vault nor start a task in it.

	 The connection that enabled the maintenance mode has to stay open until the operation has ended, because the service disables the maintenance mode as soon as that connection goes away.

	 A maintenance mode that can't be disabled afterwards doesn't fail the operation. Closing the connection makes the service disable it, and `releaseAbandonedMaintenanceMode(domainIdentifier:)` covers the rest.

	 - Parameter movesVault: Whether the operation moves or renames the vault folder in the cloud. In a locked vault, an unfinished change then refuses it.
	 */
	func performWithLockedVault(domain: NSFileProviderDomain, movesVault: Bool, operation: @MainActor () async throws -> Void) async throws {
		await releaseAbandonedMaintenanceMode(domainIdentifier: domain.identifier)
		let xpc: XPC<MaintenanceModeHelper> = try await getXPC(serviceName: .maintenanceModeHelper, domain: domain)
		defer {
			invalidateXPC(xpc)
		}
		let operationID = UUID().uuidString
		RunningMaintenanceOperations.operationIDs.insert(operationID)
		defer {
			RunningMaintenanceOperations.operationIDs.remove(operationID)
		}
		try await enableMaintenanceMode(operationID: operationID, movesVault: movesVault, xpc: xpc, domainIdentifier: domain.identifier)
		do {
			try await operation()
		} catch {
			await disableMaintenanceMode(operationID: operationID, domainIdentifier: domain.identifier)
			throw error
		}
		await disableMaintenanceMode(operationID: operationID, domainIdentifier: domain.identifier)
	}

	private func enableMaintenanceMode(operationID: String, movesVault: Bool, xpc: XPC<MaintenanceModeHelper>, domainIdentifier: NSFileProviderDomainIdentifier) async throws {
		let reply = OneShotSignal<NSError?>()
		// `@Sendable`, because the closure would otherwise inherit the main actor, but XPC calls it on a queue of its own.
		xpc.proxy(onError: { reply.reject($0) }).enableMaintenanceMode(operationID: operationID, movesVault: movesVault) { @Sendable error in
			reply.fulfill(error)
		}
		let refusal: NSError?
		do {
			refusal = try await reply.value
		} catch {
			DDLogError("The reply to enabling the maintenance mode of domain \(domainIdentifier.rawValue) was lost: \(error)")
			// The service may still enable it. Closing the connection first makes the service undo that even when it happens after the call below.
			invalidateXPC(xpc)
			await disableMaintenanceMode(operationID: operationID, domainIdentifier: domainIdentifier)
			throw error
		}
		if let refusal {
			throw refusal
		}
	}

	private func disableMaintenanceMode(operationID: String?, domainIdentifier: NSFileProviderDomainIdentifier) async {
		@Dependency(\.maintenanceCallTimeout) var timeout
		await callWithDeadline(serviceName: .maintenanceModeHelper, domainIdentifier: domainIdentifier, timeout: timeout, fallback: ()) { (proxy: MaintenanceModeHelper, reply) in
			proxy.disableMaintenanceMode(operationID: operationID) { error in
				if let error {
					DDLogError("Disabling the maintenance mode of domain \(domainIdentifier.rawValue) failed with error: \(error)")
				}
				reply(())
			}
		}
	}
}
