import Foundation

public struct ThreeDSWirelessUpdates: Sendable {
    public enum Player: Int, CaseIterable, Sendable {
        case first = 1, second
    }

    public enum Selection: Equatable, Sendable {
        case baseGame
        case installed(version: UInt16?)
    }

    public struct Failure: Error, Sendable {
        public enum Step: Sendable {
            case singlePlayerStorage, wirelessStorage, synchronization
        }

        public let player: Player
        public let step: Step
        public let cause: any Error

        public init(player: Player, step: Step, cause: any Error) {
            self.player = player
            self.step = step
            self.cause = cause
        }
    }

    let first: ThreeDSUpdateStore?
    let second: ThreeDSUpdateStore?

    public init(first: ThreeDSUpdateStore?, second: ThreeDSUpdateStore?) {
        self.first = first
        self.second = second
    }

    func prepare(firstProfile: URL, secondProfile: URL) throws -> [Selection?] {
        let firstCard = try Self.wirelessCard(for: .first, profile: firstProfile)
        let secondCard = try Self.wirelessCard(for: .second, profile: secondProfile)
        let firstTarget = first.map { ThreeDSUpdateStore(sdCard: firstCard, baseTitleID: $0.baseTitleID) }
        let secondTarget = second.map { ThreeDSUpdateStore(sdCard: secondCard, baseTitleID: $0.baseTitleID) }
        let firstSelection = try synchronize(for: .first, from: first, to: firstTarget)
        // When both players use the same game and source card, use the same staged version for both.
        let sameSource = first?.baseTitleID == second?.baseTitleID && first?.sdCard.path == second?.sdCard.path
        let secondSelection = try synchronize(for: .second, from: sameSource ? firstTarget : second, to: secondTarget)
        return [firstSelection, secondSelection]
    }

    static func wirelessCard(for player: Player, profile: URL) throws -> URL {
        do { return try AzaharSDCard.wireless(profile: profile) }
        catch { throw Failure(player: player, step: .wirelessStorage, cause: error) }
    }

    private func synchronize(for player: Player, from source: ThreeDSUpdateStore?, to target: ThreeDSUpdateStore?) throws -> Selection? {
        guard let source, let target else { return nil }
        do {
            guard let active = try source.synchronizeActiveUpdate(to: target) else { return .baseGame }
            return .installed(version: active.version)
        } catch {
            throw Failure(player: player, step: .synchronization, cause: error)
        }
    }
}
