import Foundation
import Testing
import WorkspaceLayout

// Reference values from core/UiPalette.kt, independent of the contrast checks.
@Test func androidPaletteValues() {
    let colors: [(WorkspacePalette.Role, UInt32, UInt32)] = [
        (.primary, 0xFF2F5D46, 0xFF7AD6A2),
        (.onPrimary, 0xFFFFFFFF, 0xFF072917),
        (.primaryContainer, 0xFFCFE9D8, 0xFF1D4B34),
        (.onPrimaryContainer, 0xFF0B281B, 0xFFCFE9D8),
        (.inversePrimary, 0xFF7AD6A2, 0xFF2F5D46),
        (.secondary, 0xFF4E6355, 0xFFB5CCBC),
        (.onSecondary, 0xFFFFFFFF, 0xFF20352A),
        (.secondaryContainer, 0xFFDCE5DC, 0xFF232D3B),
        (.onSecondaryContainer, 0xFF18231C, 0xFFDCE5F2),
        (.tertiary, 0xFF3A6470, 0xFFA2CEDB),
        (.onTertiary, 0xFFFFFFFF, 0xFF023640),
        (.tertiaryContainer, 0xFFBEEAF7, 0xFF214C57),
        (.onTertiaryContainer, 0xFF001F27, 0xFFBEEAF7),
        (.surface, 0xFFFAFAF7, 0xFF0D1015),
        (.onSurface, 0xFF1A1C18, 0xFFE6EBF2),
        (.surfaceVariant, 0xFFDBDCD2, 0xFF2E3748),
        (.onSurfaceVariant, 0xFF44483E, 0xFF9AA6B8),
        (.inverseSurface, 0xFF2A2F36, 0xFFE6EBF2),
        (.inverseOnSurface, 0xFFF3F6FA, 0xFF1A212B),
        (.error, 0xFFBA1A1A, 0xFFFFB4AB),
        (.onError, 0xFFFFFFFF, 0xFF690005),
        (.errorContainer, 0xFFFFDAD6, 0xFF690005),
        (.onErrorContainer, 0xFF410002, 0xFFFFDAD6),
        (.outline, 0xFF74786D, 0xFF647084),
        (.outlineVariant, 0xFFD6D8CE, 0xFF2A3240),
        (.scrim, 0xFF000000, 0xFF000000),
        (.surfaceBright, 0xFFFAFAF7, 0xFF2E3748),
        (.surfaceDim, 0xFFDBDCD2, 0xFF0D1015),
        (.surfaceContainerLowest, 0xFFFFFFFF, 0xFF141921),
        (.surfaceContainerLow, 0xFFF4F4EE, 0xFF171D26),
        (.surfaceContainer, 0xFFECECE4, 0xFF1D2430),
        (.surfaceContainerHigh, 0xFFE4E4DB, 0xFF242C3A),
        (.surfaceContainerHighest, 0xFFDBDCD2, 0xFF2E3748),
        (.online, 0xFF1B873F, 0xFF45D476),
        (.offline, 0xFF555555, 0xFF9E9E9E),
    ]
    for (role, light, dark) in colors {
        #expect(WorkspacePalette.light[role] == light)
        #expect(WorkspacePalette.dark[role] == dark)
    }
}

@Test func paletteContrast() {
    typealias Role = WorkspacePalette.Role
    let controls: [Role] = [.surface, .surfaceContainerLowest, .surfaceContainerLow, .surfaceContainer]
    let surfaces = controls + [.surfaceVariant, .surfaceBright, .surfaceDim,
                               .surfaceContainerHigh, .surfaceContainerHighest]
    let fills: [(Role, Role)] = [
        (.onPrimary, .primary), (.onPrimaryContainer, .primaryContainer),
        (.onSecondary, .secondary), (.onSecondaryContainer, .secondaryContainer),
        (.onTertiary, .tertiary), (.onTertiaryContainer, .tertiaryContainer),
        (.onError, .error), (.onErrorContainer, .errorContainer),
        (.inverseOnSurface, .inverseSurface), (.inversePrimary, .inverseSurface),
    ]
    for palette in [WorkspacePalette.light, .dark] {
        func contrast(_ ink: Role, _ surface: Role) -> Double {
            let a = luminance(palette[ink])
            let b = luminance(palette[surface])
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        for surface in surfaces {
            for text in [Role.onSurface, .onSurfaceVariant, .primary, .error] {
                #expect(contrast(text, surface) >= 4.5)
            }
            for mark in [Role.online, .offline, .secondary, .tertiary] {
                #expect(contrast(mark, surface) >= 3)
            }
        }
        for (text, fill) in fills { #expect(contrast(text, fill) >= 4.5) }
        for surface in controls { #expect(contrast(.outline, surface) >= 3) }
    }
}

private func luminance(_ argb: UInt32) -> Double {
    func channel(_ shift: Int) -> Double {
        let c = Double((argb >> shift) & 255) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
}
