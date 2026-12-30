/// The system appearance selects one fixed set of opaque ARGB values.
public enum WorkspacePalette: Sendable {
    case light, dark

    public enum Role: Sendable {
        case primary, onPrimary, primaryContainer, onPrimaryContainer
        case inversePrimary, secondary, onSecondary, secondaryContainer
        case onSecondaryContainer, tertiary, onTertiary, tertiaryContainer
        case onTertiaryContainer, surface, onSurface, surfaceVariant
        case onSurfaceVariant, inverseSurface, inverseOnSurface, error
        case onError, errorContainer, onErrorContainer, outline
        case outlineVariant, scrim, surfaceBright, surfaceDim
        case surfaceContainerLowest, surfaceContainerLow, surfaceContainer, surfaceContainerHigh
        case surfaceContainerHighest, online, offline
    }

    public func lightSystemIcons(on route: Route, sidebar: Placement.Sidebar, fullScreenImage: Bool) -> Bool {
        if self == .dark || fullScreenImage { return true }
        if case .session = route { return sidebar != .fixed }
        return false
    }

    public subscript(_ role: Role) -> UInt32 {
        switch role {
        case .primary: self == .light ? 0xFF2F5D46 : 0xFF7AD6A2
        case .onPrimary: self == .light ? 0xFFFFFFFF : 0xFF072917
        case .primaryContainer: self == .light ? 0xFFCFE9D8 : 0xFF1D4B34
        case .onPrimaryContainer: self == .light ? 0xFF0B281B : 0xFFCFE9D8
        case .inversePrimary: self == .light ? 0xFF7AD6A2 : 0xFF2F5D46
        case .secondary: self == .light ? 0xFF4E6355 : 0xFFB5CCBC
        case .onSecondary: self == .light ? 0xFFFFFFFF : 0xFF20352A
        case .secondaryContainer: self == .light ? 0xFFDCE5DC : 0xFF232D3B
        case .onSecondaryContainer: self == .light ? 0xFF18231C : 0xFFDCE5F2
        case .tertiary: self == .light ? 0xFF3A6470 : 0xFFA2CEDB
        case .onTertiary: self == .light ? 0xFFFFFFFF : 0xFF023640
        case .tertiaryContainer: self == .light ? 0xFFBEEAF7 : 0xFF214C57
        case .onTertiaryContainer: self == .light ? 0xFF001F27 : 0xFFBEEAF7
        case .surface: self == .light ? 0xFFFAFAF7 : 0xFF0D1015
        case .onSurface: self == .light ? 0xFF1A1C18 : 0xFFE6EBF2
        case .surfaceVariant: self == .light ? 0xFFDBDCD2 : 0xFF2E3748
        case .onSurfaceVariant: self == .light ? 0xFF44483E : 0xFF9AA6B8
        case .inverseSurface: self == .light ? 0xFF2A2F36 : 0xFFE6EBF2
        case .inverseOnSurface: self == .light ? 0xFFF3F6FA : 0xFF1A212B
        case .error: self == .light ? 0xFFBA1A1A : 0xFFFFB4AB
        case .onError: self == .light ? 0xFFFFFFFF : 0xFF690005
        case .errorContainer: self == .light ? 0xFFFFDAD6 : 0xFF690005
        case .onErrorContainer: self == .light ? 0xFF410002 : 0xFFFFDAD6
        case .outline: self == .light ? 0xFF74786D : 0xFF647084
        case .outlineVariant: self == .light ? 0xFFD6D8CE : 0xFF2A3240
        case .scrim: self == .light ? 0xFF000000 : 0xFF000000
        case .surfaceBright: self == .light ? 0xFFFAFAF7 : 0xFF2E3748
        case .surfaceDim: self == .light ? 0xFFDBDCD2 : 0xFF0D1015
        case .surfaceContainerLowest: self == .light ? 0xFFFFFFFF : 0xFF141921
        case .surfaceContainerLow: self == .light ? 0xFFF4F4EE : 0xFF171D26
        case .surfaceContainer: self == .light ? 0xFFECECE4 : 0xFF1D2430
        case .surfaceContainerHigh: self == .light ? 0xFFE4E4DB : 0xFF242C3A
        case .surfaceContainerHighest: self == .light ? 0xFFDBDCD2 : 0xFF2E3748
        case .online: self == .light ? 0xFF1B873F : 0xFF45D476
        case .offline: self == .light ? 0xFF555555 : 0xFF9E9E9E
        }
    }
}
