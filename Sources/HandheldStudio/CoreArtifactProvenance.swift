import CryptoKit
import Foundation
import ROMCatalog
import RetroBridge
import StudioCoreSupport

/// Reads the recipe receipt matched to the actual dylib selected for launch.
struct CoreArtifactProvenance: Sendable {
    typealias NativeContract = EmulationCoreSession.NativeContract

    private let record: Record
    private let stateInputsHash: String?

    static func verified(at library: URL, digest: SHA256.Digest) -> Self? {
        verified(at: library, sha256: digest.map { String(format: "%02x", $0) }.joined())
    }

    // Existing 0.86.3 compatibility checks already have a build digest from the loaded file.
    static func verified(at library: URL, buildID: String) -> Self? {
        let prefix = "SHA256 digest: "
        guard buildID.hasPrefix(prefix) else { return nil }
        return verified(at: library, sha256: String(buildID.dropFirst(prefix.count)))
    }

    private static func verified(at library: URL, sha256: String) -> Self? {
        let filename = library.lastPathComponent
        let suffix = "_libretro.dylib"
        guard filename.hasSuffix(suffix), sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        let name = String(filename.dropLast(suffix.count))
        let directory = library.deletingLastPathComponent()
        let localURL = directory.appending(path: ".provenance/\(name).json")
        if let receipt = read(LocalReceipt.self, from: localURL),
           receipt.value.schemaVersion == 1, receipt.value.platform == "macOS",
           receipt.value.architecture == ROMPlatform.coreArchitecture,
           receipt.value.record.core == name, receipt.value.record.sha256?[filename] == sha256 {
            return Self(record: receipt.value.record, stateInputsHash: normalizedStateHash(in: receipt.json))
        }
        let resources = directory.deletingLastPathComponent().deletingLastPathComponent()
        let manifestURL = resources.appending(path: "CoreProvenance.json")
        guard let manifest = read(BundleReceipt.self, from: manifestURL),
              manifest.value.schemaVersion == 1, manifest.value.platform == "macOS",
              manifest.value.architecture == ROMPlatform.coreArchitecture,
              let entries = manifest.json["cores"] as? [[String: Any]] else { return nil }
        let candidates = manifest.value.cores.indices.filter { manifest.value.cores[$0].core == name }
        guard candidates.count == 1, let index = candidates.first, entries.indices.contains(index),
              manifest.value.cores[index].bundledSHA256 == sha256 else { return nil }
        return Self(record: manifest.value.cores[index], stateInputsHash: normalizedStateHash(in: entries[index]))
    }

    var isPinnedStockMGBA: Bool {
        record.core == "mgba" &&
            record.inputs.source == CoreStateContractRegistry.Legacy.pinnedMGBAStockSource &&
            (record.inputs.patches?.isEmpty ?? true)
    }

    var isMigratedDSClock: Bool {
        record.core == "melondsds_clock" && record.inputs.recipe == ["build-melonds.sh", "--clock"] &&
            record.buildKey == CoreStateContractRegistry.Legacy.migratedDSClockBuildKey
    }

    var reviewedDSReplayCore: StateCompatibility.ReviewedDSReplayCore? {
        StateCompatibility.ReviewedDSReplayCore(rawValue: record.core)
    }

    func portableStateFormat(native: NativeContract = .absent) -> CoreStateFormat? {
        // This state ABI cohort has been exercised on Apple silicon. Other architectures
        // keep their existing exact-binary and historical compatibility paths.
        guard CoreStateContractRegistry.stateArchitectures[record.core]?.contains(ROMPlatform.coreArchitecture) == true,
              let contract = record.runtimeContract, contract.schemaVersion == 1,
              CoreStateContractRegistry.stateFormats[record.core] == contract.stateFormat.rawValue,
              CoreStateContractRegistry.stateInputs[record.core]?.contains(contract.stateInputsSHA256) == true,
              stateInputsHash == contract.stateInputsSHA256,
              record.inputs.capabilities == contract.capabilities else { return nil }
        let reviewedCapabilities = CoreStateContractRegistry.legacyCapabilitiesByStateInput[record.core]?[contract.stateInputsSHA256]
            ?? CoreStateContractRegistry.capabilities[record.core]
        guard reviewedCapabilities == contract.capabilities else { return nil }
        let format = contract.stateFormat

        switch native {
        case .absent:
            return record.inputs.requiresNativeManifest ? nil : format
        case .invalid:
            return nil
        case .declared(let nativeFormat, let bits):
            guard nativeFormat == format else { return nil }
            var expected: UInt64 = 0
            for name in contract.capabilities {
                let capability = studio_core_named_capability_mask(name)
                // Stock mGBA build receipts also list the supported platforms.
                guard capability != 0 || (record.core == "mgba" && ["gb", "gbc", "gba"].contains(name)) else {
                    return nil
                }
                expected |= capability
            }
            return bits == expected ? format : nil
        }
    }

    static func normalizedStateHash(in record: [String: Any]) -> String? {
        guard let inputs = record["inputs"] as? [String: Any] else { return nil }
        var relevant = inputs.filter { CoreStateContractRegistry.stateInputFields.contains($0.key) }
        if relevant["recipeSHA256"] == nil,
           inputs["provisionerSHA256"] as? String == CoreStateContractRegistry.legacyBaselineProvisioner {
            relevant["recipeSHA256"] = CoreStateContractRegistry.legacyBaselineRecipe
        }
        guard let encoded = try? canonicalStateJSON(relevant) else { return nil }
        return SHA256.hash(data: Data(encoded.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func canonicalStateJSON(_ value: Any) throws -> String {
        if let object = value as? [String: Any] {
            // Match the provisioner's Python JSON key order, including nested patch names.
            let entries = object.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            let fields = try entries.map { key, value in
                try canonicalStateJSON(key) + ":" + canonicalStateJSON(value)
            }
            return "{" + fields.joined(separator: ",") + "}"
        }
        if let array = value as? [Any] {
            return try "[" + array.map(canonicalStateJSON).joined(separator: ",") + "]"
        }
        let bytes = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) -> (value: T, json: [String: Any])? {
        guard let bytes = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(type, from: bytes),
              let json = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return nil }
        return (value, json)
    }

    private struct Inputs: Decodable, Sendable {
        let source: [String]?
        let patches: [String: String]?
        let recipe: [String]?
        let capabilities: [String]?
        let nativeManifestInputs: [String: String]?

        var requiresNativeManifest: Bool {
            nativeManifestInputs?.isEmpty == false || patches?.keys.contains { $0.hasSuffix("-native-manifest.patch") } == true
        }
    }

    private struct RuntimeContract: Decodable, Sendable {
        let schemaVersion: Int
        let stateFormat: CoreStateFormat
        let capabilities: [String]
        let stateInputsSHA256: String
    }

    private struct Record: Decodable, Sendable {
        let core: String
        let buildKey: String?
        let inputs: Inputs
        let sha256: [String: String]?
        let bundledSHA256: String?
        let runtimeContract: RuntimeContract?

        private enum CodingKeys: String, CodingKey { case core, buildKey, inputs, sha256, bundledSHA256, runtimeContract }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            core = try fields.decode(String.self, forKey: .core)
            buildKey = try fields.decodeIfPresent(String.self, forKey: .buildKey)
            inputs = try fields.decode(Inputs.self, forKey: .inputs)
            sha256 = try fields.decodeIfPresent([String: String].self, forKey: .sha256)
            bundledSHA256 = try fields.decodeIfPresent(String.self, forKey: .bundledSHA256)
            // An invalid optional contract must not revoke preexisting digest-only migration.
            runtimeContract = try? fields.decode(RuntimeContract.self, forKey: .runtimeContract)
        }
    }

    private struct LocalReceipt: Decodable {
        let schemaVersion: Int
        let platform: String
        let architecture: String
        let record: Record

        private enum CodingKeys: String, CodingKey { case schemaVersion, platform, architecture }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
            platform = try fields.decode(String.self, forKey: .platform)
            architecture = try fields.decode(String.self, forKey: .architecture)
            record = try Record(from: decoder)
        }
    }

    private struct BundleReceipt: Decodable {
        let schemaVersion: Int
        let platform: String
        let architecture: String
        let cores: [Record]
    }
}
