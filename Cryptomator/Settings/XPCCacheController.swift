import CryptomatorCommonCore
import Dependencies

nonisolated protocol CacheControlling: Sendable {
	/**
	 Returns the current total local cache size in bytes reported by the File
	 Provider cache service.

	 The reported size reflects only entries counted by that service.
	 */
	func getLocalCacheSizeInBytes() async throws -> Int

	/**
	 Clears the local cache through the File Provider cache service.

	 Entries that the underlying service cannot currently evict may remain cached.
	 */
	func clearCache() async throws
}

nonisolated struct XPCCacheController: CacheControlling {
	@Dependency(\.fileProviderConnector) private var fileProviderConnector

	func getLocalCacheSizeInBytes() async throws -> Int {
		try await callService { service, reply in
			service.getLocalCacheSizeInBytes { cacheSizeInBytes, error in
				if let error {
					reply.reject(error)
				} else {
					reply.fulfill(cacheSizeInBytes?.intValue ?? 0)
				}
			}
		}
	}

	func clearCache() async throws {
		try await callService { (service: CryptomatorCommonCore.CacheManaging, reply: OneShotSignal<Void>) in
			service.clearCache { error in
				if let error {
					reply.reject(error)
				} else {
					reply.fulfill(())
				}
			}
		}
	}

	private func callService<Value: Sendable>(_ call: (CryptomatorCommonCore.CacheManaging, OneShotSignal<Value>) -> Void) async throws -> Value {
		let xpc: XPC<CryptomatorCommonCore.CacheManaging> = try await fileProviderConnector.getXPC(serviceName: .cacheManaging, domain: nil)
		defer {
			fileProviderConnector.invalidateXPC(xpc)
		}
		let reply = OneShotSignal<Value>()
		call(xpc.proxy(onError: { reply.reject($0) }), reply)
		return try await reply.value
	}
}

private nonisolated enum CacheControllerKey: DependencyKey {
	static var liveValue: any CacheControlling {
		XPCCacheController()
	}

	#if DEBUG
	static let testValue: any CacheControlling = UnimplementedCacheController()
	#endif
}

nonisolated extension DependencyValues {
	var cacheController: any CacheControlling {
		get { self[CacheControllerKey.self] }
		set { self[CacheControllerKey.self] = newValue }
	}
}

#if DEBUG
private nonisolated struct UnimplementedCacheController: CacheControlling {
	func getLocalCacheSizeInBytes() async throws -> Int {
		reportIssue("\(Self.self).getLocalCacheSizeInBytes() not implemented")
		throw UnimplementedError()
	}

	func clearCache() async throws {
		reportIssue("\(Self.self).clearCache() not implemented")
		throw UnimplementedError()
	}

	private struct UnimplementedError: Error {}
}
#endif
