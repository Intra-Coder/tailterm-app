package tech.intrador.tailterm

import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import tech.intrador.tailterm.theme.spacing

/**
 * A screen or list without content: [illustration] over [title] and an optional [line], in the
 * middle of the space it gets. TalkBack reads the text alone.
 *
 * The text comes first: when the height cannot hold both, as in landscape or with the keyboard
 * open, the illustration is left out. That takes a bounded height, so an item of a lazy list
 * passes `fillParentMaxHeight`; with no bound the illustration always shows. The window already
 * shrinks for the keyboard (`adjustResize`), so no inset is taken off here.
 */
@Composable
internal fun EmptyState(
    @DrawableRes illustration: Int,
    title: String,
    modifier: Modifier = Modifier,
    line: String? = null,
    action: (@Composable () -> Unit)? = null,
) {
    Layout(
        modifier = modifier.fillMaxWidth(),
        content = {
            Image(
                painterResource(illustration),
                contentDescription = null,
                modifier = Modifier.padding(top = MaterialTheme.spacing.lg),
            )
            Column(
                Modifier.padding(horizontal = MaterialTheme.spacing.xl, vertical = MaterialTheme.spacing.lg),
                verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Column(
                    Modifier.semantics(mergeDescendants = true) {},
                    verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
                    line?.let {
                        Text(
                            it,
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                }
                action?.invoke()
            }
        },
    ) { (imageMeasurable, textMeasurable), constraints ->
        val loose = Constraints(maxWidth = constraints.maxWidth)
        val text = textMeasurable.measure(loose)
        val image = imageMeasurable.measure(loose)
            .takeIf { !constraints.hasBoundedHeight || it.height + text.height <= constraints.maxHeight }
        val content = text.height + (image?.height ?: 0)
        val width = constraints.maxWidth
        val height = content.coerceIn(constraints.minHeight, constraints.maxHeight)
        layout(width, height) {
            val top = ((height - content) / 2).coerceAtLeast(0)
            image?.placeRelative((width - image.width) / 2, top)
            text.placeRelative((width - text.width) / 2, top + (image?.height ?: 0))
        }
    }
}
