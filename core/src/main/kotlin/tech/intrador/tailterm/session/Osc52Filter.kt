package tech.intrador.tailterm.session

import java.io.ByteArrayOutputStream
import java.nio.charset.CharacterCodingException
import java.util.Base64

private const val NUL = 0x00
private const val BEL = 0x07
private const val CAN = 0x18
private const val SUB = 0x1a
private const val ESC = 0x1b
private const val DEL = 0x7f
private const val BACKSLASH = 0x5c

/** Longest command prefix kept byte for byte; past it the prefix is kept in its shortest form. */
private const val PREFIX_LIMIT = 64

/** Parameters libvterm keeps of one CSI sequence; it drops the ones after them. */
private const val CSI_PARAMETERS = 15

/** Longest OSC 52 payload that can become a clipboard write. */
private const val PAYLOAD_LIMIT = 100_000

/**
 * Removes OSC 52 from one ordered output stream and reports each valid clipboard write. Since it
 * already reads the stream as libvterm does, it also tells [modes] the CSI sequences that pass.
 *
 * It runs the tokenizer of termlib 0.4.0's libvterm (`parser.c`, UTF-8 mode, so C1 controls
 * arrive only as ESC Fe) over its input, and writes output that drives the emulator's copy of
 * that parser through the same transitions and callbacks, minus those of OSC 52:
 * - Bytes outside OSC 52 pass through unchanged and in order. Only an escape that may still
 *   open an OSC 52 is held, until its command number is known; any other OSC then streams.
 * - Inside OSC 52 only the payload is kept, up to [PAYLOAD_LIMIT]. Controls libvterm runs there
 *   still reach the terminal; a cancelling ESC is replayed as CAN followed by the escape it starts.
 * - A read (`?`), a malformed payload or an over-long prefix or payload never becomes a write.
 */
internal class Osc52Filter(
    private val modes: TerminalModes = TerminalModes(),
    private val emit: (SessionEvent) -> Unit,
) {
    private enum class Phase { GROUND, CSI_LEADER, CSI_ARGS, CSI_INTERMED, DCS_COMMAND, OSC_COMMAND, STRING, CLIPBOARD }

    // libvterm's parser state for the input.
    private var phase = Phase.GROUND
    private var inEsc = false
    private var intermediate = false
    private var command = -1

    // Bytes held back while they may still open an OSC 52 (libvterm: ESC pending, or OSC_COMMAND).
    private var holding = false
    private val held = ByteArrayOutputStream()
    private var heldOwnsEsc = false
    private var emulatorMidSequence = false
    private var prefixOverflow = false
    private var commandSpoiled = false
    private var sos = false

    // The CSI sequence being read, as libvterm's on_csi gets it, for [modes].
    private val csiMarks = StringBuilder()
    private val csiParameters = IntArray(CSI_PARAMETERS)
    private var csiParameter = 0

    private val payload = ByteArrayOutputStream()
    private var discardPayload = false

    private val output = ByteArrayOutputStream()

    private val isString get() = phase >= Phase.OSC_COMMAND

    fun accept(bytes: ByteArray) {
        var i = 0
        while (i < bytes.size) {
            // Most output is text between sequences, which passes through as one run.
            if (phase == Phase.GROUND && !inEsc && !holding) {
                val start = i
                while (i < bytes.size && bytes[i] != ESC.toByte() && bytes[i] != CAN.toByte() && bytes[i] != SUB.toByte()) i++
                output.write(bytes, start, i - start)
                if (i == bytes.size) break
            }
            step(bytes[i++].toInt() and 0xff)
        }
        flush()
    }

    /** The stream ended: releases a held escape unless it was opening an OSC 52. */
    fun finish() {
        if (holding) {
            if (phase == Phase.OSC_COMMAND && command == 52) dropHeld(neutralise = false) else releaseHeld()
        }
        flush()
    }

    private fun step(c: Int) {
        // libvterm keeps a pending ESC in the string data when a control, NUL, DEL or another
        // ESC follows it, so the payload can no longer be the one that was sent.
        if (phase == Phase.CLIPBOARD && inEsc && (c < 0x20 || c == DEL) && c != CAN && c != SUB) {
            discardPayload = true
        }
        // A NUL, DEL or control inside the command number flushes an empty fragment there, so
        // libvterm reports the string's first real fragment as not initial.
        if (phase == Phase.OSC_COMMAND && (c < 0x20 || c == DEL) && c != CAN && c != SUB && c != ESC && c != BEL) {
            commandSpoiled = true
        }
        when {
            c == NUL || c == DEL -> when {
                holding -> hold(c)
                phase != Phase.CLIPBOARD -> output.write(c)
            }
            c == CAN || c == SUB -> cancel(c)
            c == ESC -> escape()
            c == BEL && isString -> significant(c)
            c < 0x20 -> if (holding) hold(c) else output.write(c)
            else -> significant(c)
        }
    }

    private fun cancel(c: Int) {
        when {
            holding && phase == Phase.OSC_COMMAND && command == 52 -> dropHeld(neutralise = false)
            holding -> releaseHeld()
            phase == Phase.CLIPBOARD -> payload.reset()
        }
        output.write(c)
        phase = Phase.GROUND
        inEsc = false
        intermediate = false
    }

    private fun escape() {
        if (!isString && !holding) startHolding(ownsEsc = true, midSequence = phase != Phase.GROUND || inEsc)
        if (!isString) phase = Phase.GROUND
        inEsc = true
        intermediate = false
        when {
            phase == Phase.STRING -> output.write(ESC)
            phase == Phase.CLIPBOARD -> Unit
            else -> hold(ESC)
        }
    }

    private fun significant(c: Int) {
        if (inEsc) {
            if (!intermediate && c in 0x40..0x5f && (!isString || c == BACKSLASH)) {
                inEsc = false
                c1(c)
            } else if (isString) {
                abortString(c)
            } else {
                escapeByte(c)
            }
            return
        }
        when (phase) {
            Phase.GROUND -> output.write(c)
            Phase.CSI_LEADER, Phase.CSI_ARGS, Phase.CSI_INTERMED -> {
                output.write(c)
                csi(c)
            }
            Phase.DCS_COMMAND -> {
                output.write(c)
                if (c in 0x40..0x7e) phase = Phase.STRING
            }
            Phase.OSC_COMMAND -> oscCommand(c)
            Phase.STRING -> {
                output.write(c)
                if (c == BEL) phase = Phase.GROUND
            }
            Phase.CLIPBOARD -> if (c == BEL) endClipboard(write = true) else payloadByte(c)
        }
    }

    /** ESC Fe in libvterm: a C1 control, or ST inside a string. */
    private fun c1(c: Int) {
        when (phase) {
            Phase.STRING -> {
                output.write(c)
                phase = Phase.GROUND
            }
            Phase.CLIPBOARD -> endClipboard(write = true)
            Phase.OSC_COMMAND -> {
                if (command == 52) dropHeld(neutralise = emulatorMidSequence) else releaseHeld(c)
                phase = Phase.GROUND
            }
            else -> if (c == ']'.code) {
                command = -1
                commandSpoiled = false
                sos = false
                phase = Phase.OSC_COMMAND
                hold(c)
            } else {
                releaseHeld(c)
                sos = c == 'X'.code
                csiMarks.clear()
                csiParameters.fill(-1)
                csiParameter = 0
                phase = when (c) {
                    '['.code -> Phase.CSI_LEADER
                    'P'.code -> Phase.DCS_COMMAND
                    'X'.code, '^'.code, '_'.code -> Phase.STRING
                    else -> Phase.GROUND
                }
            }
        }
    }

    /** A byte after ESC outside a string that is not a C1 introducer. */
    private fun escapeByte(c: Int) {
        when (c) {
            in 0x20..0x2f -> {
                if (holding) releaseHeld(c) else output.write(c)
                intermediate = true
            }
            in 0x30..0x7e -> {
                if (c == 'c'.code && !intermediate) modes.reset()
                if (holding) releaseHeld(c) else output.write(c)
                inEsc = false
                intermediate = false
            }
            // libvterm ignores it and keeps waiting for the escape's final byte.
            else -> if (holding) hold(c) else output.write(c)
        }
    }

    /** ESC followed by anything but `\` cancels a string; libvterm then runs that byte as an escape. */
    private fun abortString(c: Int) {
        val passedThrough = when (phase) {
            Phase.STRING -> {
                output.write(c)
                true
            }
            Phase.OSC_COMMAND -> if (command == 52) {
                dropHeld(neutralise = false)
                output.write(CAN)
                false
            } else {
                releaseHeld(c)
                true
            }
            else -> {
                payload.reset()
                output.write(CAN)
                false
            }
        }
        phase = Phase.GROUND
        when (c) {
            in 0x20..0x2f -> {
                if (!passedThrough) {
                    output.write(ESC)
                    output.write(c)
                }
                intermediate = true
            }
            in 0x30..0x7e -> {
                if (c == 'c'.code) modes.reset()
                // Unhoisted ESC Fe has no handler in libvterm; the emulator would hoist it instead.
                if (!passedThrough && c !in 0x40..0x5f) {
                    output.write(ESC)
                    output.write(c)
                }
                inEsc = false
            }
            // BEL or a high byte: ignored, the escape stays open and may still become an OSC.
            else -> if (passedThrough) {
                startHolding(ownsEsc = false, midSequence = true)
            } else {
                startHolding(ownsEsc = true, midSequence = false)
                hold(ESC)
            }
        }
    }

    private fun csi(c: Int) {
        if (phase == Phase.CSI_LEADER) {
            if (c in 0x3c..0x3f) return csiMark(c)
            phase = Phase.CSI_ARGS
        }
        if (phase == Phase.CSI_ARGS) {
            if (c in '0'.code..'9'.code) return csiDigit(c - '0'.code)
            if (c == ':'.code || c == ';'.code) {
                if (csiParameter < CSI_PARAMETERS) csiParameter++
                return
            }
            phase = Phase.CSI_INTERMED
        }
        if (c in 0x20..0x2f) return csiMark(c)
        phase = Phase.GROUND
        // Every sequence that changes a mode has a mark; colours and cursor moves have none.
        if (csiMarks.isNotEmpty()) modes.csi(csiMarks.append(c.toChar()).toString(), csiParameters)
    }

    /** Keeps a leader or intermediate byte. No mode change has two, so more need not be told apart. */
    private fun csiMark(c: Int) {
        if (csiMarks.length < 2) csiMarks.append(c.toChar())
    }

    private fun csiDigit(digit: Int) {
        if (csiParameter == CSI_PARAMETERS) return
        val value = csiParameters[csiParameter].coerceAtLeast(0) * 10L + digit
        csiParameters[csiParameter] = value.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
    }

    private fun oscCommand(c: Int) {
        if (c in '0'.code..'9'.code) {
            // libvterm accumulates a C int; Android's is 32-bit and wraps like Kotlin's Int.
            command = (if (command == -1) 0 else command * 10) + (c - '0'.code)
            hold(c)
            return
        }
        if (command == 52) {
            val overflow = prefixOverflow
            dropHeld(neutralise = emulatorMidSequence)
            if (c == BEL) {
                phase = Phase.GROUND
            } else {
                phase = Phase.CLIPBOARD
                payload.reset()
                discardPayload = overflow
                if (c != ';'.code) payloadByte(c)
            }
        } else {
            releaseHeld(c)
            phase = if (c == BEL) Phase.GROUND else Phase.STRING
        }
    }

    private fun payloadByte(c: Int) {
        if (discardPayload) return
        if (payload.size() < PAYLOAD_LIMIT) payload.write(c) else discardPayload = true
    }

    private fun endClipboard(write: Boolean) {
        if (write && !discardPayload) {
            flush()
            copy(payload.toByteArray())
        }
        payload.reset()
        phase = Phase.GROUND
    }

    private fun startHolding(ownsEsc: Boolean, midSequence: Boolean) {
        holding = true
        held.reset()
        heldOwnsEsc = ownsEsc
        emulatorMidSequence = midSequence
        prefixOverflow = false
    }

    private fun hold(c: Int) {
        held.write(c)
        if (held.size() > PREFIX_LIMIT) shorten()
    }

    /**
     * Keeps the held prefix bounded with the same effect on libvterm: controls run now (they run
     * immediately there too), repeated ESCs and ignored bytes go, and the command number keeps
     * only its value.
     */
    private fun shorten() {
        writeControlsRun(held.toByteArray())
        held.reset()
        if (heldOwnsEsc) held.write(ESC)
        if (phase == Phase.OSC_COMMAND) {
            held.write(']'.code)
            if (commandSpoiled) held.write(NUL)
            if (command != -1) held.write(command.toUInt().toString().encodeToByteArray())
            if (inEsc) held.write(ESC)
        }
        prefixOverflow = true
    }

    private fun releaseHeld(next: Int? = null) {
        held.writeTo(output)
        if (next != null) output.write(next)
        held.reset()
        holding = false
    }

    /**
     * Drops a held OSC 52 opening but keeps the controls libvterm ran inside it. When the emulator
     * was inside another sequence that this ESC cancelled, ST (no effect in libvterm) ends it.
     */
    private fun dropHeld(neutralise: Boolean) {
        if (neutralise) {
            output.write(ESC)
            output.write(BACKSLASH)
        }
        writeControlsRun(held.toByteArray())
        held.reset()
        holding = false
    }

    /** Writes the held C0 controls, which libvterm runs where they appear; NUL and DEL do nothing. */
    private fun writeControlsRun(bytes: ByteArray) {
        for (b in bytes) {
            val c = b.toInt() and 0xff
            if (c in 0x01..0x1f && c != ESC) output.write(c)
        }
    }

    /**
     * Ends one emulator write. termlib 0.4.0's libvterm computes a string fragment one byte
     * shorter than empty, and reads far past the buffer, when a write leaves it in a string with
     * ESC pending and a control, NUL or DEL as the last byte. One more ESC is a no-op for libvterm
     * there (ESC is already pending) and keeps the fragment inside the write.
     */
    private fun flush() {
        if (output.size() == 0) return
        val bytes = output.toByteArray()
        val last = bytes.last().toInt() and 0xff
        val emulatorInStringWithEsc = !holding && phase != Phase.CLIPBOARD && isString && inEsc
        // Inside SOS libvterm skips C0 controls without moving the string start; only NUL and DEL move it.
        val endsOnControl = if (sos) last == NUL || last == DEL else (last < 0x20 && last != ESC) || last == DEL
        emit(SessionEvent.Output(if (emulatorInStringWithEsc && endsOnControl) bytes + ESC.toByte() else bytes))
        output.reset()
    }

    private fun copy(bytes: ByteArray) {
        val body = bytes.decodeToString()
        val separator = body.indexOf(';')
        if (separator < 0 || !body.take(separator).all { it in "cpsq01234567" }) return
        val data = body.substring(separator + 1)
        if (data == "?") return
        val text = try {
            Base64.getDecoder().decode(data).decodeToString(throwOnInvalidSequence = true)
        } catch (_: IllegalArgumentException) {
            return
        } catch (_: CharacterCodingException) {
            return
        }
        emit(SessionEvent.ClipboardCopy(text))
    }
}
