import Foundation

public struct ThreeDSWirelessUpdates: Sendable {
    let first: ThreeDSUpdateStore?
    let second: ThreeDSUpdateStore?

    public init(first: ThreeDSUpdateStore?, second: ThreeDSUpdateStore?) {
        self.first = first
        self.second = second
    }

    func prepare(firstProfile: URL, secondProfile: URL) throws -> [String?] {
        let firstCard = try AzaharSDCard.wireless(profile: firstProfile)
        let secondCard = try AzaharSDCard.wireless(profile: secondProfile)
        let firstTarget = first.map { ThreeDSUpdateStore(sdCard: firstCard, baseTitleID: $0.baseTitleID) }
        let secondTarget = second.map { ThreeDSUpdateStore(sdCard: secondCard, baseTitleID: $0.baseTitleID) }
        let firstLabel = try synchronize(from: first, to: firstTarget)
        // When both players use the same game and source card, use the same staged version for both.
        let sameSource = first?.baseTitleID == second?.baseTitleID && first?.sdCard.path == second?.sdCard.path
        let secondLabel = try synchronize(from: sameSource ? firstTarget : second, to: secondTarget)
        return [firstLabel, secondLabel]
    }

    private func synchronize(from source: ThreeDSUpdateStore?, to target: ThreeDSUpdateStore?) throws -> String? {
        guard let source, let target else { return nil }
        let active = try source.synchronizeActiveUpdate(to: target)
        if let version = active?.version { return "更新包 TMD \(version)" }
        return active == nil ? "本体" : "已安装的更新"
    }

}
