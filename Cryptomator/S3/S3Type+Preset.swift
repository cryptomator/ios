//
//  S3Type+Preset.swift
//  Cryptomator
//
//  Created by Tobias Hagemann on 07.12.26.
//  Copyright © 2026 Skymatic GmbH. All rights reserved.
//

import CryptomatorCommonCore
import Foundation

nonisolated extension S3Type {
	private static let choicePlaceholder = "{choice}"
	private static let accountIDPlaceholder = "{account-id}"
	private static let serverPlaceholder = "{server}"

	static var presets: [S3Type] {
		allCases.filter { $0 != .custom }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
	}

	var displayName: String {
		switch self {
		case .custom:
			return "S3"
		case .akamai:
			return "Akamai Object Storage"
		case .amazonS3:
			return "Amazon S3"
		case .backblazeB2:
			return "Backblaze B2"
		case .cloudflareR2:
			return "Cloudflare R2"
		case .digitalOceanSpaces:
			return "DigitalOcean Spaces"
		case .exoscale:
			return "Exoscale Object Storage"
		case .googleCloudStorage:
			return "Google Cloud Storage"
		case .hetzner:
			return "Hetzner Object Storage"
		case .ionos:
			return "IONOS Object Storage"
		case .minIO:
			return "MinIO"
		case .ovhCloud:
			return "OVHcloud Object Storage"
		case .scaleway:
			return "Scaleway Object Storage"
		case .storj:
			return "Storj"
		case .vultr:
			return "Vultr Object Storage"
		case .wasabi:
			return "Wasabi"
		}
	}

	var endpointTemplate: String? {
		switch self {
		case .custom:
			return nil
		case .akamai:
			return "https://\(Self.choicePlaceholder).linodeobjects.com"
		case .amazonS3:
			return "https://s3.\(Self.choicePlaceholder).amazonaws.com"
		case .backblazeB2:
			return "https://s3.\(Self.choicePlaceholder).backblazeb2.com"
		case .cloudflareR2:
			return "https://\(Self.accountIDPlaceholder).r2.cloudflarestorage.com"
		case .digitalOceanSpaces:
			return "https://\(Self.choicePlaceholder).digitaloceanspaces.com"
		case .exoscale:
			return "https://sos-\(Self.choicePlaceholder).exo.io"
		case .googleCloudStorage:
			return "https://storage.googleapis.com"
		case .hetzner:
			return "https://\(Self.choicePlaceholder).your-objectstorage.com"
		case .ionos:
			return "https://s3.\(Self.choicePlaceholder).ionoscloud.com"
		case .minIO:
			return Self.serverPlaceholder
		case .ovhCloud:
			return "https://s3.\(Self.choicePlaceholder).io.cloud.ovh.net"
		case .scaleway:
			return "https://s3.\(Self.choicePlaceholder).scw.cloud"
		case .storj:
			return "https://gateway.storjshare.io"
		case .vultr:
			return "https://\(Self.choicePlaceholder).vultrobjects.com"
		case .wasabi:
			return "https://s3.\(Self.choicePlaceholder).wasabisys.com"
		}
	}

	var choices: [String] {
		switch self {
		case .custom, .cloudflareR2, .googleCloudStorage, .storj:
			return []
		case .akamai:
			return ["us-east-1", "us-southeast-1", "us-mia-1", "us-iad-1", "us-iad-10", "us-iad-18", "us-ord-1", "us-ord-10", "us-lax-1", "us-lax-4", "us-sea-1", "us-sea-9", "br-gru-1", "eu-central-1", "de-fra-1", "fr-par-1", "fr-par-13", "gb-lon-1", "nl-ams-1", "es-mad-1", "it-mil-1", "se-sto-1", "ap-south-1", "sg-sin-1", "in-maa-1", "in-maa-5", "in-bom-1", "id-cgk-1", "jp-osa-1", "jp-osa-3", "jp-tyo-1", "au-mel-1"]
		case .amazonS3:
			return ["us-east-1", "us-east-2", "us-west-1", "us-west-2", "ca-central-1", "ca-west-1", "mx-central-1", "sa-east-1", "eu-central-1", "eu-central-2", "eu-west-1", "eu-west-2", "eu-west-3", "eu-north-1", "eu-south-1", "eu-south-2", "il-central-1", "me-central-1", "me-south-1", "af-south-1", "ap-south-1", "ap-south-2", "ap-east-1", "ap-east-2", "ap-northeast-1", "ap-northeast-2", "ap-northeast-3", "ap-southeast-1", "ap-southeast-2", "ap-southeast-3", "ap-southeast-4", "ap-southeast-5", "ap-southeast-6", "ap-southeast-7", "cn-north-1", "cn-northwest-1"]
		case .backblazeB2:
			return ["us-west-000", "us-west-001", "us-west-002", "us-west-004", "us-east-005", "eu-central-003", "ca-east-006"]
		case .digitalOceanSpaces:
			return ["nyc3", "sfo2", "sfo3", "atl1", "tor1", "ams3", "fra1", "lon1", "blr1", "sgp1", "syd1"]
		case .exoscale:
			return ["at-vie-1", "at-vie-2", "bg-sof-1", "ch-dk-2", "ch-gva-2", "de-fra-1", "de-muc-1", "hr-zag-1"]
		case .hetzner:
			return ["fsn1", "nbg1", "hel1"]
		case .ionos:
			return ["eu-central-1", "eu-central-2", "eu-central-3", "eu-central-4", "eu-south-2", "us-central-1"]
		case .minIO:
			return ["us-east-1"]
		case .ovhCloud:
			return ["gra", "rbx", "sbg", "eu-west-par", "eu-south-mil", "de", "uk", "waw", "bhs", "ca-east-tor", "sgp", "ap-southeast-syd", "ap-south-mum"]
		case .scaleway:
			return ["fr-par", "nl-ams", "pl-waw", "it-mil"]
		case .vultr:
			return ["ewr1", "ewr2", "atl1", "atl2", "chi3", "lax1", "sea1", "sjc1", "ams1", "ams2", "lhr1", "mxp1", "blr1", "blr2", "del1", "nrt1", "sgp1", "sgp2", "syd1"]
		case .wasabi:
			return ["us-east-1", "us-east-2", "us-central-1", "us-west-1", "us-west-2", "ca-central-1", "eu-central-1", "eu-central-2", "eu-west-1", "eu-west-2", "eu-west-3", "eu-south-1", "ap-northeast-1", "ap-northeast-2", "ap-southeast-1", "ap-southeast-2"]
		}
	}

	var fixedRegion: String? {
		switch self {
		case .akamai, .storj, .vultr:
			return "us-east-1"
		case .cloudflareR2, .googleCloudStorage:
			return "auto"
		case .custom, .amazonS3, .backblazeB2, .digitalOceanSpaces, .exoscale, .hetzner, .ionos, .minIO, .ovhCloud, .scaleway, .wasabi:
			return nil
		}
	}

	var requiresServer: Bool {
		endpointTemplate?.contains(Self.serverPlaceholder) ?? false
	}

	var requiresAccountID: Bool {
		endpointTemplate?.contains(Self.accountIDPlaceholder) ?? false
	}

	var choiceIsEndpointName: Bool {
		!choices.isEmpty && fixedRegion != nil
	}

	var forcesPathStyle: Bool {
		self == .minIO
	}

	var hintKey: String? {
		switch self {
		case .akamai:
			return "s3Authentication.hint.akamai"
		case .backblazeB2:
			return "s3Authentication.hint.backblazeB2"
		case .cloudflareR2:
			return "s3Authentication.hint.cloudflareR2"
		case .googleCloudStorage:
			return "s3Authentication.hint.googleCloudStorage"
		case .storj:
			return "s3Authentication.hint.storj"
		case .vultr:
			return "s3Authentication.hint.vultr"
		case .custom, .amazonS3, .digitalOceanSpaces, .exoscale, .hetzner, .ionos, .minIO, .ovhCloud, .scaleway, .wasabi:
			return nil
		}
	}

	func compose(server: String, accountID: String, choice: String) throws -> (endpoint: URL, region: String) {
		guard var endpoint = endpointTemplate else {
			throw S3AuthenticationError.invalidEndpoint
		}
		var hostValueError: S3AuthenticationError?
		var normalizedChoice = ""
		if !choices.isEmpty {
			normalizedChoice = choice.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !normalizedChoice.isEmpty else {
				throw S3AuthenticationError.emptyField
			}
			if endpoint.contains(Self.choicePlaceholder) {
				let choiceError = choiceIsEndpointName ? S3AuthenticationError.invalidEndpointName : .invalidRegion
				normalizedChoice = try Self.hostLabel(from: normalizedChoice, error: choiceError)
				endpoint = endpoint.replacingOccurrences(of: Self.choicePlaceholder, with: normalizedChoice)
				hostValueError = choiceError
			}
		}
		if requiresAccountID {
			let normalizedAccountID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !normalizedAccountID.isEmpty else {
				throw S3AuthenticationError.emptyField
			}
			endpoint = try endpoint.replacingOccurrences(of: Self.accountIDPlaceholder, with: Self.hostLabel(from: normalizedAccountID, error: .invalidAccountID))
			hostValueError = .invalidAccountID
		}
		if requiresServer {
			endpoint = try endpoint.replacingOccurrences(of: Self.serverPlaceholder, with: Self.serverURL(from: server))
		}
		if self == .amazonS3, let partitionDomain = Self.amazonPartitionDomain(for: normalizedChoice) {
			endpoint = "https://s3.\(normalizedChoice).\(partitionDomain)"
		}
		guard let endpointURL = URL(string: endpoint) else {
			throw hostValueError ?? S3AuthenticationError.invalidServerAddress
		}
		if let hostValueError, endpointURL.host(percentEncoded: false)?.split(separator: ".").contains(where: { $0.count > 63 }) ?? true {
			throw hostValueError
		}
		return (endpointURL, region(for: normalizedChoice))
	}

	private func region(for normalizedChoice: String) -> String {
		if let fixedRegion {
			return fixedRegion
		}
		if self == .ionos, normalizedChoice == "eu-central-1" {
			return "de"
		}
		return normalizedChoice
	}

	private static func amazonPartitionDomain(for region: String) -> String? {
		if region.hasPrefix("cn-") {
			return "amazonaws.com.cn"
		} else if region.hasPrefix("eusc-") {
			return "amazonaws.eu"
		} else {
			return nil
		}
	}

	private static func hostLabel(from value: String, error: S3AuthenticationError) throws -> String {
		let label = value.lowercased()
		guard label.range(of: "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", options: .regularExpression) != nil else {
			throw error
		}
		return label
	}

	private static func serverURL(from server: String) throws -> String {
		guard let components = URLComponents(serverAddress: server),
		      components.percentEncodedQuery == nil, components.percentEncodedFragment == nil,
		      let serverURL = components.url?.absoluteString else {
			throw S3AuthenticationError.invalidServerAddress
		}
		return serverURL
	}
}
