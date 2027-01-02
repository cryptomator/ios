//
//  CloudPositionResolver.swift
//  CryptomatorFileProvider
//
//  Created by Tobias Hagemann on 01.01.27.
//  Copyright © 2027 Skymatic GmbH. All rights reserved.
//

import CryptomatorCloudAccessCore
import Foundation

/**
 A middleware that looks up where the cloud holds the task's item and runs the workflow made for that place.

 Has to run behind the `WorkflowDependencyMiddleware`, because the outcome of a move that the task waits for decides the place.
 */
class CloudPositionResolver<T>: WorkflowMiddleware {
	private var next: AnyWorkflowMiddleware<T>?
	private let itemMetadataManager: ItemMetadataManager
	private let makeWorkflow: @MainActor (CloudPosition) -> Workflow<T>

	init(itemMetadataManager: ItemMetadataManager, makeWorkflow: @escaping @MainActor (CloudPosition) -> Workflow<T>) {
		self.itemMetadataManager = itemMetadataManager
		self.makeWorkflow = makeWorkflow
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
		let workflow = try makeWorkflow(getCloudPosition(of: task.itemMetadata))
		return try await workflow.middleware.execute(task: workflow.task)
	}

	private func getCloudPosition(of itemMetadata: ItemMetadata) throws -> CloudPosition {
		do {
			return try itemMetadataManager.getCloudPosition(ofItemWithID: itemMetadata.id!)
		} catch FileProviderAdapterError.itemNotFound {
			// A deletion that the task waited for removed the item, which Files knows only as `noSuchItem`.
			throw CloudProviderError.itemNotFound
		}
	}
}
