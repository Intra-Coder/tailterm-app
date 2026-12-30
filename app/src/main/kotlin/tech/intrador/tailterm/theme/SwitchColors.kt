package tech.intrador.tailterm.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SwitchColors
import androidx.compose.material3.SwitchDefaults
import androidx.compose.runtime.Composable

/**
 * The colours of every switch in the app. Material draws a switch that is off in `outline`, which
 * is under 3:1 on the dark scheme's track; `UiPaletteTest` holds `onSurfaceVariant` above that on
 * every surface step.
 */
@Composable
internal fun tailtermSwitchColors(): SwitchColors = SwitchDefaults.colors(
    uncheckedThumbColor = MaterialTheme.colorScheme.onSurfaceVariant,
    uncheckedBorderColor = MaterialTheme.colorScheme.onSurfaceVariant,
)
