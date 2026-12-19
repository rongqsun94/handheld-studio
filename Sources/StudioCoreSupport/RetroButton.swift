/// The libretro joypad order used by touch controls, keyboard mappings, and physical controllers.
public enum RetroButton: Int, CaseIterable, Sendable {
    case b, y, select, start, up, down, left, right, a, x, l, r

    public var mask: UInt16 { UInt16(1) << rawValue }
}
