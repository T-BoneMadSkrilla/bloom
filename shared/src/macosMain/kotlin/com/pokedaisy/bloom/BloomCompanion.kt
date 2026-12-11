package com.pokedaisy.bloom

import com.pokedaisy.app.companion.data.DecompIconSource
import com.pokedaisy.app.companion.data.EmulatorCore
import com.pokedaisy.app.companion.data.InProcessReader
import com.pokedaisy.app.companion.data.ItemView
import com.pokedaisy.app.companion.data.MonView
import com.pokedaisy.app.companion.data.MoveView
import com.pokedaisy.app.companion.data.SnapshotView
import com.pokedaisy.app.companion.data.TelemetrySampler
import com.pokedaisy.app.companion.data.TypeMatchup
import com.pokedaisy.app.companion.data.displayName
import com.pokedaisy.app.companion.data.romHeaderCode
import kotlinx.cinterop.BetaInteropApi
import kotlinx.cinterop.ExperimentalForeignApi
import kotlinx.cinterop.addressOf
import kotlinx.cinterop.usePinned
import platform.Foundation.NSData
import platform.Foundation.create
import platform.posix.memcpy

/**
 * Bloom's way into the companion's game logic: the Swift player hands over its engine's reads ([EmulatorCore], over
 * pk_api), then asks for a snapshot about once a second, as JSON for its SwiftUI screens. One game per player process.
 */
object BloomCompanion {
    private var sampler = TelemetrySampler()

    fun install(reads: BloomReads) {
        EmulatorCore.current = ReadsCore(reads)
        sampler = TelemetrySampler()
        romHeaderCode = ""
    }

    /** The companion's read of the game now, as JSON (see [json]). Off the emu thread: pk_api_read takes the core lock. */
    fun sampleJson(): String = json(runCatching { sampler.sample(InProcessReader) }
        .getOrElse { SnapshotView(connected = false, error = it.message ?: "read failed") })

    /** A Pokémon's party icon from the ROM as a PNG (both frames, one above the other), or null. */
    fun iconPng(species: Int, shiny: Boolean): NSData? = runCatching {
        val img = if (shiny) DecompIconSource.getShiny(species) ?: DecompIconSource.get(species)
        else DecompIconSource.get(species)
        img?.png()?.toNSData()
    }.getOrNull()

    // MARK: JSON

    private class Raw(val text: String)

    private fun json(s: SnapshotView): String = obj(
        "connected" to s.connected,
        "error" to s.error,
        "unsupported" to s.unsupported,
        "blocked" to (s.blocked != null),
        "game" to s.game?.displayName(),
        "location" to s.location.mapSecName,
        "money" to s.money,
        "inBattle" to s.inBattle,
        "isDouble" to s.isDoubleBattle,
        "isTrainer" to s.isTrainerBattle,
        "party" to s.party.map(::mon),
        "battlePlayer" to s.battlePlayer.map(::mon),
        "battleOpponent" to s.battleOpponent.map(::mon),
        "enemyParty" to s.enemyParty.map(::mon),
        "enemyActive" to s.enemyActive,
        "items" to s.items.map(::item),
    ).text

    private fun mon(m: MonView): Raw = obj(
        "species" to m.species,
        "name" to m.shownName,
        "speciesName" to m.name,
        "level" to m.level,
        "hp" to m.hp,
        "maxHp" to m.maxHp,
        "status" to m.partyAilment,
        "types" to m.types,
        "egg" to m.isEgg,
        "shiny" to m.shiny,
        "gender" to m.genderSymbol,
        "item" to m.heldItem,
        "ability" to m.abilityName,
        "moves" to m.moves.map(::move),
        "weak" to m.weaknesses.map(::matchup),
        "resist" to m.resistances.map(::matchup),
        "immune" to m.immunities.map(::matchup),
    )

    private fun move(v: MoveView): Raw = obj(
        "name" to v.name,
        "type" to v.type,
        "pp" to v.pp,
        "maxPp" to v.maxPp,
        "power" to v.power,
        "vs" to v.vs.map { obj("foe" to it.vsName, "label" to it.label, "pct" to it.pct) },
    )

    private fun matchup(t: TypeMatchup): Raw = obj("type" to t.type, "label" to t.label, "pct" to t.pct)

    private fun item(i: ItemView): Raw = obj("id" to i.itemId, "name" to i.name, "qty" to i.quantity, "pocket" to i.pocket)

    private fun obj(vararg fields: Pair<String, Any?>): Raw =
        Raw(fields.joinToString(",", "{", "}") { (k, v) -> "${str(k)}:${value(v)}" })

    private fun value(v: Any?): String = when (v) {
        null -> "null"
        is Raw -> v.text
        is String -> str(v)
        is Boolean, is Int, is Long -> v.toString()
        is List<*> -> v.joinToString(",", "[", "]") { value(it) }
        else -> str(v.toString())
    }

    private fun str(s: String): String = buildString {
        append('"')
        for (c in s) when {
            c == '"' -> append("\\\"")
            c == '\\' -> append("\\\\")
            c < ' ' -> append("\\u").append(c.code.toString(16).padStart(4, '0'))
            else -> append(c)
        }
        append('"')
    }
}

/** What the Swift player reads from its engine (pk_api), handed to the companion's code as its [EmulatorCore]. */
interface BloomReads {
    /** [len] bytes of the bus at [addr], or null (no game / unmapped). */
    fun read(addr: Long, len: Int): NSData?
    fun romCode(): String?
    fun romSize(): Long
    /** 0 GBA, 1 Game Boy, 2 DS, -1 none. */
    fun platform(): Int
    /** A Game Boy cart's ROM bytes; null on GBA. */
    fun romRead(off: Long, len: Int): NSData?
}

private class ReadsCore(private val reads: BloomReads) : EmulatorCore {
    override fun readBytes(addr: Long, len: Int): ByteArray? = reads.read(addr, len)?.toByteArray()?.takeIf { it.size == len }
    override fun readInto(addr: Long, dst: ByteArray): Boolean {
        val bytes = readBytes(addr, dst.size) ?: return false
        bytes.copyInto(dst)
        return true
    }
    override fun romCode(): String? = reads.romCode()
    override fun romSize(): Long = reads.romSize()
    override fun platform(): Int = reads.platform()
    override fun romRead(off: Long, len: Int): ByteArray? = reads.romRead(off, len)?.toByteArray()
}

@OptIn(ExperimentalForeignApi::class)
private fun NSData.toByteArray(): ByteArray {
    val n = length.toInt()
    val out = ByteArray(n)
    if (n > 0) out.usePinned { memcpy(it.addressOf(0), bytes, length) }
    return out
}

@OptIn(ExperimentalForeignApi::class, BetaInteropApi::class)
private fun ByteArray.toNSData(): NSData =
    if (isEmpty()) NSData() else usePinned { NSData.create(bytes = it.addressOf(0), length = size.toULong()) }
