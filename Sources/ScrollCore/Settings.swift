import Foundation

/// Side-agnostic modifier flags used on key and mouse-button combos (e.g. `⇧⌘P`, `⌥G`, `⇧ Middle Click`).
public enum ModifierFlag: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case fn
    case control
    case option
    case shift
    case command

    public var symbol: String {
        switch self {
        case .fn: return "fn"
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        }
    }

    /// Standard Apple menu shortcut order: fn, ⌃, ⌥, ⇧, ⌘.
    public var sortOrder: Int {
        switch self {
        case .fn: return 0
        case .control: return 1
        case .option: return 2
        case .shift: return 3
        case .command: return 4
        }
    }

    public var cgFlagMaskRaw: UInt64 {
        switch self {
        case .fn: return 0x800000
        case .control: return 0x40000
        case .option: return 0x80000
        case .shift: return 0x20000
        case .command: return 0x100000
        }
    }

    /// Family flag PLUS device-dependent left/right side bits (`NX_DEVICE*KEYMASK`),
    /// so stripping a modifier leaves zero residual side bits on synthetic CGEvents.
    public var cgFullStripMaskRaw: UInt64 {
        switch self {
        case .fn: return 0x800000
        case .control: return 0x40000 | 0x0001 | 0x2000
        case .option: return 0x80000 | 0x0020 | 0x0040
        case .shift: return 0x20000 | 0x0002 | 0x0004
        case .command: return 0x100000 | 0x0008 | 0x0010
        }
    }

    public static func canonical(_ flags: [ModifierFlag]) -> [ModifierFlag] {
        Array(Set(flags)).sorted { $0.sortOrder < $1.sortOrder }
    }

    public static func activeFlags(in flagsRaw: UInt64) -> [ModifierFlag] {
        allCases.filter { (flagsRaw & $0.cgFlagMaskRaw) == $0.cgFlagMaskRaw }
    }
}

public enum TriggerKind: Codable, Equatable, Hashable, Sendable {
    /// Standalone side-specific modifier(s) (e.g., `Left Shift`, `Right Option`).
    case modifiers([ModifierTrigger])
    /// A keyboard key with optional side-agnostic modifiers (e.g., `G`, `F15`, `⇧⌘P`).
    case key(keyCode: UInt16, modifiers: [ModifierFlag] = [])
    /// A non-primary mouse button with optional side-agnostic modifiers (e.g., `Middle Click`, `⇧ Middle Click`).
    case mouseButton(buttonNumber: Int, modifiers: [ModifierFlag] = [])

    public var displayName: String {
        switch self {
        case .modifiers(let mods):
            let sorted = ModifierTrigger.canonical(mods)
            if sorted.count == 1 {
                return sorted[0].displayName
            }
            return sorted.map(\.compactSymbol).joined(separator: " ")

        case .key(let code, let mods):
            let keyName = KeyCodeCatalog.displayName(for: code)
            let sorted = ModifierFlag.canonical(mods)
            if sorted.isEmpty { return keyName }
            let modText = sorted.map(\.symbol).joined()
            return "\(modText)\(keyName)"

        case .mouseButton(let number, let mods):
            let btnName = number == 2 ? "Middle Click" : "Mouse \(number + 1)"
            let sorted = ModifierFlag.canonical(mods)
            if sorted.isEmpty { return btnName }
            let modText = sorted.map(\.symbol).joined()
            return "\(modText) \(btnName)"
        }
    }

    public var isPlainRegularTypingKey: Bool {
        switch self {
        case .key(let code, let mods):
            return mods.isEmpty && !KeyCodeCatalog.isFunctionKey(code) && !KeyCodeCatalog.isModifierKeyCode(code)
        case .modifiers, .mouseButton:
            return false
        }
    }

    public var comboModifiers: [ModifierFlag] {
        switch self {
        case .modifiers: return []
        case .key(_, let mods): return mods
        case .mouseButton(_, let mods): return mods
        }
    }

    public var modifierStripMask: UInt64 {
        switch self {
        case .modifiers(let mods):
            return mods.reduce(0) { $0 | $1.modifierFlag.cgFullStripMaskRaw }
        case .key(_, let mods), .mouseButton(_, let mods):
            return mods.reduce(0) { $0 | $1.cgFullStripMaskRaw }
        }
    }

    /// Canonicalized form (deduplicated & canonically ordered modifiers) so duplicate triggers always compare equal.
    public var canonicalized: TriggerKind {
        switch self {
        case .modifiers(let mods):
            return .modifiers(ModifierTrigger.canonical(mods))
        case .key(let code, let mods):
            return .key(keyCode: code, modifiers: ModifierFlag.canonical(mods))
        case .mouseButton(let number, let mods):
            return .mouseButton(buttonNumber: number, modifiers: ModifierFlag.canonical(mods))
        }
    }
}

public enum ModifierTrigger: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case leftControl
    case rightControl
    case leftOption
    case rightOption
    case leftShift
    case rightShift
    case leftCommand
    case rightCommand
    case fn

    public var displayName: String {
        switch self {
        case .leftShift: return "Left Shift"
        case .rightShift: return "Right Shift"
        case .leftControl: return "Left Control"
        case .rightControl: return "Right Control"
        case .leftOption: return "Left Option"
        case .rightOption: return "Right Option"
        case .leftCommand: return "Left Command"
        case .rightCommand: return "Right Command"
        case .fn: return "Fn"
        }
    }

    public var compactSymbol: String {
        switch self {
        case .leftShift: return "L⇧"
        case .rightShift: return "R⇧"
        case .leftControl: return "L⌃"
        case .rightControl: return "R⌃"
        case .leftOption: return "L⌥"
        case .rightOption: return "R⌥"
        case .leftCommand: return "L⌘"
        case .rightCommand: return "R⌘"
        case .fn: return "fn"
        }
    }

    public var modifierFlag: ModifierFlag {
        switch self {
        case .leftShift, .rightShift: return .shift
        case .leftControl, .rightControl: return .control
        case .leftOption, .rightOption: return .option
        case .leftCommand, .rightCommand: return .command
        case .fn: return .fn
        }
    }

    public var sortOrder: Int {
        switch self {
        case .fn: return 0
        case .leftControl: return 1
        case .rightControl: return 2
        case .leftOption: return 3
        case .rightOption: return 4
        case .leftShift: return 5
        case .rightShift: return 6
        case .leftCommand: return 7
        case .rightCommand: return 8
        }
    }

    public static func canonical(_ mods: [ModifierTrigger]) -> [ModifierTrigger] {
        Array(Set(mods)).sorted { $0.sortOrder < $1.sortOrder }
    }

    public var cgFlagMaskRaw: UInt64 {
        modifierFlag.cgFlagMaskRaw
    }

    public var deviceSideMaskRaw: UInt64? {
        switch self {
        case .leftControl: return 0x0001
        case .leftShift: return 0x0002
        case .rightShift: return 0x0004
        case .leftCommand: return 0x0008
        case .rightCommand: return 0x0010
        case .leftOption: return 0x0020
        case .rightOption: return 0x0040
        case .rightControl: return 0x2000
        case .fn: return nil
        }
    }

    public var keyCode: UInt16 {
        switch self {
        case .leftShift: return 0x38
        case .rightShift: return 0x3C
        case .leftControl: return 0x3B
        case .rightControl: return 0x3E
        case .leftOption: return 0x3A
        case .rightOption: return 0x3D
        case .leftCommand: return 0x37
        case .rightCommand: return 0x36
        case .fn: return 0x3F
        }
    }

    public static func from(keyCode: UInt16) -> ModifierTrigger? {
        switch keyCode {
        case 0x38: return .leftShift
        case 0x3C: return .rightShift
        case 0x3B: return .leftControl
        case 0x3E: return .rightControl
        case 0x3A: return .leftOption
        case 0x3D: return .rightOption
        case 0x37: return .leftCommand
        case 0x36: return .rightCommand
        case 0x3F: return .fn
        default: return nil
        }
    }

    public func isDown(in flagsRaw: UInt64) -> Bool {
        guard (flagsRaw & cgFlagMaskRaw) == cgFlagMaskRaw else { return false }
        if let sideMask = deviceSideMaskRaw {
            let familySideBits: UInt64
            switch self {
            case .leftShift, .rightShift: familySideBits = 0x0002 | 0x0004
            case .leftControl, .rightControl: familySideBits = 0x0001 | 0x2000
            case .leftOption, .rightOption: familySideBits = 0x0020 | 0x0040
            case .leftCommand, .rightCommand: familySideBits = 0x0008 | 0x0010
            case .fn: familySideBits = 0
            }
            if (flagsRaw & familySideBits) != 0 {
                return (flagsRaw & sideMask) == sideMask
            }
        }
        return true
    }
}

public enum ActivationMode: String, Codable, CaseIterable, Sendable {
    case hold
    case toggle

    public var displayName: String {
        switch self {
        case .hold: return "Hold"
        case .toggle: return "Toggle"
        }
    }
}

public struct TriggerBinding: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: TriggerKind
    public var mode: ActivationMode

    public init(id: UUID = UUID(), kind: TriggerKind, mode: ActivationMode = .hold) {
        self.id = id
        self.kind = kind.canonicalized
        self.mode = mode
    }
}

public enum AxisMode: String, Codable, CaseIterable, Sendable {
    case verticalOnly
    case smartLock
    case free2D

    public var displayName: String {
        switch self {
        case .verticalOnly: return "Vertical Only"
        case .smartLock: return "Smart Axis Lock"
        case .free2D: return "Free 2D"
        }
    }
}

public struct ScrollSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var triggers: [TriggerBinding]
    public var sensitivity: Double
    public var smoothing: Double
    public var acceleration: Double
    public var glide: Double
    public var flickEnergy: Double
    public var axisMode: AxisMode

    public static let tapThroughMaxDuration: Double = 0.25

    public static let defaults = ScrollSettings(
        isEnabled: true,
        triggers: [
            TriggerBinding(kind: .modifiers([.leftShift]), mode: .hold)
        ],
        sensitivity: 0.40,
        smoothing: 0.65,
        acceleration: 0.35,
        glide: 0.56,
        flickEnergy: 0.75,
        axisMode: .smartLock
    )

    public init(
        isEnabled: Bool = true,
        triggers: [TriggerBinding] = [TriggerBinding(kind: .modifiers([.leftShift]), mode: .hold)],
        sensitivity: Double = 0.40,
        smoothing: Double = 0.65,
        acceleration: Double = 0.35,
        glide: Double = 0.56,
        flickEnergy: Double = 0.75,
        axisMode: AxisMode = .smartLock
    ) {
        self.isEnabled = isEnabled
        self.triggers = triggers
        self.sensitivity = sensitivity
        self.smoothing = smoothing
        self.acceleration = acceleration
        self.glide = glide
        self.flickEnergy = flickEnergy
        self.axisMode = axisMode
    }

    public var frictionCoefficient: Double {
        let clamped = min(max(glide, 0.0), 1.0)
        let maxFriction = 9.0
        let minFriction = 1.35
        return maxFriction * pow(minFriction / maxFriction, clamped)
    }
}

public enum SettingsStore {
    private static let keyV4 = "com.jmorrell.TrackballScroll.settings.v4"
    private static let keyV3 = "com.jmorrell.TrackballScroll.settings.v3"
    public static let checkForUpdatesKey = "com.jmorrell.TrackballScroll.checkForUpdates"

    public static func load(from defaults: UserDefaults = .standard) -> ScrollSettings {
        if let data = defaults.data(forKey: keyV4),
           let decoded = try? JSONDecoder().decode(ScrollSettings.self, from: data) {
            return decoded
        }

        if let v3Data = defaults.data(forKey: keyV3),
           let migrated = migrateV3(data: v3Data) {
            save(migrated, to: defaults)
            return migrated
        }

        return .defaults
    }

    public static func save(_ settings: ScrollSettings, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: keyV4)
        }
    }

    public static func loadCheckForUpdates(from defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: checkForUpdatesKey) != nil else {
            return true
        }
        return defaults.bool(forKey: checkForUpdatesKey)
    }

    public static func saveCheckForUpdates(_ enabled: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: checkForUpdatesKey)
    }

    private struct LegacyV3: Decodable {
        enum LegacyTriggerKind: Decodable {
            case modifiers([ModifierTrigger])
            case key(keyCode: UInt16, modifiers: [ModifierTrigger])
            case mouseButton(buttonNumber: Int, modifiers: [ModifierTrigger])

            enum CodingKeys: String, CodingKey { case modifiers, key, mouseButton }
            enum ModKeys: String, CodingKey { case _0 }
            enum KeyKeys: String, CodingKey { case keyCode, modifiers }
            enum MouseKeys: String, CodingKey { case buttonNumber, modifiers }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if c.contains(.modifiers) {
                    let s = try c.nestedContainer(keyedBy: ModKeys.self, forKey: .modifiers)
                    self = .modifiers(try s.decode([ModifierTrigger].self, forKey: ._0))
                } else if c.contains(.key) {
                    let s = try c.nestedContainer(keyedBy: KeyKeys.self, forKey: .key)
                    self = .key(
                        keyCode: try s.decode(UInt16.self, forKey: .keyCode),
                        modifiers: (try? s.decode([ModifierTrigger].self, forKey: .modifiers)) ?? []
                    )
                } else {
                    let s = try c.nestedContainer(keyedBy: MouseKeys.self, forKey: .mouseButton)
                    self = .mouseButton(
                        buttonNumber: try s.decode(Int.self, forKey: .buttonNumber),
                        modifiers: (try? s.decode([ModifierTrigger].self, forKey: .modifiers)) ?? []
                    )
                }
            }

            var upgraded: TriggerKind {
                switch self {
                case .modifiers(let mods):
                    return .modifiers(mods)
                case .key(let code, let mods):
                    return .key(keyCode: code, modifiers: mods.map(\.modifierFlag)).canonicalized
                case .mouseButton(let btn, let mods):
                    return .mouseButton(buttonNumber: btn, modifiers: mods.map(\.modifierFlag)).canonicalized
                }
            }
        }

        struct LegacyBinding: Decodable {
            var id: UUID
            var kind: LegacyTriggerKind
            var mode: ActivationMode
        }

        var isEnabled: Bool
        var triggers: [LegacyBinding]
        var sensitivity: Double
        var smoothing: Double
        var acceleration: Double
        var glide: Double
        var flickEnergy: Double
        var axisMode: AxisMode
    }

    private static func migrateV3(data: Data) -> ScrollSettings? {
        guard let legacy = try? JSONDecoder().decode(LegacyV3.self, from: data) else { return nil }
        return ScrollSettings(
            isEnabled: legacy.isEnabled,
            triggers: legacy.triggers.map { TriggerBinding(id: $0.id, kind: $0.kind.upgraded, mode: $0.mode) },
            sensitivity: legacy.sensitivity,
            smoothing: legacy.smoothing,
            acceleration: legacy.acceleration,
            glide: legacy.glide,
            flickEnergy: legacy.flickEnergy,
            axisMode: legacy.axisMode
        )
    }
}
