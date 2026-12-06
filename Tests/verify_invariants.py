"""Check symbolic models of sample routing, display geometry and revision order."""
from math import ceil
from z3 import And, Bool, If, Ints, Not, Or, Real, Reals, Solver, sat, unsat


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

    # split is the rank of the first sample whose clock time meets the cutoff.
    # The two endpoint checks handle ranks 0 and count before the loop.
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

    # IEEE 754 witness for the old ceil formula, using the production sample rate.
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


def revisions():
    current, update = Ints("current update")
    updated = If(update >= current, update, current)
    prove("older settings cannot be applied and revisions never decrease", update < current, updated == current)
    prove("revision is monotone for any accepted or rejected update", True, updated >= current)


if __name__ == "__main__":
    routing()
    display()
    revisions()
