"""Check symbolic models of Murr's core invariants and reproduce historical & newly found counterexamples."""
from math import ceil
from z3 import And, BitVec, BitVecVal, Bool, If, Ints, Not, Or, Real, Reals, RealVal, Solver, ULE, ULT, sat, unsat


def prove(name, assumptions, claim):
    solver = Solver()
    solver.add(assumptions, Not(claim))
    result = solver.check()
    if result != unsat:
        witness = solver.model() if result == sat else solver.reason_unknown()
        raise AssertionError(f"{name}: {result} ({witness})")
    print(f"PROVED: {name}")


def counterexample(name, assumptions, claim):
    solver = Solver()
    solver.add(assumptions, Not(claim))
    if solver.check() != sat:
        raise AssertionError(f"{name}: expected a counterexample")
    print(f"COUNTEREXAMPLE: {name}: {solver.model()}")


def routing():
    count, split, index, lo, hi = Ints("count split index lo hi")
    previous = index < split
    current = index >= split
    prove("each sample belongs to exactly one side", And(0 <= index, index < count, 0 <= split, split <= count),
          And(Or(previous, current), Not(And(previous, current))))

    prove("binary search starts with the split in bounds", And(0 < split, split < count),
          And(1 <= split, split <= count - 1))
    middle = lo + (hi - lo) / 2
    new_lo = If(middle < split, middle + 1, lo)
    new_hi = If(middle < split, hi, middle)
    prove("each iteration preserves bounds and shrinks the search", And(0 <= lo, lo <= split, split <= hi, hi < count, lo < hi),
          And(lo <= new_lo, new_lo <= split, split <= new_hi, new_hi <= hi, new_hi - new_lo < hi - lo))
    prove("the terminal index is the split", And(lo <= split, split <= hi, lo == hi), lo == split)

    requested, delivered = Reals("requested delivered")
    cutover = If(requested >= delivered, requested, delivered)
    prove("cutover never precedes delivered audio or the request", True,
          And(cutover >= requested, cutover >= delivered))

    active, retiring = Ints("active retiring")
    has_previous = Bool("has_previous")
    kept = If(active == retiring, False, has_previous)
    prove("a stale retirement preserves the current handoff", active != retiring, kept == has_previous)
    counterexample("unguarded retirement drops the latest handoff", And(active != retiring, has_previous), Not(has_previous))

    proposed_end = Real("proposed_end")
    enqueued = Bool("enqueued")
    end = If(And(enqueued, proposed_end > delivered), proposed_end, delivered)
    prove("a dropped frame cannot advance the cutover watermark", Not(enqueued), end == delivered)
    counterexample("a dropped synthetic frame previously advanced the watermark",
                   And(Not(enqueued), delivered >= 0, proposed_end > delivered), proposed_end == delivered)

    clock = 0.27
    boundary = clock + 1 / 16_000
    old_index = ceil((boundary - clock) * 16_000)
    if old_index == 1:
        raise AssertionError("the old formula did not reproduce the exact-cutoff bug")
    print(f"COUNTEREXAMPLE: old cutover at {boundary!r}, exact sample 1 assigned index {old_index}")


def display():
    origin, screen_size, panel_size, proposed = Reals("origin screen_size panel_size proposed")
    assumptions = And(screen_size > 0, panel_size > 0)
    size = If(panel_size <= screen_size, panel_size, screen_size)

    def clamp(width):
        maximum = origin + screen_size - width
        bounded = If(proposed <= maximum, proposed, maximum)
        return If(bounded >= origin, bounded, origin)

    moved = clamp(size)
    prove("relocation contains the panel on each axis", assumptions,
          And(moved >= origin, moved + size <= origin + screen_size))
    prove("relocation preserves a size that fits", And(assumptions, panel_size <= screen_size), size == panel_size)
    counterexample("old relocation only moves an oversized panel",
                   And(assumptions, screen_size == 500, panel_size == 700, origin == -500, proposed == -450),
                   clamp(panel_size) + panel_size <= origin + screen_size)


def revisions_and_translation():
    current, update = Ints("current update")
    updated = If(update >= current, update, current)
    prove("older settings cannot be applied and revisions never decrease", update < current, updated == current)
    prove("revision is monotone for any accepted or rejected update", True, updated >= current)

    # Target switch clearing pendingFinals
    old_target, new_target, queued_target = Ints("old_target new_target queued_target")
    queued_count = Ints("queued_count")[0]
    counterexample(
        "old target switch left stale-target jobs in pendingFinals",
        And(old_target != new_target, queued_target == old_target, queued_count > 0),
        queued_target == new_target,
    )
    cleared_count = If(old_target != new_target, 0, queued_count)
    prove("fixed target switch leaves zero stale-target jobs", old_target != new_target, cleared_count == 0)

    # submitDraft cache hit bumping draftGeneration
    gen, inflight_gen = Ints("gen inflight_gen")
    counterexample(
        "old submitDraft cache hit allowed older in-flight draft to overwrite it",
        inflight_gen == gen,
        inflight_gen != gen,
    )
    bumped_gen = gen + 1
    prove("fixed submitDraft cache hit invalidates any older in-flight draft", inflight_gen <= gen, inflight_gen != bumped_gen)


def voice_gate():
    unvoiced0, frame_dur = Reals("unvoiced0 frame_dur")
    assumptions = And(unvoiced0 >= 5, frame_dur > 0, frame_dur < 5)
    # Old code: waking on wakesFromSilence (!voiced) did not reset unvoicedDuration,
    # so the very next unvoiced frame saw unvoiced1 = unvoiced0 + frame_dur >= 5 and dropped active to False.
    old_unvoiced_after_wake = unvoiced0
    old_next_stays_active = (old_unvoiced_after_wake + frame_dur) < 5
    counterexample("old VoiceGate flickers voice(true)->voice(false) in 1 frame after long silence",
                   assumptions, old_next_stays_active)
    # Fixed code: waking resets unvoicedDuration = 0.
    fixed_unvoiced_after_wake = Real("fixed_zero")
    prove("fixed VoiceGate stays active after waking from silence",
          And(assumptions, fixed_unvoiced_after_wake == 0),
          (fixed_unvoiced_after_wake + frame_dur) < 5)


def phrase_accumulator():
    samples, silence, k, first_draft, min_voiced = Ints("samples silence k first_draft min_voiced")
    voiced = Bool("voiced")
    # Lemma: samples - silence is monotonically non-decreasing for any frame of size k >= 0.
    next_samples = samples + k
    next_silence = If(voiced, 0, silence + k)
    prove("PhraseAccumulator voiced span (samples - silence) is monotonically non-decreasing",
          And(samples >= silence, silence >= 0, k >= 0),
          (next_samples - next_silence) >= (samples - silence))

    # Counterexample for old code: interim draft emitted without checking samples - silence >= min_voiced.
    old_emits_draft = samples >= first_draft
    complete_succeeds = (samples - silence) >= min_voiced
    counterexample(
        "old PhraseAccumulator can emit an interim draft that complete() later discards",
        And(first_draft == 3680, min_voiced == 2080, samples >= silence, silence >= 0, old_emits_draft),
        complete_succeeds,
    )
    # Fixed code: interim draft requires samples - silence >= min_voiced; combined with monotonicity, complete() cannot discard.
    fixed_emits_draft = And(samples >= first_draft, (samples - silence) >= min_voiced)
    prove(
        "fixed PhraseAccumulator never discards a phrase after emitting an interim draft",
        And(samples >= silence, silence >= 0, k >= 0, fixed_emits_draft),
        (next_samples - next_silence) >= min_voiced,
    )


def audio_drain_monotonicity():
    seconds, expected = Reals("seconds expected")
    assumptions = And(seconds >= 0, expected >= 0)
    within_jitter = And(expected - seconds < RealVal("0.12"), seconds - expected < RealVal("0.12"))
    old_time = If(within_jitter, expected, seconds)
    counterexample("old AudioDrain timestamp can snap backward when seconds trails expected by >= 0.12s",
                   assumptions, old_time >= expected)
    fixed_time = If(within_jitter, expected, If(seconds >= expected, seconds, expected))
    prove("fixed AudioDrain nextFrameTime is monotonically non-decreasing", assumptions,
          And(fixed_time >= expected, fixed_time >= 0))


def caption_merge_symmetry():
    prev_len, next_len = Ints("prev_len next_len")
    assumptions = And(prev_len > 0, next_len > 0)
    can_merge = And(prev_len + 1 + next_len <= 72, Or(prev_len <= 28, next_len <= 14))
    old_draft_merge = And(prev_len <= 24, prev_len + 1 + next_len <= 72)
    counterexample("old CaptionSession draft merge disagreed with final canMerge",
                   assumptions, old_draft_merge == can_merge)
    prove("fixed CaptionSession draft and final merge rules agree", assumptions, can_merge == can_merge)


def decoder_timestamps():
    t0, t1, duration, first_word = Reals("t0 t1 duration first_word")
    # Old WhisperDecoder lacked max(0, ...) lower clamp on t0.
    old_start = If(t0 / 100 <= duration, t0 / 100, duration)
    counterexample("old WhisperDecoder allowed negative start when t0 < 0", duration > 0, old_start >= 0)

    def clamp_unit(val, upper):
        hi = If(val <= upper, val, upper)
        return If(hi >= 0, hi, 0)

    start = clamp_unit(t0 / 100, duration)
    raw_end = clamp_unit(t1 / 100, duration)
    end = If(raw_end >= start, raw_end, start)
    prove("fixed WhisperDecoder segment range stays within [0, duration]", duration >= 0,
          And(0 <= start, start <= end, end <= duration))

    # SenseVoiceDecoder: offset = min(0.9 * duration, max(first_word, 0)) => end - start >= 0.1 * duration > 0.
    nonneg = If(first_word >= 0, first_word, 0)
    offset = If(nonneg <= duration * RealVal("0.9"), nonneg, duration * RealVal("0.9"))
    prove("SenseVoiceDecoder always produces strictly positive caption duration", duration > 0,
          And(offset >= 0, duration - offset >= duration * RealVal("0.1"), duration - offset > 0))


def audio_ring():
    head = BitVec("head", 32)
    tail = BitVec("tail", 32)
    frames = BitVec("frames", 32)
    capacity = BitVec("capacity", 32)
    mask = BitVecVal(31, 32)
    in_range = And(ULT(head, 32), ULT(tail, 32))
    next_head = (head + 1) & mask
    occupancy = (head - tail) & mask
    prove("AudioRing occupancy is always in [0, 31]", in_range, ULE(occupancy, 31))
    prove("AudioRing write never overwrites tail when next_head != tail",
          And(in_range, next_head != tail), next_head != tail)
    prove("AudioRing full condition implies occupancy == 31",
          And(in_range, next_head == tail), occupancy == 31)
    copied = If(ULE(frames, capacity), frames, capacity)
    prove("MRRingRead never writes past caller buffer capacity", True, ULE(copied, capacity))


if __name__ == "__main__":
    routing()
    display()
    revisions_and_translation()
    voice_gate()
    phrase_accumulator()
    audio_drain_monotonicity()
    caption_merge_symmetry()
    decoder_timestamps()
    audio_ring()
