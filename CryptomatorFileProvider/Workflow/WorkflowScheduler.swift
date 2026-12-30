//
//  WorkflowScheduler.swift
//  CryptomatorFileProvider
//
//  Created by Philipp Schmid on 28.05.21.
//  Copyright © 2021 Skymatic GmbH. All rights reserved.
//

import Foundation

@MainActor
class WorkflowScheduler {
	private let uploadTimeKeeper: UploadTimeKeeper?

	/// - Parameter uploadTimeKeeper: `nil` if the system finishes the vault's uploads without the process.
	nonisolated init(uploadTimeKeeper: UploadTimeKeeper? = nil) {
		self.uploadTimeKeeper = uploadTimeKeeper
	}

	func schedule<T>(_ workflow: Workflow<T>) async throws -> T {
		if let uploadTimeKeeper, workflow.task is DeletionTask || workflow.task is ReparentTask || workflow.task is FolderCreationTask {
			return try await uploadTimeKeeper.performChange { try await workflow.middleware.execute(task: workflow.task) }
		}
		return try await workflow.middleware.execute(task: workflow.task)
	}
}
