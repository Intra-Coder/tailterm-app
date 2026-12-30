package tech.intrador.tailterm.files

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.icu.lang.UCharacter
import android.net.Uri
import android.os.FileUriExposedException
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role.Companion.Checkbox as CheckboxRole
import androidx.compose.ui.semantics.Role.Companion.Image as ImageRole
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.LinkInteractionListener
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.ImageLoader
import coil3.compose.AsyncImagePainter
import coil3.compose.LocalPlatformContext
import coil3.compose.rememberAsyncImagePainter
import coil3.compose.rememberConstraintsSizeResolver
import coil3.request.ImageRequest
import coil3.serviceLoaderEnabled
import coil3.size.Precision
import coil3.size.SizeResolver
import com.mikepenz.markdown.annotator.DefaultAnnotatorSettings
import com.mikepenz.markdown.annotator.buildMarkdownAnnotatedString
import com.mikepenz.markdown.coil3.Coil3ImageTransformerImpl
import com.mikepenz.markdown.compose.LocalMarkdownA11yLabels
import com.mikepenz.markdown.compose.components.markdownComponents
import com.mikepenz.markdown.compose.elements.MarkdownAlert
import com.mikepenz.markdown.compose.elements.MarkdownCheckBox
import com.mikepenz.markdown.compose.elements.MarkdownTable
import com.mikepenz.markdown.compose.elements.MarkdownTableHeader
import com.mikepenz.markdown.compose.elements.MarkdownTableRow
import com.mikepenz.markdown.m3.Markdown
import com.mikepenz.markdown.m3.markdownColor
import com.mikepenz.markdown.m3.markdownTypography
import com.mikepenz.markdown.model.ImageData
import com.mikepenz.markdown.model.ImageTransformer
import com.mikepenz.markdown.model.MarkdownA11yLabels
import com.mikepenz.markdown.model.MarkdownAlertType
import com.mikepenz.markdown.model.MarkdownAnnotator
import com.mikepenz.markdown.model.MarkdownColors
import com.mikepenz.markdown.model.MarkdownTypography
import com.mikepenz.markdown.model.State
import com.mikepenz.markdown.model.markdownAnnotator
import com.mikepenz.markdown.model.markdownDimens
import com.mikepenz.markdown.model.markdownInlineContent
import com.mikepenz.markdown.model.markdownPadding
import com.mikepenz.markdown.model.rememberMarkdownState
import com.mikepenz.markdown.utils.MARKDOWN_TAG_IMAGE_URL
import com.mikepenz.markdown.utils.findAlertType
import com.mikepenz.markdown.utils.getUnescapedTextInNode
import java.io.File
import org.intellij.markdown.MarkdownElementTypes
import org.intellij.markdown.MarkdownTokenTypes
import org.intellij.markdown.ast.ASTNode
import org.intellij.markdown.ast.LeafASTNode
import org.intellij.markdown.ast.findChildOfType
import org.intellij.markdown.ast.getTextInNode
import org.intellij.markdown.flavours.gfm.GFMElementTypes
import org.intellij.markdown.flavours.gfm.GFMTokenTypes
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.spacing

// Link emphasis should inherit the surrounding text size, including in headings.
private val previewLinkStyle = TextLinkStyles(
    style = SpanStyle(fontWeight = FontWeight.Bold, textDecoration = TextDecoration.Underline),
)

/**
 * The rendered preview of the editor's current text. Images are resolved against the Markdown
 * file's folder and downloaded through the same Remote files cache as the image viewer. The
 * loader is built without any network fetcher and only ever receives a local [File], so the
 * preview cannot reach beyond the Machine the file is on.
 */
@Composable
internal fun MarkdownPreview(
    text: String,
    markdownPath: String,
    viewModel: FilesViewModel,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    // Coil 3 core has no network fetcher, and the app adds no coil-network artifact. Service-loader
    // components are disabled too, so even a later coil-network artifact could not give this loader
    // a network fetcher: the only images it can load are the local files handed to it.
    val imageLoader = remember(context) {
        ImageLoader.Builder(context).serviceLoaderEnabled(false).build()
    }
    DisposableEffect(imageLoader) {
        onDispose { imageLoader.shutdown() }
    }
    val previewWidth = rememberConstraintsSizeResolver()
    val previewImages = remember(viewModel, markdownPath, imageLoader, previewWidth) {
        PreviewImages(viewModel, imageLoader, previewWidth)
    }
    val state by key(text) { rememberMarkdownState(text, lookupLinks = false).state.collectAsState() }
    val definitions = remember(state) { (state as? State.Success)?.let(::linkDefinitions).orEmpty() }
    val images = remember(state, definitions) { (state as? State.Success)?.let { imageReferences(it, definitions) }.orEmpty() }
    val tablesWithImages = remember(images) { images.values.mapNotNull { it.tableOffset }.toSet() }
    val loads = buildMap {
        for (link in images.values.mapNotNull { it.link }.distinct()) {
            put(link, key(previewImages, link) { previewImages.load(link) })
        }
    }
    val readyImages = remember(images, loads) { ReadyPreviewImages(images, loads) }
    val alertNote = stringResource(R.string.files_preview_alert_note)
    val alertTip = stringResource(R.string.files_preview_alert_tip)
    val alertImportant = stringResource(R.string.files_preview_alert_important)
    val alertWarning = stringResource(R.string.files_preview_alert_warning)
    val alertCaution = stringResource(R.string.files_preview_alert_caution)
    val checked = stringResource(R.string.files_preview_checked)
    val unchecked = stringResource(R.string.files_preview_unchecked)
    val components = remember(
        previewImages,
        images,
        loads,
        tablesWithImages,
        alertNote,
        alertTip,
        alertImportant,
        alertWarning,
        alertCaution,
        checked,
        unchecked,
    ) {
        markdownComponents(
            checkbox = { model ->
                MarkdownCheckBox(
                    content = model.content,
                    node = model.node,
                    style = model.typography.text,
                ) { isChecked, modifier ->
                    Checkbox(
                        checked = isChecked,
                        onCheckedChange = null,
                        modifier = modifier.semantics {
                            role = CheckboxRole
                            stateDescription = if (isChecked) checked else unchecked
                        },
                    )
                }
            },
            alert = { model ->
                val type = model.node.findAlertType(model.content) ?: MarkdownAlertType.NOTE
                MarkdownAlert(
                    content = model.content,
                    node = model.node,
                    type = type,
                    title = when (type) {
                        MarkdownAlertType.NOTE -> alertNote
                        MarkdownAlertType.TIP -> alertTip
                        MarkdownAlertType.IMPORTANT -> alertImportant
                        MarkdownAlertType.WARNING -> alertWarning
                        MarkdownAlertType.CAUTION -> alertCaution
                    },
                    style = model.typography.alertTitle,
                )
            },
            image = { model -> PreviewImage(images[model.node.startOffset], loads, previewImages, inline = false) },
            inlineImage = { model ->
                PreviewImage(images[model.content.toIntOrNull()], loads, previewImages, inline = true)
            },
            table = { model ->
                if (model.node.startOffset in tablesWithImages) {
                    // A one-line cell can ellipsize away its image and the image's semantics.
                    MarkdownTable(
                        content = model.content,
                        node = model.node,
                        style = model.typography.table,
                        headerBlock = { content, header, width, style ->
                            MarkdownTableHeader(
                                content, header, width, style,
                                maxLines = Int.MAX_VALUE, overflow = TextOverflow.Clip,
                            )
                        },
                        rowBlock = { content, row, width, style ->
                            MarkdownTableRow(
                                content, row, width, style,
                                maxLines = Int.MAX_VALUE, overflow = TextOverflow.Clip,
                            )
                        },
                    )
                } else {
                    MarkdownTable(model.content, model.node, style = model.typography.table)
                }
            },
        )
    }
    val codeBlockLanguage = stringResource(R.string.files_preview_code_block_language)
    val codeLanguage = stringResource(R.string.files_preview_code_language)
    val alert = stringResource(R.string.files_preview_alert)
    val labels = MarkdownA11yLabels(
        blockquote = stringResource(R.string.files_preview_quote),
        codeBlock = stringResource(R.string.files_preview_code_block),
        codeBlockWithLanguage = { language -> String.format(codeBlockLanguage, language) },
        codeLanguage = { language -> String.format(codeLanguage, language) },
        codeFallbackLanguage = stringResource(R.string.files_preview_code_fallback),
        copyCode = stringResource(R.string.files_preview_copy_code),
        alert = { title -> String.format(alert, title) },
    )
    var pendingAddress by remember(markdownPath, text) { mutableStateOf<String?>(null) }
    val uriHandler = remember(markdownPath, text) {
        object : UriHandler {
            override fun openUri(uri: String) {
                previewLinkAddress(uri)?.let { pendingAddress = it }
            }
        }
    }
    val type = MaterialTheme.typography
    val typography = markdownTypography(
        h1 = type.headlineMedium,
        h2 = type.headlineSmall,
        h3 = type.titleLarge,
        h4 = type.titleMedium,
        h5 = type.titleSmall,
        h6 = type.labelMedium,
        textLink = previewLinkStyle,
    )
    val colors = markdownColor()
    val dimens = markdownDimens()
    CompositionLocalProvider(
        LocalMarkdownA11yLabels provides labels,
        LocalUriHandler provides uriHandler,
    ) {
        BoxWithConstraints(
            modifier.fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.md)
                .then(previewWidth),
        ) {
            val markers = imageMarkers(
                images, loads, maxWidth, dimens.tableCellWidth - dimens.tableCellPadding * 2, previewImages,
            )
            val annotator = remember(markers, definitions, typography, colors, uriHandler) {
                previewAnnotator(markers, definitions, typography, colors, uriHandler)
            }
            Markdown(
                state = state,
                modifier = Modifier.fillMaxWidth(),
                typography = typography,
                colors = colors,
                padding = markdownPadding(block = MaterialTheme.spacing.xs),
                dimens = dimens,
                imageTransformer = readyImages,
                annotator = annotator,
                inlineContent = markdownInlineContent(
                    markers.mapKeys { (offset, _) -> imageMarkerId(offset) },
                ),
                components = components,
            )
        }
    }
    pendingAddress?.let { address -> OpenPreviewLinkDialog(address) { pendingAddress = null } }
}

@Composable
private fun OpenPreviewLinkDialog(address: String, onDismiss: () -> Unit) {
    val context = LocalContext.current
    var failed by remember(address) { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.files_preview_open_link_title)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm)) {
                SelectionContainer {
                    Text(address, style = MaterialTheme.typography.bodyMedium.copy(textDirection = TextDirection.Ltr))
                }
                if (failed) {
                    Text(
                        stringResource(R.string.files_preview_open_link_unavailable),
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                if (openPreviewLink(context, address)) onDismiss() else failed = true
            }) { Text(stringResource(R.string.files_preview_open_link)) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.files_preview_cancel_link)) }
        },
    )
}

private fun openPreviewLink(context: Context, address: String): Boolean {
    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(address).normalizeScheme())
        .addCategory(Intent.CATEGORY_BROWSABLE)
    return try {
        context.startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    } catch (_: FileUriExposedException) {
        false
    }
}

private val labelWhitespace = Regex("[ \t\r\n]+")
private const val PREVIEW_IMAGE_RANGE = "preview-image"

private fun ASTNode.referenceKey(source: String): String = UCharacter.foldCase(
    getTextInNode(source).toString().removeSurrounding("[", "]")
        .trim(' ', '\t', '\r', '\n').replace(labelWhitespace, " "),
    true,
)

private fun ASTNode.destination(source: String): String? =
    (findChildOfType(MarkdownElementTypes.LINK_DESTINATION) ?: findChildOfType(MarkdownElementTypes.AUTOLINK))
        ?.getTextInNode(source)?.let(::markdownLinkDestination)

private fun linkDefinitions(state: State.Success): Map<String, String> = buildMap {
    fun visit(node: ASTNode) {
        if (node.type == MarkdownElementTypes.LINK_DEFINITION) {
            val label = node.findChildOfType(MarkdownElementTypes.LINK_LABEL) ?: return
            putIfAbsent(label.referenceKey(state.content), node.destination(state.content).orEmpty())
        } else {
            node.children.forEach(::visit)
        }
    }
    visit(state.node)
}

private data class PreviewLink(val label: ASTNode?, val destination: String?)

private fun ASTNode.linkLabel(): ASTNode? = when (type) {
    MarkdownElementTypes.INLINE_LINK, MarkdownElementTypes.FULL_REFERENCE_LINK ->
        findChildOfType(MarkdownElementTypes.LINK_TEXT)
    MarkdownElementTypes.SHORT_REFERENCE_LINK -> findChildOfType(MarkdownElementTypes.LINK_LABEL)
    else -> null
}

private fun ASTNode.link(source: String, definitions: Map<String, String>): PreviewLink? = when (type) {
    MarkdownElementTypes.INLINE_LINK -> PreviewLink(linkLabel(), destination(source))
    MarkdownElementTypes.FULL_REFERENCE_LINK, MarkdownElementTypes.SHORT_REFERENCE_LINK -> {
        val reference = findChildOfType(MarkdownElementTypes.LINK_LABEL)
        PreviewLink(linkLabel(), reference?.let { definitions[it.referenceKey(source)] })
    }
    else -> null
}

private fun ASTNode.autolinkText(source: String): String =
    // A bracketed autolink's destination is a token with the same name as its parent element.
    (findChildOfType(MarkdownTokenTypes.AUTOLINK) ?: this).getTextInNode(source).decodeMarkdown(processEscapes = false)

private fun previewAnnotator(
    markers: Map<Int, InlineTextContent>,
    definitions: Map<String, String>,
    typography: MarkdownTypography,
    colors: MarkdownColors,
    uriHandler: UriHandler,
): MarkdownAnnotator {
    val labelAnnotator = markdownAnnotator { source, node ->
        when (node.type) {
            MarkdownElementTypes.IMAGE -> appendPreviewImage(node.startOffset, markers)
            MarkdownElementTypes.AUTOLINK, MarkdownTokenTypes.EMAIL_AUTOLINK, GFMTokenTypes.GFM_AUTOLINK -> {
                append(node.autolinkText(source))
                true
            }
            MarkdownElementTypes.INLINE_LINK, MarkdownElementTypes.FULL_REFERENCE_LINK, MarkdownElementTypes.SHORT_REFERENCE_LINK -> {
                append(node.link(source, definitions)?.label?.getUnescapedTextInNode(source)?.removeSurrounding("[", "]")
                    ?: node.getUnescapedTextInNode(source))
                true
            }
            else -> false
        }
    }
    val labelSettings = DefaultAnnotatorSettings(
        linkTextSpanStyle = typography.textLink,
        codeSpanStyle = typography.inlineCode.copy(background = colors.inlineCodeBackground).toSpanStyle(),
        annotator = labelAnnotator,
        linkInteractionListener = LinkInteractionListener { /* A link label cannot activate another link. */ },
        highlightSpanStyle = SpanStyle(color = colors.highlightText, background = colors.highlightBackground),
    )
    return markdownAnnotator { source, node ->
        when (node.type) {
            MarkdownElementTypes.IMAGE -> appendPreviewImage(node.startOffset, markers)
            MarkdownElementTypes.INLINE_LINK, MarkdownElementTypes.FULL_REFERENCE_LINK, MarkdownElementTypes.SHORT_REFERENCE_LINK -> {
                val link = node.link(source, definitions)
                val label = link?.label
                if (label == null) {
                    append(node.getUnescapedTextInNode(source))
                } else if (link.destination == null && node.type != MarkdownElementTypes.INLINE_LINK) {
                    // Keep an unresolved reference literal without exposing destinations of images in its label.
                    buildMarkdownAnnotatedString(source, label, labelSettings)
                    val reference = node.findChildOfType(MarkdownElementTypes.LINK_LABEL)
                    if (reference != null && reference != label) buildMarkdownAnnotatedString(source, reference, labelSettings)
                } else {
                    val address = link.destination?.let(::previewLinkAddress)
                    val children = label.children.drop(1).dropLast(1)
                    val text = buildAnnotatedString { buildMarkdownAnnotatedString(source, children, labelSettings) }
                    appendPreviewLink(text, address, typography.textLink, uriHandler)
                }
                true
            }
            MarkdownElementTypes.AUTOLINK, MarkdownTokenTypes.EMAIL_AUTOLINK, GFMTokenTypes.GFM_AUTOLINK -> {
                val label = node.autolinkText(source)
                val destination = if (node.type == MarkdownTokenTypes.EMAIL_AUTOLINK) "mailto:$label" else label
                val address = destination.takeUnless { node.parent?.type == MarkdownElementTypes.CODE_SPAN }
                    ?.let(::previewLinkAddress)
                appendPreviewLink(AnnotatedString(label), address, typography.textLink, uriHandler)
                true
            }
            else -> false
        }
    }
}

private fun AnnotatedString.Builder.appendPreviewLink(
    label: AnnotatedString,
    address: String?,
    styles: TextLinkStyles,
    uriHandler: UriHandler,
) {
    val start = length
    append(label)
    if (address == null) return

    // Text uses Compose click annotations. Each image handles the link on its own semantics node.
    val link = LinkAnnotation.Clickable(address, styles, LinkInteractionListener { uriHandler.openUri(address) })
    var cursor = 0
    for (image in label.getStringAnnotations(PREVIEW_IMAGE_RANGE, 0, label.length)) {
        if (label.subSequence(cursor, image.start).isNotBlank()) addLink(link, start + cursor, start + image.start)
        cursor = image.end
    }
    if (label.subSequence(cursor, label.length).isNotBlank()) addLink(link, start + cursor, length)
}

private fun AnnotatedString.Builder.appendPreviewImage(offset: Int, markers: Map<Int, InlineTextContent>): Boolean {
    val start = length
    val rendererId = "${MARKDOWN_TAG_IMAGE_URL}_$offset"
    if (offset in markers) {
        appendInlineContent(imageMarkerId(offset))
        // Count this placeholder in the renderer's ordered image list without using its sizing.
        addStringAnnotation(MARKDOWN_TAG_IMAGE_URL, "${MARKDOWN_TAG_IMAGE_URL}_marker-$offset", start, length)
    } else {
        appendInlineContent(rendererId, offset.toString())
    }
    addStringAnnotation(PREVIEW_IMAGE_RANGE, "", start, length)
    return true
}

private data class PreviewImageReference(
    val link: String?,
    val alt: String?,
    val tableOffset: Int?,
    val linkAddress: String?,
)

private fun ASTNode.plainImageAlt(source: String, definitions: Map<String, String>): String = buildString {
    fun ASTNode.resolvedLabel(): ASTNode? {
        val link = link(source, definitions) ?: return null
        return link.label.takeIf { type == MarkdownElementTypes.INLINE_LINK || link.destination != null }
    }

    fun appendNodes(nodes: List<ASTNode>) {
        for ((index, node) in nodes.withIndex()) {
            val children = node.children
            when (node.type) {
                MarkdownElementTypes.INLINE_LINK,
                MarkdownElementTypes.FULL_REFERENCE_LINK,
                MarkdownElementTypes.SHORT_REFERENCE_LINK -> {
                    val label = node.resolvedLabel()
                    // Reference candidates without definitions are ordinary bracketed inline text.
                    appendNodes(if (label == null) children else label.children.drop(1).dropLast(1))
                }
                MarkdownElementTypes.IMAGE -> appendNodes(children)
                MarkdownElementTypes.LINK_TEXT, MarkdownElementTypes.LINK_LABEL -> appendNodes(children)
                MarkdownElementTypes.EMPH -> appendNodes(children.drop(1).dropLast(1))
                MarkdownElementTypes.STRONG, GFMElementTypes.HIGHLIGHT -> appendNodes(children.drop(2).dropLast(2))
                GFMElementTypes.STRIKETHROUGH -> {
                    val delimiters = children.takeWhile { it.type == GFMTokenTypes.TILDE }.size
                    appendNodes(children.drop(delimiters).dropLast(delimiters))
                }
                MarkdownElementTypes.CODE_SPAN, GFMElementTypes.INLINE_MATH, GFMElementTypes.BLOCK_MATH -> {
                    for (part in children.drop(1).dropLast(1)) append(part.getTextInNode(source))
                }
                MarkdownElementTypes.AUTOLINK, MarkdownTokenTypes.EMAIL_AUTOLINK, GFMTokenTypes.GFM_AUTOLINK -> {
                    append(node.autolinkText(source))
                }
                MarkdownTokenTypes.LT -> if (nodes.getOrNull(index + 1)?.type != MarkdownTokenTypes.EMAIL_AUTOLINK) append('<')
                MarkdownTokenTypes.GT -> if (nodes.getOrNull(index - 1)?.type != MarkdownTokenTypes.EMAIL_AUTOLINK) append('>')
                MarkdownTokenTypes.EXCLAMATION_MARK -> {
                    // Inside image alt, the parser can represent a nested image as '!' followed by a link.
                    val next = nodes.getOrNull(index + 1)
                    if (next?.startOffset != node.endOffset || next.resolvedLabel() == null) append('!')
                }
                MarkdownTokenTypes.HTML_TAG, MarkdownTokenTypes.BLOCK_QUOTE -> Unit
                MarkdownTokenTypes.EOL, MarkdownTokenTypes.HARD_LINE_BREAK -> append(' ')
                MarkdownTokenTypes.TEXT -> append(node.getTextInNode(source).decodeMarkdown())
                else -> if (node is LeafASTNode) append(node.getTextInNode(source))
            }
        }
    }
    appendNodes(children.drop(1).dropLast(1))
}.replace(whitespace, " ").trim()

private fun imageReferences(state: State.Success, definitions: Map<String, String>): Map<Int, PreviewImageReference> = buildMap {
    fun visit(node: ASTNode, enclosingAddress: String?) {
        if (node.type == MarkdownElementTypes.IMAGE) {
            val image = node.children.firstNotNullOfOrNull { it.link(state.content, definitions) }
            val alt = image?.label?.plainImageAlt(state.content, definitions)
            val tableOffset = generateSequence(node.parent) { it.parent }
                .firstOrNull { it.type == GFMElementTypes.TABLE }?.startOffset
            put(
                node.startOffset,
                PreviewImageReference(image?.destination?.takeIf(String::isNotBlank), alt, tableOffset, enclosingAddress),
            )
            return
        }
        val link = if (enclosingAddress == null) node.link(state.content, definitions) else null
        val address = link?.destination?.let(::previewLinkAddress)
        for (child in node.children) {
            visit(child, if (child === link?.label) address else enclosingAddress)
        }
    }
    visit(state.node, null)
}

private fun imageMarkerId(offset: Int): String = "preview-image-$offset"

/** Provides text-sized inline content while an image is loading or cannot be shown. */
@Composable
private fun imageMarkers(
    images: Map<Int, PreviewImageReference>,
    loads: Map<String, PreviewImageLoad>,
    previewWidth: Dp,
    tableContentWidth: Dp,
    previewImages: PreviewImages,
): Map<Int, InlineTextContent> {
    val density = LocalDensity.current
    val textMeasurer = rememberTextMeasurer()
    val style = MaterialTheme.typography.bodySmall
    val unavailable = stringResource(R.string.files_preview_image_unavailable)
    val unavailableWithAlt = stringResource(R.string.files_preview_image_unavailable_alt)
    return remember(
        images, loads, previewWidth, tableContentWidth, previewImages, textMeasurer, density,
        style, unavailable, unavailableWithAlt,
    ) {
        buildMap {
            for ((offset, image) in images) {
                val placeholder = when (loads[image.link]) {
                    is PreviewImageLoad.Ready -> continue
                    PreviewImageLoad.Loading -> with(density) {
                        Placeholder(16.dp.toSp(), 16.dp.toSp(), PlaceholderVerticalAlign.TextCenter)
                    }
                    PreviewImageLoad.Unavailable, null -> {
                        val label = imageUnavailableLabel(image.alt, unavailable, unavailableWithAlt)
                        val maxWidth = if (image.tableOffset != null) tableContentWidth else previewWidth * 0.75f
                        val size = textMeasurer.measure(
                            text = label,
                            style = style,
                            overflow = TextOverflow.Ellipsis,
                            maxLines = 2,
                            constraints = Constraints(maxWidth = with(density) { maxWidth.roundToPx() }),
                        ).size
                        with(density) {
                            Placeholder(size.width.toSp(), size.height.toSp(), PlaceholderVerticalAlign.TextCenter)
                        }
                    }
                }
                put(offset, InlineTextContent(placeholder) {
                    PreviewImage(image, loads, previewImages, inline = true)
                })
            }
        }
    }
}

/**
 * A block or inline image. While it downloads, a placeholder shows how far it has come. When the
 * reference is a web address, is missing or cannot be read, the renderer's default would draw
 * nothing; this shows the alt text instead.
 */
@Composable
private fun PreviewImage(
    image: PreviewImageReference?,
    loads: Map<String, PreviewImageLoad>,
    previewImages: PreviewImages,
    inline: Boolean,
) {
    val link = image?.link
    val alt = image?.alt
    val linkAddress = image?.linkAddress
    val data = when (val load = loads[link]) {
        PreviewImageLoad.Loading -> {
            ImageLoading(link?.let { previewImages.progress(it) }, inline, Modifier.previewImageLink(linkAddress))
            return
        }

        PreviewImageLoad.Unavailable, null -> {
            UnavailableImage(
                imageUnavailableLabel(
                    alt,
                    stringResource(R.string.files_preview_image_unavailable),
                    stringResource(R.string.files_preview_image_unavailable_alt),
                ),
                linkAddress,
            )
            return
        }

        is PreviewImageLoad.Ready -> load.data
    }
    val size = if (inline) Modifier.fillMaxSize() else data.modifier.fillMaxWidth()
    Image(
        painter = data.painter,
        contentDescription = alt,
        modifier = size.previewImageLink(linkAddress),
        alignment = data.alignment,
        contentScale = data.contentScale,
        alpha = data.alpha,
        colorFilter = data.colorFilter,
    )
}

/** The placeholder of an image on its way, with its [progress] once the download reports it. */
@Composable
private fun ImageLoading(progress: DownloadProgress?, inline: Boolean, modifier: Modifier) {
    val fraction = progress
        ?.takeIf { it.totalBytes > 0 }
        ?.let { (it.downloadedBytes.toFloat() / it.totalBytes).coerceIn(0f, 1f) }
    val label = stringResource(R.string.files_preview_image_loading)
    if (inline) {
        val indicator = modifier.size(16.dp).semantics { contentDescription = label }
        if (fraction == null) {
            CircularProgressIndicator(modifier = indicator, strokeWidth = 2.dp)
        } else {
            CircularProgressIndicator(progress = { fraction }, modifier = indicator, strokeWidth = 2.dp)
        }
        return
    }
    Column(
        modifier
            .fillMaxWidth()
            .padding(vertical = MaterialTheme.spacing.sm),
        verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
    ) {
        if (fraction == null) {
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        } else {
            LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
        }
        val amount = when {
            progress == null -> null
            progress.totalBytes > 0 -> stringResource(
                R.string.files_download_progress,
                sizeText(progress.downloadedBytes),
                sizeText(progress.totalBytes),
            )
            else -> sizeText(progress.downloadedBytes)
        }
        Text(
            text = if (amount == null) label else "$label $amount",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

private val whitespace = Regex("\\s+")

private fun imageUnavailableLabel(alt: String?, fallback: String, format: String): String =
    alt?.takeIf(String::isNotEmpty)?.let { format.format(it) } ?: fallback

@Composable
private fun Modifier.previewImageLink(address: String?): Modifier {
    if (address == null) return this
    val uriHandler = LocalUriHandler.current
    return clickable(
        onClickLabel = stringResource(R.string.files_preview_review_link),
        role = ImageRole,
    ) { uriHandler.openUri(address) }
}

@Composable
private fun UnavailableImage(label: String, linkAddress: String?) {
    val interaction = if (linkAddress == null) Modifier.focusable() else Modifier.previewImageLink(linkAddress)
    Box(
        Modifier
            .background(MaterialTheme.colorScheme.surfaceVariant, MaterialTheme.shapes.extraSmall)
            .semantics(mergeDescendants = true) {
                role = ImageRole
                contentDescription = label
            }
            .then(interaction),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.clearAndSetSemantics { },
        )
    }
}

/** Where one preview image stands: still on its way, shown from its cached file, or not shown. */
private sealed interface PreviewImageLoad {
    data object Loading : PreviewImageLoad

    data class Ready(val data: ImageData) : PreviewImageLoad

    data object Unavailable : PreviewImageLoad
}

/** The cached file behind a preview image once [FilesViewModel.previewImage] answered. */
private sealed interface PreviewFile {
    data object Waiting : PreviewFile

    data class Cached(val file: File) : PreviewFile

    data object Refused : PreviewFile
}

/**
 * Exposes only decoded local images to the renderer's image layout. The preview annotator supplies
 * its own inline content for other images before the renderer makes a URL-based placeholder.
 */
private class ReadyPreviewImages(
    private val images: Map<Int, PreviewImageReference>,
    private val loads: Map<String, PreviewImageLoad>,
) : ImageTransformer {
    @Composable
    override fun transform(link: String): ImageData? {
        val image = images[link.toIntOrNull()] ?: return null
        return (loads[image.link] as? PreviewImageLoad.Ready)?.data?.copy(contentDescription = image.alt)
    }

    @Composable
    override fun intrinsicSize(painter: Painter): Size = Coil3ImageTransformerImpl.intrinsicSize(painter)
}

/**
 * Loads a resolved image reference into the download cache, then hands Coil only that local file.
 * Refused references and decode failures both use the preview's unavailable-image marker.
 *
 * Every image of the text stays in memory while the preview shows, so a photo is decoded no wider
 * than the preview ([previewWidth], whose height is unbounded: the text scrolls), where its full
 * size would be drawn smaller anyway. The full-screen viewer decodes on its own, at full detail.
 */
private class PreviewImages(
    private val viewModel: FilesViewModel,
    private val imageLoader: ImageLoader,
    private val previewWidth: SizeResolver,
) {
    /** Where the image [link] stands. */
    @Composable
    fun load(link: String): PreviewImageLoad {
        val cached by produceState<PreviewFile>(initialValue = PreviewFile.Waiting) {
            value = viewModel.previewImage(link)?.let(PreviewFile::Cached) ?: PreviewFile.Refused
        }
        val file = when (val current = cached) {
            PreviewFile.Waiting -> return PreviewImageLoad.Loading
            PreviewFile.Refused -> return PreviewImageLoad.Unavailable
            is PreviewFile.Cached -> current.file
        }
        val platformContext = LocalPlatformContext.current
        val request = remember(file, platformContext, previewWidth) {
            ImageRequest.Builder(platformContext)
                .data(file)
                .size(previewWidth)
                // Scaled down only: a small image keeps its own size.
                .precision(Precision.INEXACT)
                .build()
        }
        val painter = rememberAsyncImagePainter(model = request, imageLoader = imageLoader)
        return when (painter.state.collectAsState().value) {
            is AsyncImagePainter.State.Success -> PreviewImageLoad.Ready(ImageData(painter, contentDescription = null))
            is AsyncImagePainter.State.Error -> PreviewImageLoad.Unavailable
            else -> PreviewImageLoad.Loading
        }
    }

    /** How far the image [link]'s download has come; null before its first report. */
    @Composable
    fun progress(link: String): DownloadProgress? {
        val running by viewModel.previewImageProgress.collectAsState()
        return running[viewModel.previewImagePath(link)]
    }
}
